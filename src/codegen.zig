// Playwright 風 Codegen — リアルタイム操作記録 & Zig コード生成
//
// CGEventTap でマウスクリック・キーボード入力を傍受し、
// AXUIElementCopyElementAtPosition でクリック先要素を特定、
// 対応する query.zig API 呼び出しコードを stdout にリアルタイム出力する。

const std = @import("std");
const c = @import("ax/bindings.zig");
const cf = @import("ax/cf.zig");
const errors = @import("ax/errors.zig");
const Element = @import("ax/element.zig").Element;
const codegen_window = @import("codegen_window.zig");

pub const EventKind = enum {
    left_click,
    right_click,
    double_click,
    key_input,
};

pub const ElementInfo = struct {
    role: []const u8,
    title: ?[]const u8,

    pub fn deinit(self: ElementInfo, allocator: std.mem.Allocator) void {
        allocator.free(self.role);
        if (self.title) |t| allocator.free(t);
    }
};

pub const CodegenEvent = struct {
    kind: EventKind,
    timestamp_ns: i128,
    x: f64,
    y: f64,
    element_info: ?ElementInfo,
    text: ?[]const u8,

    pub fn deinit(self: CodegenEvent, allocator: std.mem.Allocator) void {
        if (self.element_info) |info| info.deinit(allocator);
        if (self.text) |t| allocator.free(t);
    }
};

/// ダブルクリック判定の閾値
const double_click_interval_ns: i128 = 500_000_000; // 500ms
const double_click_distance: f64 = 5.0; // ピクセル

pub const Codegen = struct {
    allocator: std.mem.Allocator,
    app_ref: c.AXUIElementRef,
    pid: c_int,
    events: std.ArrayList(CodegenEvent),
    tap: ?c.CFMachPortRef,
    run_loop_source: ?c.CFRunLoopSourceRef,
    run_loop: ?c.CFRunLoopRef,
    running: bool,
    start_time: i128,
    key_buffer: std.ArrayList(u8),
    last_click_time: i128,
    last_click_x: f64,
    last_click_y: f64,
    mutex: std.Thread.Mutex,
    writer: *std.Io.Writer,
    window: ?*codegen_window.CodegenWindow,

    pub fn init(allocator: std.mem.Allocator, app: Element, pid: c_int, writer: *std.Io.Writer, window: ?*codegen_window.CodegenWindow) Codegen {
        cf.retain(app.ref);
        return .{
            .allocator = allocator,
            .app_ref = app.ref,
            .pid = pid,
            .events = .empty,
            .tap = null,
            .run_loop_source = null,
            .run_loop = null,
            .running = false,
            .start_time = std.time.nanoTimestamp(),
            .key_buffer = .empty,
            .last_click_time = 0,
            .last_click_x = 0,
            .last_click_y = 0,
            .mutex = .{},
            .writer = writer,
            .window = window,
        };
    }

    pub fn deinit(self: *Codegen) void {
        self.flushKeyBuffer();
        for (self.events.items) |ev| ev.deinit(self.allocator);
        self.events.deinit(self.allocator);
        self.key_buffer.deinit(self.allocator);
        if (self.run_loop_source) |src| cf.release(src);
        if (self.tap) |t| cf.release(t);
        cf.release(self.app_ref);
    }

    /// CGEventTap を作成し CFRunLoopRun でブロックする。
    /// stop() が呼ばれるまで戻らない。
    pub fn start(self: *Codegen) !void {
        // マウスクリック + キーダウンを傍受
        const mask: c.CGEventMask = (@as(c.CGEventMask, 1) << c.kCGEventLeftMouseDown) |
            (@as(c.CGEventMask, 1) << c.kCGEventRightMouseDown) |
            (@as(c.CGEventMask, 1) << c.kCGEventKeyDown);

        const tap = c.CGEventTapCreate(
            c.kCGHIDEventTap,
            c.kCGHeadInsertEventTap,
            c.kCGEventTapOptionListenOnly,
            mask,
            &eventCallback,
            @ptrCast(self),
        ) orelse return error.Failure;
        self.tap = tap;

        const source = c.CFMachPortCreateRunLoopSource(
            c.kCFAllocatorDefault,
            tap,
            0,
        ) orelse return error.Failure;
        self.run_loop_source = source;

        const rl = c.CFRunLoopGetCurrent();
        self.run_loop = rl;
        c.CFRunLoopAddSource(rl, source, c.kCFRunLoopCommonModes);
        c.CGEventTapEnable(tap, true);

        self.running = true;

        if (self.window) |win| {
            // NSApp.run() — CFRunLoop を内包するためイベントタップと共存
            win.run();
        } else {
            c.CFRunLoopRun();
        }
    }

    /// start() のブロックを解除する。
    pub fn stop(self: *Codegen) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (!self.running) return;
        self.running = false;

        if (self.window) |win| {
            win.stop();
        } else if (self.run_loop) |rl| {
            c.CFRunLoopStop(rl);
        }
    }

    /// CGEventTap コールバック (C 呼び出し規約)
    fn eventCallback(
        _: *anyopaque,
        event_type: c.CGEventType,
        event: *c.CGEvent,
        refcon: ?*anyopaque,
    ) callconv(.c) c.CGEventRef {
        const self: *Codegen = @ptrCast(@alignCast(refcon orelse return @ptrCast(event)));
        self.handleEvent(event_type, event);
        return @ptrCast(event);
    }

    fn handleEvent(self: *Codegen, event_type: c.CGEventType, event: *c.CGEvent) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (!self.running) return;

        if (event_type == c.kCGEventLeftMouseDown) {
            self.handleMouseClick(event, .left_click);
        } else if (event_type == c.kCGEventRightMouseDown) {
            self.handleMouseClick(event, .right_click);
        } else if (event_type == c.kCGEventKeyDown) {
            self.handleKeyDown(event);
        }
    }

    fn handleMouseClick(self: *Codegen, event: *c.CGEvent, base_kind: EventKind) void {
        // キーバッファをフラッシュ
        self.flushKeyBuffer();

        const loc = c.CGEventGetLocation(event);
        const now = std.time.nanoTimestamp();

        // 対象アプリのウィンドウ内かチェック
        if (!self.isEventForTargetApp(loc.x, loc.y)) return;

        // ダブルクリック検出
        var kind = base_kind;
        if (base_kind == .left_click) {
            const dt = now - self.last_click_time;
            const dx = @abs(loc.x - self.last_click_x);
            const dy = @abs(loc.y - self.last_click_y);
            if (dt < double_click_interval_ns and dx < double_click_distance and dy < double_click_distance) {
                kind = .double_click;
            }
        }
        self.last_click_time = now;
        self.last_click_x = loc.x;
        self.last_click_y = loc.y;

        // AXUIElementCopyElementAtPosition で要素解決
        const elem_info = self.resolveElement(loc.x, loc.y);

        const ev = CodegenEvent{
            .kind = kind,
            .timestamp_ns = now,
            .x = loc.x,
            .y = loc.y,
            .element_info = elem_info,
            .text = null,
        };

        self.emitCodeLine(ev);
        self.events.append(self.allocator, ev) catch {};
    }

    fn handleKeyDown(self: *Codegen, event: *c.CGEvent) void {
        var buf: [4]u16 = undefined;
        var actual_len: c_ulong = 0;
        c.CGEventKeyboardGetUnicodeString(event, buf.len, &actual_len, &buf);

        if (actual_len == 0) return;

        // UTF-16 → UTF-8 変換
        const utf16_slice = buf[0..@intCast(actual_len)];
        var utf8_buf: [16]u8 = undefined;
        var utf8_len: usize = 0;
        for (utf16_slice) |code_unit| {
            if (code_unit < 0x80) {
                // Enter キー (0x0D) でフラッシュ
                if (code_unit == 0x0D) {
                    self.flushKeyBuffer();
                    return;
                }
                utf8_buf[utf8_len] = @intCast(code_unit);
                utf8_len += 1;
            } else if (code_unit < 0x800) {
                utf8_buf[utf8_len] = @intCast(0xC0 | (code_unit >> 6));
                utf8_buf[utf8_len + 1] = @intCast(0x80 | (code_unit & 0x3F));
                utf8_len += 2;
            } else {
                utf8_buf[utf8_len] = @intCast(0xE0 | (code_unit >> 12));
                utf8_buf[utf8_len + 1] = @intCast(0x80 | ((code_unit >> 6) & 0x3F));
                utf8_buf[utf8_len + 2] = @intCast(0x80 | (code_unit & 0x3F));
                utf8_len += 3;
            }
        }

        if (utf8_len > 0) {
            self.key_buffer.appendSlice(self.allocator, utf8_buf[0..utf8_len]) catch {};
        }
    }

    fn flushKeyBuffer(self: *Codegen) void {
        if (self.key_buffer.items.len == 0) return;

        const text = self.allocator.dupe(u8, self.key_buffer.items) catch return;
        const now = std.time.nanoTimestamp();

        const ev = CodegenEvent{
            .kind = .key_input,
            .timestamp_ns = now,
            .x = 0,
            .y = 0,
            .element_info = null,
            .text = text,
        };

        self.emitCodeLine(ev);
        self.events.append(self.allocator, ev) catch {
            self.allocator.free(text);
        };
        self.key_buffer.clearRetainingCapacity();
    }

    fn resolveElement(self: *Codegen, x: f64, y: f64) ?ElementInfo {
        var elem_ref: ?c.AXUIElementRef = null;
        const err = c.AXUIElementCopyElementAtPosition(
            self.app_ref,
            @floatCast(x),
            @floatCast(y),
            &elem_ref,
        );
        if (err != c.kAXErrorSuccess) return null;
        const ref = elem_ref orelse return null;
        defer cf.release(ref);

        const elem = Element{ .ref = ref };
        const role = elem.getRole(self.allocator) catch return null;

        const title: ?[]const u8 = elem.getTitle(self.allocator) catch null;

        return .{ .role = role, .title = title };
    }

    fn isEventForTargetApp(self: *Codegen, x: f64, y: f64) bool {
        const app = Element{ .ref = self.app_ref };
        const children = app.getChildren(self.allocator) catch return false;
        defer {
            for (children) |child| child.deinit();
            self.allocator.free(children);
        }

        for (children) |child| {
            const role = child.getRole(self.allocator) catch continue;
            defer self.allocator.free(role);
            if (!std.mem.eql(u8, role, "AXWindow")) continue;

            const pos = child.getPosition() catch continue;
            const size = child.getSize() catch continue;

            if (x >= pos.x and x <= pos.x + size.width and
                y >= pos.y and y <= pos.y + size.height)
            {
                return true;
            }
        }
        return false;
    }

    fn emitCodeLine(self: *Codegen, ev: CodegenEvent) void {
        var win_buf: [512]u8 = undefined;
        var win_line: ?[]const u8 = null;

        switch (ev.kind) {
            .left_click => {
                if (ev.element_info) |info| {
                    if (info.title) |title| {
                        if (title.len > 0) {
                            self.writer.print("    const elem = try query.findElement(allocator, app, .{{ .role = \"{s}\", .title = \"{s}\" }});\n", .{ info.role, title }) catch {};
                            self.writer.print("    defer elem.deinit();\n", .{}) catch {};
                            self.writer.print("    try query.click(elem);\n", .{}) catch {};
                            self.writer.flush() catch {};
                            // ウィンドウ用に同じ行を生成
                            win_line = std.fmt.bufPrint(&win_buf, "const elem = try query.findElement(allocator, app, .{{ .role = \"{s}\", .title = \"{s}\" }});\ntry query.click(elem);\n", .{ info.role, title }) catch null;
                            self.emitToWindow(win_line);
                            return;
                        }
                    }
                }
                self.writer.print("    try query.clickAt({d:.0}, {d:.0});\n", .{ ev.x, ev.y }) catch {};
                win_line = std.fmt.bufPrint(&win_buf, "try query.clickAt({d:.0}, {d:.0});\n", .{ ev.x, ev.y }) catch null;
            },
            .right_click => {
                self.writer.print("    try query.rightClickAt({d:.0}, {d:.0});\n", .{ ev.x, ev.y }) catch {};
                win_line = std.fmt.bufPrint(&win_buf, "try query.rightClickAt({d:.0}, {d:.0});\n", .{ ev.x, ev.y }) catch null;
            },
            .double_click => {
                self.writer.print("    try query.doubleClickAt({d:.0}, {d:.0});\n", .{ ev.x, ev.y }) catch {};
                win_line = std.fmt.bufPrint(&win_buf, "try query.doubleClickAt({d:.0}, {d:.0});\n", .{ ev.x, ev.y }) catch null;
            },
            .key_input => {
                if (ev.text) |text| {
                    self.writer.print("    // キー入力: \"{s}\"\n", .{text}) catch {};
                    win_line = std.fmt.bufPrint(&win_buf, "// キー入力: \"{s}\"\n", .{text}) catch null;
                }
            },
        }
        self.writer.flush() catch {};
        self.emitToWindow(win_line);
    }

    fn emitToWindow(self: *Codegen, line: ?[]const u8) void {
        if (self.window) |win| {
            if (line) |l| {
                win.appendText(l);
            }
        }
    }

    /// ヘッダー (import + test 関数宣言) を出力する。
    pub fn writeHeader(self: *Codegen) void {
        const header =
            \\// playheavy codegen - 操作を記録中...
            \\// Ctrl+C で記録を停止します
            \\
        ;
        self.writer.print(
            \\// playheavy codegen - 操作を記録中...
            \\// Ctrl+C で記録を停止します
            \\const std = @import("std");
            \\const playheavy = @import("playheavy");
            \\const query = playheavy.query;
            \\const Element = playheavy.ax.Element;
            \\
            \\test "記録されたテスト" {{
            \\    const allocator = std.testing.allocator;
            \\    const app = try Element.fromPid({d});
            \\    defer app.deinit();
            \\
            \\
        , .{self.pid}) catch {};
        self.writer.flush() catch {};

        if (self.window) |win| {
            win.appendText(header);
        }
    }

    /// フッター (閉じ括弧) を出力する。
    pub fn writeFooter(self: *Codegen) void {
        self.flushKeyBuffer();
        self.writer.print("}}\n", .{}) catch {};
        self.writer.flush() catch {};

        if (self.window) |win| {
            win.appendText("// 記録完了\n");
        }
    }

    /// 全イベントから完全な Zig テストコードを writer に出力する。
    pub fn generateCode(self: *Codegen, writer: *std.Io.Writer) !void {
        try writer.print(
            \\const std = @import("std");
            \\const playheavy = @import("playheavy");
            \\const query = playheavy.query;
            \\const Element = playheavy.ax.Element;
            \\
            \\test "記録されたテスト" {{
            \\    const allocator = std.testing.allocator;
            \\    const app = try Element.fromPid({d});
            \\    defer app.deinit();
            \\
            \\
        , .{self.pid});

        for (self.events.items) |ev| {
            switch (ev.kind) {
                .left_click => {
                    if (ev.element_info) |info| {
                        if (info.title) |title| {
                            if (title.len > 0) {
                                try writer.print("    const elem = try query.findElement(allocator, app, .{{ .role = \"{s}\", .title = \"{s}\" }});\n", .{ info.role, title });
                                try writer.print("    defer elem.deinit();\n", .{});
                                try writer.print("    try query.click(elem);\n", .{});
                                continue;
                            }
                        }
                    }
                    try writer.print("    try query.clickAt({d:.0}, {d:.0});\n", .{ ev.x, ev.y });
                },
                .right_click => {
                    try writer.print("    try query.rightClickAt({d:.0}, {d:.0});\n", .{ ev.x, ev.y });
                },
                .double_click => {
                    try writer.print("    try query.doubleClickAt({d:.0}, {d:.0});\n", .{ ev.x, ev.y });
                },
                .key_input => {
                    if (ev.text) |text| {
                        try writer.print("    // キー入力: \"{s}\"\n", .{text});
                    }
                },
            }
        }

        try writer.print("}}\n", .{});
        try writer.flush();
    }
};

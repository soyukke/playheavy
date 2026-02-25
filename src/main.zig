const std = @import("std");
const ax = @import("ax/bindings.zig");
const Element = @import("ax/element.zig").Element;
const screenshot = @import("screenshot.zig");
const ocr = @import("ocr.zig");
const mouse = @import("mouse.zig");
const query = @import("query.zig");
const codegen_mod = @import("codegen.zig");
const codegen_window = @import("codegen_window.zig");

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);

    const err_file = std.fs.File.stderr();

    if (args.len < 2) {
        try err_file.writeAll(
            \\Usage: playheavy <pid> [--codegen [--output <path>]]
            \\
            \\Dump the accessibility UI element tree of a running application.
            \\
            \\Options:
            \\  --codegen               Record user actions and generate Zig test code
            \\  --output <path>         Write generated code to a file (use with --codegen)
            \\
            \\Example:
            \\  open -a Calculator
            \\  playheavy $(pgrep Calculator)
            \\  playheavy $(pgrep Calculator) --codegen
            \\  playheavy $(pgrep Calculator) --codegen --output /tmp/test.zig
            \\
        );
        std.process.exit(1);
    }

    // Accessibility 権限チェック
    if (ax.AXIsProcessTrusted() == 0) {
        try err_file.writeAll(
            \\Error: Accessibility permission not granted.
            \\Grant permission in: System Settings > Privacy & Security > Accessibility
            \\
        );
        std.process.exit(1);
    }

    // オプションを検出
    var test_mouse = false;
    var test_ocr = false;
    var do_codegen = false;
    var codegen_output: ?[]const u8 = null;
    var i: usize = 2;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--test-mouse")) {
            test_mouse = true;
        } else if (std.mem.eql(u8, args[i], "--test-ocr")) {
            test_ocr = true;
        } else if (std.mem.eql(u8, args[i], "--codegen")) {
            do_codegen = true;
        } else if (std.mem.eql(u8, args[i], "--output")) {
            if (i + 1 < args.len) {
                codegen_output = args[i + 1];
                i += 1;
            } else {
                try err_file.writeAll("Error: --output requires a file path argument\n");
                std.process.exit(1);
            }
        }
    }

    const pid = std.fmt.parseInt(c_int, args[1], 10) catch {
        var buf: [128]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "Error: invalid PID: {s}\n", .{args[1]}) catch "Error: invalid PID\n";
        try err_file.writeAll(msg);
        std.process.exit(1);
    };

    const app = Element.fromPid(pid) catch {
        var buf: [128]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "Error: could not create AXUIElement for PID {d}\n", .{pid}) catch "Error: could not create AXUIElement\n";
        try err_file.writeAll(msg);
        std.process.exit(1);
    };
    defer app.deinit();

    if (do_codegen) {
        const stdout = std.fs.File.stdout();
        var stdout_buf: [4096]u8 = undefined;
        var writer = stdout.writer(&stdout_buf);

        // ネイティブウィンドウを作成 (失敗時はウィンドウなしフォールバック)
        var cg_window: ?codegen_window.CodegenWindow = codegen_window.CodegenWindow.init();
        defer {
            if (cg_window) |*w| w.deinit();
        }

        var gen = codegen_mod.Codegen.init(allocator, app, pid, &writer.interface, if (cg_window) |*w| w else null);
        defer gen.deinit();

        // SIGINT ハンドラ設定
        setupCodegenSignalHandler(&gen);

        // ヘッダー出力
        gen.writeHeader();

        // 監視開始 (ブロック — Ctrl+C で stop → 解除)
        gen.start() catch |err| {
            var buf: [256]u8 = undefined;
            const msg = std.fmt.bufPrint(&buf, "Error: codegen failed: {}\n", .{err}) catch "Error: codegen failed\n";
            err_file.writeAll(msg) catch {};
            std.process.exit(1);
        };

        // フッター出力
        gen.writeFooter();

        // --output 指定時はファイルにも完全なコードを書き出す
        if (codegen_output) |out_path| {
            const file = std.fs.cwd().createFile(out_path, .{}) catch |err| {
                var buf: [256]u8 = undefined;
                const msg = std.fmt.bufPrint(&buf, "Error: could not create file '{s}': {}\n", .{ out_path, err }) catch "Error: could not create output file\n";
                err_file.writeAll(msg) catch {};
                std.process.exit(1);
            };
            defer file.close();

            var file_buf: [4096]u8 = undefined;
            var file_writer = file.writer(&file_buf);
            gen.generateCode(&file_writer.interface) catch |err| {
                var buf: [256]u8 = undefined;
                const msg = std.fmt.bufPrint(&buf, "Error: failed to write code: {}\n", .{err}) catch "Error: failed to write code\n";
                err_file.writeAll(msg) catch {};
                std.process.exit(1);
            };

            const stderr = std.fs.File.stderr();
            var stderr_buf: [256]u8 = undefined;
            var stderr_writer = stderr.writer(&stderr_buf);
            stderr_writer.interface.print("Code written to: {s}\n", .{out_path}) catch {};
            stderr_writer.interface.flush() catch {};
        }
        return;
    }

    if (test_ocr) {
        // OCR テスト: ウィンドウをキャプチャしてテキスト認識結果を表示
        const stdout = std.fs.File.stdout();
        var stdout_buf: [4096]u8 = undefined;
        var writer = stdout.writer(&stdout_buf);

        // 最初の AXWindow を探す
        const children = app.getChildren(allocator) catch {
            try err_file.writeAll("Error: could not get children\n");
            std.process.exit(1);
        };
        defer {
            for (children) |child| child.deinit();
            allocator.free(children);
        }

        var window: ?Element = null;
        for (children) |child| {
            const role = child.getRole(allocator) catch continue;
            defer allocator.free(role);
            if (std.mem.eql(u8, role, "AXWindow")) {
                window = child;
                break;
            }
        }

        const win = window orelse {
            try err_file.writeAll("Error: no AXWindow found\n");
            std.process.exit(1);
        };

        const position = win.getPosition() catch {
            try err_file.writeAll("Error: could not get window position\n");
            std.process.exit(1);
        };
        const size = win.getSize() catch {
            try err_file.writeAll("Error: could not get window size\n");
            std.process.exit(1);
        };

        try writer.interface.print("Window: pos=({d:.0}, {d:.0}) size={d:.0}x{d:.0}\n", .{ position.x, position.y, size.width, size.height });
        try writer.interface.flush();

        // Screen Recording 権限チェック
        if (!screenshot.hasScreenCaptureAccess()) {
            _ = screenshot.requestScreenCaptureAccess();
            try err_file.writeAll("Error: Screen Recording permission not granted.\nGrant permission in: System Settings > Privacy & Security > Screen Recording\n");
            std.process.exit(1);
        }

        const wid = win.getWindowId() catch |err| {
            var buf: [256]u8 = undefined;
            const msg = std.fmt.bufPrint(&buf, "Error: could not get window ID: {}\n", .{err}) catch "Error: could not get window ID\n";
            try err_file.writeAll(msg);
            std.process.exit(1);
        };
        try writer.interface.print("Window ID: {d}\n", .{wid});
        try writer.interface.flush();

        const capture = screenshot.captureWindow(wid) catch |err| {
            var buf: [256]u8 = undefined;
            const msg = std.fmt.bufPrint(&buf, "Error: could not capture window: {}\n", .{err}) catch "Error: could not capture window\n";
            try err_file.writeAll(msg);
            std.process.exit(1);
        };
        defer capture.deinit();

        try writer.interface.print("Recognizing text...\n", .{});
        try writer.interface.flush();

        const observations = ocr.recognizeText(allocator, capture.image) catch |err| {
            var buf: [256]u8 = undefined;
            const msg = std.fmt.bufPrint(&buf, "Error: OCR failed: {}\n", .{err}) catch "Error: OCR failed\n";
            try err_file.writeAll(msg);
            std.process.exit(1);
        };
        defer ocr.freeObservations(allocator, observations);

        try writer.interface.print("Found {d} text regions:\n", .{observations.len});
        for (observations, 0..) |obs, idx| {
            const screen_pt = ocr.normalizedToScreen(obs.bounds, size.width, size.height, position);
            try writer.interface.print("  [{d}] \"{s}\" confidence={d:.2} screen=({d:.0}, {d:.0})\n", .{ idx, obs.text, obs.confidence, screen_pt.x, screen_pt.y });
        }
        try writer.interface.flush();
        return;
    }

    if (test_mouse) {
        // マウスクリックテスト: ウィンドウ中央をクリック
        const stdout = std.fs.File.stdout();
        var stdout_buf: [4096]u8 = undefined;
        var writer = stdout.writer(&stdout_buf);

        const children = app.getChildren(allocator) catch {
            try err_file.writeAll("Error: could not get children\n");
            std.process.exit(1);
        };
        defer {
            for (children) |child| child.deinit();
            allocator.free(children);
        }

        var window: ?Element = null;
        for (children) |child| {
            const role = child.getRole(allocator) catch continue;
            defer allocator.free(role);
            if (std.mem.eql(u8, role, "AXWindow")) {
                window = child;
                break;
            }
        }

        const win = window orelse {
            try err_file.writeAll("Error: no AXWindow found\n");
            std.process.exit(1);
        };

        const position = win.getPosition() catch {
            try err_file.writeAll("Error: could not get window position\n");
            std.process.exit(1);
        };
        const size = win.getSize() catch {
            try err_file.writeAll("Error: could not get window size\n");
            std.process.exit(1);
        };

        // ウィンドウ中央をクリック
        const center_x = position.x + size.width / 2.0;
        const center_y = position.y + size.height / 2.0;

        try writer.interface.print("Window: pos=({d:.0}, {d:.0}) size={d:.0}x{d:.0}\n", .{ position.x, position.y, size.width, size.height });
        try writer.interface.print("Clicking center: ({d:.0}, {d:.0})\n", .{ center_x, center_y });
        try writer.interface.flush();

        mouse.clickAt(center_x, center_y) catch {
            try err_file.writeAll("Error: mouse click failed\n");
            std.process.exit(1);
        };

        try writer.interface.print("Click sent successfully.\n", .{});
        try writer.interface.flush();
        return;
    }

    // テキストダンプ
    var stdout_buf: [4096]u8 = undefined;
    var writer = std.fs.File.stdout().writer(&stdout_buf);
    try dumpTree(allocator, &writer.interface, app, 0);
    try writer.interface.flush();
}

// --- Codegen シグナルハンドリング ---

var global_codegen: ?*codegen_mod.Codegen = null;

fn setupCodegenSignalHandler(gen: *codegen_mod.Codegen) void {
    global_codegen = gen;
    const act = std.posix.Sigaction{
        .handler = .{ .handler = codegenSignalHandler },
        .mask = std.posix.sigemptyset(),
        .flags = 0,
    };
    std.posix.sigaction(std.posix.SIG.INT, &act, null);
}

fn codegenSignalHandler(_: c_int) callconv(.c) void {
    if (global_codegen) |gen| {
        gen.stop();
    }
}

fn dumpTree(
    allocator: std.mem.Allocator,
    writer: *std.Io.Writer,
    element: Element,
    depth: usize,
) !void {
    // インデント
    for (0..depth) |_| {
        try writer.writeAll("  ");
    }

    // Role を出力
    const role = element.getRole(allocator) catch {
        try writer.writeAll("(unknown)\n");
        return;
    };
    defer allocator.free(role);
    try writer.writeAll(role);

    // Title があれば出力
    if (element.getTitle(allocator)) |title| {
        defer allocator.free(title);
        if (title.len > 0) {
            try writer.print(" \"{s}\"", .{title});
        }
    } else |_| {}

    // Value があれば出力 (AXStaticText 等)
    if (element.getValue(allocator)) |value| {
        defer allocator.free(value);
        if (value.len > 0) {
            try writer.print(" (value: \"{s}\")", .{value});
        }
    } else |_| {}

    try writer.writeAll("\n");

    // 子要素を再帰ダンプ
    const children = element.getChildren(allocator) catch return;
    defer {
        for (children) |child| {
            child.deinit();
        }
        allocator.free(children);
    }

    for (children) |child| {
        try dumpTree(allocator, writer, child, depth + 1);
    }
}

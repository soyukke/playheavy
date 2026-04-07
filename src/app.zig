// 高レベル App API
//
// auto-wait 内蔵・allocator 隠蔽で、Playwright 的な1行操作を提供する。
// C API (capi.zig) と Python バインディングの基盤。

const std = @import("std");
const Element = @import("ax/element.zig").Element;
const cf = @import("ax/cf.zig");
const c = @import("ax/bindings.zig");
const query_mod = @import("query.zig");
const mouse = @import("mouse.zig");
const keyboard = @import("keyboard.zig");
const wait_mod = @import("wait.zig");
const image_compare = @import("image_compare.zig");
const protocol = @import("protocol.zig");
const InspectorClient = @import("inspector_client.zig").InspectorClient;

/// Playwright 風セレクタ。role/title は Accessibility API、text は OCR で検索する。
pub const Selector = struct {
    role: ?[]const u8 = null,
    title: ?[]const u8 = null,
    description: ?[]const u8 = null,
    text: ?[]const u8 = null,

    fn toQuery(self: Selector) query_mod.Query {
        return .{
            .role = self.role,
            .title = self.title,
            .description = self.description,
        };
    }
};

/// macOS ネイティブアプリの高レベル E2E テストハンドル。
pub const App = struct {
    allocator: std.mem.Allocator,
    pid: ?c_int,
    root: ?Element,
    window: ?Element,
    window_id: ?c.CGWindowID,
    inspector: ?InspectorClient,
    timeout_ms: u64,
    poll_interval_ms: u64,
    last_error_buf: [1024]u8,
    last_error_len: usize,

    /// PID を指定してアプリに接続する (Accessibility API)。
    pub fn init(allocator: std.mem.Allocator, pid: c_int) !App {
        const root = try Element.fromPid(pid);
        var app = App{
            .allocator = allocator,
            .pid = pid,
            .root = root,
            .window = null,
            .window_id = null,
            .inspector = null,
            .timeout_ms = 5000,
            .poll_interval_ms = 100,
            .last_error_buf = undefined,
            .last_error_len = 0,
        };
        app.resolveWindow();
        return app;
    }

    /// Inspector プロトコルで接続する (ゲーム等 AX 非対応アプリ用)。
    pub fn connect(allocator: std.mem.Allocator, port: u16) !App {
        var client = try InspectorClient.connect(allocator, port);
        _ = client.ping() catch {};
        return .{
            .allocator = allocator,
            .pid = null,
            .root = null,
            .window = null,
            .window_id = null,
            .inspector = client,
            .timeout_ms = 5000,
            .poll_interval_ms = 100,
            .last_error_buf = undefined,
            .last_error_len = 0,
        };
    }

    /// アプリ名を指定して起動し、接続する。内部で `open -a` を実行する。
    pub fn launch(allocator: std.mem.Allocator, app_name: []const u8) !App {
        // `open -a <app_name>` でアプリを起動
        const app_name_z = try allocator.dupeZ(u8, app_name);
        defer allocator.free(app_name_z);

        var child = std.process.Child.init(
            &.{ "/usr/bin/open", "-a", app_name_z },
            allocator,
        );
        _ = try child.spawnAndWait();

        // PID をポーリングで取得 (起動完了まで待機)
        var timer = try std.time.Timer.start();
        const timeout_ns: u64 = 10_000 * std.time.ns_per_ms;
        const interval_ns: u64 = 200 * std.time.ns_per_ms;

        while (true) {
            if (findPidByName(allocator, app_name)) |pid| {
                // 少し待ってから接続 (AX ツリー構築待ち)
                std.Thread.sleep(500 * std.time.ns_per_ms);
                return App.init(allocator, pid);
            }

            if (timer.read() >= timeout_ns) {
                return error.Timeout;
            }
            std.Thread.sleep(interval_ns);
        }
    }

    pub fn deinit(self: *App) void {
        if (self.inspector) |*ic| ic.close();
        if (self.window) |w| w.deinit();
        if (self.root) |r| r.deinit();
    }

    /// アプリを終了する (SIGTERM)。
    pub fn terminate(self: *App) !void {
        const pid = self.pid orelse return error.Failure;
        std.posix.kill(pid, std.posix.SIG.TERM) catch return error.Failure;
        self.deinit();
        self.root = null;
        self.window = null;
        self.window_id = null;
        self.pid = null;
    }

    /// デフォルトタイムアウト (ms) を変更する。
    pub fn setTimeout(self: *App, ms: u64) void {
        self.timeout_ms = ms;
    }

    // ================================================================
    // 操作 API — auto-wait 内蔵
    // ================================================================

    /// 要素をクリックする。Inspector 接続時はプロトコル経由、それ以外は AX/OCR。
    /// AXPress が使えない要素 (テキストフィールド等) には座標クリックにフォールバックする。
    pub fn click(self: *App, selector: Selector) !void {
        if (self.inspector) |*ic| {
            try ic.clickByName(selector.title orelse selector.text orelse return error.AssertionFailed);
            return;
        }
        if (selector.text) |text| {
            try self.clickByText(text);
            return;
        }
        const elem = try self.waitAndFind(selector.toQuery());
        defer elem.deinit();
        query_mod.click(elem) catch {
            // AXPress 非対応 → 座標クリックにフォールバック
            const pos = try elem.getPosition();
            const size = try elem.getSize();
            try mouse.clickAt(pos.x + size.width / 2.0, pos.y + size.height / 2.0);
        };
    }

    /// OCR でテキストを検索し、見つかった座標をクリックする (auto-wait)。
    pub fn clickByText(self: *App, text: []const u8) !void {
        const win = try self.getWindow();
        const match = try wait_mod.waitForText(self.allocator, win, text, self.waitOptions());
        defer self.allocator.free(match.text);
        try mouse.clickAt(match.screen_point.x, match.screen_point.y);
    }

    /// テキストフィールドに値を入力する (auto-wait)。
    pub fn fill(self: *App, selector: Selector, value: []const u8) !void {
        const elem = try self.waitAndFind(selector.toQuery());
        defer elem.deinit();
        const value_z = try self.allocator.dupeZ(u8, value);
        defer self.allocator.free(value_z);
        try query_mod.setValue(elem, value_z);
    }

    /// 要素のテキストを取得する。Inspector 接続時はプロトコル経由。
    /// 返された文字列は caller が allocator.free する。
    pub fn getText(self: *App, selector: Selector) ![]const u8 {
        if (self.inspector) |*ic| {
            return ic.getTextByName(selector.title orelse selector.text orelse return error.AssertionFailed);
        }
        const elem = try self.waitAndFind(selector.toQuery());
        defer elem.deinit();
        return elem.getValue(self.allocator);
    }

    // ================================================================
    // キーボード API
    // ================================================================

    /// キーを押す。name は "Enter", "Tab", "a" 等のキー名。
    pub fn press(self: *App, key_name: []const u8, modifiers: keyboard.Modifiers) !void {
        _ = self;
        try keyboard.pressKey(key_name, modifiers);
    }

    /// 複合キーを1回の呼び出しで送信する。例: "Cmd+Shift+a", "Ctrl+c"。
    pub fn hotkey(self: *App, combo: []const u8) !void {
        _ = self;
        try keyboard.hotkey(combo);
    }

    /// 文字列をタイプする (1文字ずつキーイベント送信)。
    pub fn typeText(self: *App, text: []const u8) !void {
        _ = self;
        try keyboard.typeText(text);
    }

    // ================================================================
    // スクロール API
    // ================================================================

    /// スクロールする。deltaY > 0 は上方向。
    pub fn scroll(self: *App, deltaX: i32, deltaY: i32) !void {
        _ = self;
        try mouse.scroll(deltaX, deltaY);
    }

    /// 要素の中心にカーソルを移動してからスクロールする。
    pub fn scrollAt(self: *App, selector: Selector, deltaX: i32, deltaY: i32) !void {
        const elem = try self.waitAndFind(selector.toQuery());
        defer elem.deinit();
        const pos = try elem.getPosition();
        const size = try elem.getSize();
        try mouse.scrollAt(pos.x + size.width / 2.0, pos.y + size.height / 2.0, deltaX, deltaY);
    }

    /// 要素にフォーカスを設定する (AXFocused = true)。
    pub fn focusElement(self: *App, selector: Selector) !void {
        const elem = try self.waitAndFind(selector.toQuery());
        defer elem.deinit();
        try query_mod.focus(elem);
    }

    /// ウィンドウを前面に出す (AXRaise)。
    pub fn raiseWindow(self: *App) !void {
        const win = try self.getWindow();
        try query_mod.raise(win);
    }

    // ================================================================
    // 要素状態 API
    // ================================================================

    /// 要素が有効 (enabled) かどうかを返す。
    pub fn isEnabled(self: *App, selector: Selector) !bool {
        const elem = try self.waitAndFind(selector.toQuery());
        defer elem.deinit();
        return elem.isEnabled();
    }

    /// 要素がフォーカスを持っているかどうかを返す。
    pub fn isFocused(self: *App, selector: Selector) !bool {
        const elem = try self.waitAndFind(selector.toQuery());
        defer elem.deinit();
        return elem.isFocused();
    }

    /// 要素が可視かどうかを返す。
    pub fn isVisible(self: *App, selector: Selector) !bool {
        const elem = try self.waitAndFind(selector.toQuery());
        defer elem.deinit();
        return elem.isVisible();
    }

    /// チェックボックス/トグルがチェック状態かどうかを返す。
    /// AXValue が "1" なら checked。
    pub fn isChecked(self: *App, selector: Selector) !bool {
        const elem = try self.waitAndFind(selector.toQuery());
        defer elem.deinit();
        const value = elem.getValue(self.allocator) catch return false;
        defer self.allocator.free(value);
        return std.mem.eql(u8, value, "1");
    }

    // ================================================================
    // リトライ付きアサーション (expect API)
    // ================================================================

    /// 要素のテキスト (AXValue) が期待値になるまで待機する (auto-retry)。
    /// Playwright の expect(locator).to_have_text() 相当。
    pub fn expectText(self: *App, selector: Selector, expected: []const u8) !void {
        const root = self.root orelse return error.Failure;
        try wait_mod.waitForValue(self.allocator, root, selector.toQuery(), expected, self.waitOptions());
    }

    /// 要素のタイトル (AXTitle) が期待値になるまで待機する (auto-retry)。
    pub fn expectTitle(self: *App, selector: Selector, expected: []const u8) !void {
        const root = self.root orelse return error.Failure;
        try wait_mod.waitForTitle(self.allocator, root, selector.toQuery(), expected, self.waitOptions());
    }

    /// 要素が有効 (enabled) になるまで待機する (auto-retry)。
    pub fn expectEnabled(self: *App, selector: Selector) !void {
        const root = self.root orelse return error.Failure;
        try wait_mod.waitForEnabled(self.allocator, root, selector.toQuery(), self.waitOptions());
    }

    // ================================================================
    // 待機 API
    // ================================================================

    /// OCR テキストが画面に現れるまで待機する。
    pub fn waitForText(self: *App, text: []const u8) !query_mod.TextMatch {
        const win = try self.getWindow();
        return wait_mod.waitForText(self.allocator, win, text, self.waitOptions());
    }

    /// 画面が安定する (変化しなくなる) まで待機する。
    pub fn waitForStable(self: *App) !void {
        const wid = try self.getWindowId();
        try wait_mod.waitForStable(self.allocator, wid, .{
            .timeout_ms = self.timeout_ms,
        });
    }

    /// AX 要素が出現するまで待機する。返された Element は caller が deinit する。
    pub fn waitForElement(self: *App, selector: Selector) !Element {
        return self.waitAndFind(selector.toQuery());
    }

    // ================================================================
    // スクリーンショット
    // ================================================================

    /// スクリーンショットをベースラインと比較する。
    pub fn assertScreenshot(self: *App, name: []const u8, threshold: f64) !image_compare.CompareResult {
        const wid = try self.getWindowId();
        return image_compare.assertScreenshot(self.allocator, wid, name, threshold, .{});
    }

    // ================================================================
    // Internal
    // ================================================================

    fn resolveWindow(self: *App) void {
        if (self.window != null) return;
        const root = self.root orelse return;
        const w = query_mod.findElement(self.allocator, root, .{ .role = "AXWindow" }) catch return;
        self.window = w;
        self.window_id = w.getWindowId() catch null;

        // AX ツリーをウォームアップ（macOS が内部キャッシュを構築するよう促す）
        self.warmupTree(w);
    }

    fn getWindow(self: *App) !Element {
        if (self.window) |w| return w;
        const root = self.root orelse return error.Failure;
        const w = try wait_mod.waitForElement(self.allocator, root, .{ .role = "AXWindow" }, self.waitOptions());
        self.window = w;
        self.window_id = w.getWindowId() catch null;
        return w;
    }

    fn getWindowId(self: *App) !c.CGWindowID {
        _ = try self.getWindow();
        return self.window_id orelse error.Failure;
    }

    /// AX ツリーを再帰走査して macOS 内部キャッシュを構築する。
    fn warmupTree(self: *App, element: Element) void {
        // description を取得して即解放（キャッシュ目的）
        if (element.getDescription(self.allocator)) |desc| {
            self.allocator.free(desc);
        } else |_| {}

        const children = element.getChildren(self.allocator) catch return;
        defer {
            for (children) |child| child.deinit();
            self.allocator.free(children);
        }

        for (children) |child| {
            self.warmupTree(child);
        }
    }

    fn waitAndFind(self: *App, q: query_mod.Query) !Element {
        const root = self.root orelse return error.Failure;
        return wait_mod.waitForElement(self.allocator, root, q, self.waitOptions());
    }

    fn waitOptions(self: *const App) wait_mod.WaitOptions {
        return .{
            .timeout_ms = self.timeout_ms,
            .poll_interval_ms = self.poll_interval_ms,
        };
    }

    /// エラーメッセージをバッファに記録する (C API 用)。
    pub fn setError(self: *App, comptime fmt: []const u8, args: anytype) void {
        const result = std.fmt.bufPrint(&self.last_error_buf, fmt, args) catch {
            self.last_error_len = 0;
            return;
        };
        self.last_error_len = result.len;
    }

    /// 最後のエラーメッセージを返す。
    pub fn getLastError(self: *App) ?[*:0]const u8 {
        if (self.last_error_len == 0) return null;
        if (self.last_error_len < self.last_error_buf.len) {
            self.last_error_buf[self.last_error_len] = 0;
            return @ptrCast(self.last_error_buf[0..self.last_error_len :0]);
        }
        self.last_error_buf[self.last_error_buf.len - 1] = 0;
        return @ptrCast(self.last_error_buf[0 .. self.last_error_buf.len - 1 :0]);
    }
};

/// プロセス名から PID を検索する (pgrep 使用)。
fn findPidByName(allocator: std.mem.Allocator, name: []const u8) ?c_int {
    const name_z = allocator.dupeZ(u8, name) catch return null;
    defer allocator.free(name_z);

    var child = std.process.Child.init(
        &.{ "/usr/bin/pgrep", name_z },
        allocator,
    );
    child.stdout_behavior = .Pipe;
    child.stderr_behavior = .Ignore;
    child.spawn() catch return null;

    const stdout = child.stdout orelse return null;
    var buf: [256]u8 = undefined;
    const n = stdout.read(&buf) catch return null;
    _ = child.wait() catch return null;

    if (n == 0) return null;

    // 最初の行を PID として解釈
    const line = std.mem.trimRight(u8, buf[0..n], "\n\r ");
    const first_line = if (std.mem.indexOfScalar(u8, line, '\n')) |idx| line[0..idx] else line;
    return std.fmt.parseInt(c_int, first_line, 10) catch null;
}

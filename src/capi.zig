// C ABI エクスポート — Python / 他言語バインディング用
//
// playheavy の高レベル App API を C 関数として公開する。
// `zig build dylib` で libplayheavy_c.dylib を生成。

const std = @import("std");
const playheavy = @import("playheavy");
const App = playheavy.app.App;
const keyboard = playheavy.keyboard;

const c_alloc = std.heap.c_allocator;

fn getApp(handle: *anyopaque) *App {
    return @ptrCast(@alignCast(handle));
}

fn span(ptr: ?[*:0]const u8) ?[]const u8 {
    return if (ptr) |p| std.mem.span(p) else null;
}

fn errToCode(err: anyerror) c_int {
    return switch (err) {
        error.Timeout => -1,
        error.AssertionFailed => -2,
        error.EventCreationFailed => -3,
        error.InvalidUIElement => -4,
        error.CaptureFailure => -5,
        error.Failure => -6,
        error.UnknownKey => -7,
        else => -99,
    };
}

/// セレクタ文字列をフォーマットする (エラーメッセージ用)。
fn fmtSelector(buf: *[256]u8, role: ?[]const u8, label: []const u8, label_val: ?[]const u8) []const u8 {
    const result = std.fmt.bufPrint(buf, "role={s}, {s}={s}", .{
        role orelse "*",
        label,
        label_val orelse "*",
    }) catch return "?";
    return result;
}

// ================================================================
// App ライフサイクル
// ================================================================

/// App を生成して opaque handle を返す。失敗時は null。
export fn ph_app_create(pid: c_int) ?*anyopaque {
    const app = c_alloc.create(App) catch return null;
    app.* = App.init(c_alloc, pid) catch {
        c_alloc.destroy(app);
        return null;
    };
    return @ptrCast(app);
}

/// Inspector プロトコルで接続する (ゲーム等 AX 非対応アプリ用)。
export fn ph_app_connect(port: u16) ?*anyopaque {
    const app = c_alloc.create(App) catch return null;
    app.* = App.connect(c_alloc, port) catch {
        c_alloc.destroy(app);
        return null;
    };
    return @ptrCast(app);
}

/// App を破棄する。
export fn ph_app_destroy(handle: *anyopaque) void {
    const app = getApp(handle);
    app.deinit();
    c_alloc.destroy(app);
}

// ================================================================
// 操作
// ================================================================

/// role/title/description 指定で要素をクリック (auto-wait)。
export fn ph_click(handle: *anyopaque, role: ?[*:0]const u8, title: ?[*:0]const u8) c_int {
    const app = getApp(handle);
    app.click(.{ .role = span(role), .title = span(title) }) catch |e| {
        var sel_buf: [256]u8 = undefined;
        const sel = fmtSelector(&sel_buf, span(role), "title", span(title));
        app.setError("click({s}): {s}", .{ sel, @errorName(e) });
        return errToCode(e);
    };
    return 0;
}

/// role/description 指定で要素をクリック (auto-wait)。Calculator 等 AXTitle がないアプリ用。
export fn ph_click_desc(handle: *anyopaque, role: ?[*:0]const u8, description: ?[*:0]const u8) c_int {
    const app = getApp(handle);
    app.click(.{ .role = span(role), .description = span(description) }) catch |e| {
        var sel_buf: [256]u8 = undefined;
        const sel = fmtSelector(&sel_buf, span(role), "desc", span(description));
        app.setError("click({s}): {s}", .{ sel, @errorName(e) });
        return errToCode(e);
    };
    return 0;
}

/// OCR テキスト検索でクリック (auto-wait)。
export fn ph_click_by_text(handle: *anyopaque, text: [*:0]const u8) c_int {
    const app = getApp(handle);
    const text_s = std.mem.span(text);
    app.clickByText(text_s) catch |e| {
        app.setError("clickByText(\"{s}\"): {s}", .{ text_s, @errorName(e) });
        return errToCode(e);
    };
    return 0;
}

/// テキストフィールドに値を入力 (auto-wait)。
export fn ph_fill(handle: *anyopaque, role: ?[*:0]const u8, title: ?[*:0]const u8, value: [*:0]const u8) c_int {
    const app = getApp(handle);
    app.fill(.{ .role = span(role), .title = span(title) }, std.mem.span(value)) catch |e| {
        var sel_buf: [256]u8 = undefined;
        const sel = fmtSelector(&sel_buf, span(role), "title", span(title));
        app.setError("fill({s}): {s}", .{ sel, @errorName(e) });
        return errToCode(e);
    };
    return 0;
}

/// 要素の AXValue テキストを取得。成功時はテキスト長、失敗時は負のエラーコード。
export fn ph_get_text(handle: *anyopaque, role: ?[*:0]const u8, title: ?[*:0]const u8, out_buf: [*]u8, buf_size: usize) c_int {
    const app = getApp(handle);
    const text = app.getText(.{ .role = span(role), .title = span(title) }) catch |e| {
        var sel_buf: [256]u8 = undefined;
        const sel = fmtSelector(&sel_buf, span(role), "title", span(title));
        app.setError("getText({s}): {s}", .{ sel, @errorName(e) });
        return errToCode(e);
    };
    defer c_alloc.free(text);

    if (text.len >= buf_size) {
        app.setError("buffer too small: need {d}, got {d}", .{ text.len + 1, buf_size });
        return -10;
    }
    @memcpy(out_buf[0..text.len], text);
    out_buf[text.len] = 0;
    return @intCast(text.len);
}

// ================================================================
// スクリーンショット
// ================================================================

/// PID 指定でスクリーンショットを取得し、PNG データをバッファに書き込む。
/// 成功時は PNG データのバイト数を返す。失敗時は負のエラーコード。
export fn ph_screenshot_pid(pid: c_int, out_buf: [*]u8, buf_size: usize) c_int {
    const screenshot = playheavy.screenshot;
    const capture = screenshot.captureWindowByPid(pid) catch return -5;
    defer capture.deinit();

    const png = screenshot.imageToPng(capture.image) catch return -6;
    defer png.deinit();

    const data = png.slice();
    if (data.len > buf_size) {
        return -10; // バッファ不足
    }
    @memcpy(out_buf[0..data.len], data);
    return @intCast(data.len);
}

/// ベースライン比較。match_ratio < threshold なら負のエラーコード。
export fn ph_assert_screenshot(handle: *anyopaque, name: [*:0]const u8, threshold: f64) c_int {
    const app = getApp(handle);
    const name_s = std.mem.span(name);
    const result = app.assertScreenshot(name_s, threshold) catch |e| {
        app.setError("assertScreenshot(\"{s}\"): {s}", .{ name_s, @errorName(e) });
        return errToCode(e);
    };
    if (result.match_ratio < threshold) {
        app.setError("assertScreenshot(\"{s}\"): mismatch ratio={d:.4} < threshold={d:.4}", .{ name_s, result.match_ratio, threshold });
        return -2;
    }
    return 0;
}

// ================================================================
// 待機
// ================================================================

/// OCR テキスト出現待ち。timeout_ms=0 ならデフォルトタイムアウト使用。
export fn ph_wait_for_text(handle: *anyopaque, text: [*:0]const u8, timeout_ms: u64) c_int {
    const app = getApp(handle);
    const old_timeout = app.timeout_ms;
    if (timeout_ms > 0) app.setTimeout(timeout_ms);
    defer app.setTimeout(old_timeout);

    const text_s = std.mem.span(text);
    const match = app.waitForText(text_s) catch |e| {
        app.setError("waitForText(\"{s}\", timeout={d}ms): {s}", .{ text_s, app.timeout_ms, @errorName(e) });
        return errToCode(e);
    };
    c_alloc.free(match.text);
    return 0;
}

/// 画面安定待ち。timeout_ms=0 ならデフォルトタイムアウト使用。
export fn ph_wait_for_stable(handle: *anyopaque, timeout_ms: u64) c_int {
    const app = getApp(handle);
    const old_timeout = app.timeout_ms;
    if (timeout_ms > 0) app.setTimeout(timeout_ms);
    defer app.setTimeout(old_timeout);

    app.waitForStable() catch |e| {
        app.setError("waitForStable(timeout={d}ms): {s}", .{ app.timeout_ms, @errorName(e) });
        return errToCode(e);
    };
    return 0;
}

// ================================================================
// 設定・ユーティリティ
// ================================================================

/// デフォルトタイムアウト (ms) を変更する。
export fn ph_set_timeout(handle: *anyopaque, timeout_ms: u64) void {
    const app = getApp(handle);
    app.setTimeout(timeout_ms);
}

/// 最後のエラーメッセージを返す。エラーがなければ null。
export fn ph_last_error(handle: *anyopaque) ?[*:0]const u8 {
    const app = getApp(handle);
    return app.getLastError();
}

// ================================================================
// アプリ起動・終了
// ================================================================

/// アプリ名で起動し、opaque handle を返す。失敗時は null。
export fn ph_app_launch(app_name: [*:0]const u8) ?*anyopaque {
    const app = c_alloc.create(App) catch return null;
    app.* = App.launch(c_alloc, std.mem.span(app_name)) catch {
        c_alloc.destroy(app);
        return null;
    };
    return @ptrCast(app);
}

/// アプリを終了する (SIGTERM)。
export fn ph_app_terminate(handle: *anyopaque) c_int {
    const app = getApp(handle);
    app.terminate() catch |e| {
        app.setError("terminate: {s}", .{@errorName(e)});
        return errToCode(e);
    };
    return 0;
}

// ================================================================
// フォーカス・ウィンドウ
// ================================================================

/// 要素にフォーカスを設定する (AXFocused = true)。
export fn ph_focus(handle: *anyopaque, role: ?[*:0]const u8, title: ?[*:0]const u8) c_int {
    const app = getApp(handle);
    app.focusElement(.{ .role = span(role), .title = span(title) }) catch |e| {
        var sel_buf: [256]u8 = undefined;
        const sel = fmtSelector(&sel_buf, span(role), "title", span(title));
        app.setError("focus({s}): {s}", .{ sel, @errorName(e) });
        return errToCode(e);
    };
    return 0;
}

/// ウィンドウを前面に出す。
export fn ph_raise_window(handle: *anyopaque) c_int {
    const app = getApp(handle);
    app.raiseWindow() catch |e| {
        app.setError("raiseWindow: {s}", .{@errorName(e)});
        return errToCode(e);
    };
    return 0;
}

// ================================================================
// キーボード
// ================================================================

/// キーを押す。flags: 1=Shift, 2=Ctrl, 4=Alt, 8=Cmd。
export fn ph_press(handle: *anyopaque, key_name: [*:0]const u8, flags: u32) c_int {
    const app = getApp(handle);
    const key_s = std.mem.span(key_name);
    const modifiers = keyboard.Modifiers{
        .shift = (flags & 1) != 0,
        .control = (flags & 2) != 0,
        .alt = (flags & 4) != 0,
        .command = (flags & 8) != 0,
    };
    app.press(key_s, modifiers) catch |e| {
        app.setError("press(\"{s}\", flags={d}): {s}", .{ key_s, flags, @errorName(e) });
        return errToCode(e);
    };
    return 0;
}

/// 複合キーを1回で送信する。combo は "Cmd+Shift+a" 形式。
export fn ph_hotkey(handle: *anyopaque, combo: [*:0]const u8) c_int {
    const app = getApp(handle);
    const combo_s = std.mem.span(combo);
    app.hotkey(combo_s) catch |e| {
        app.setError("hotkey(\"{s}\"): {s}", .{ combo_s, @errorName(e) });
        return errToCode(e);
    };
    return 0;
}

/// 文字列をタイプする。
export fn ph_type_text(handle: *anyopaque, text: [*:0]const u8) c_int {
    const app = getApp(handle);
    const text_s = std.mem.span(text);
    app.typeText(text_s) catch |e| {
        app.setError("typeText(\"{s}\"): {s}", .{ text_s, @errorName(e) });
        return errToCode(e);
    };
    return 0;
}

// ================================================================
// スクロール
// ================================================================

/// スクロールイベントを送信する。
export fn ph_scroll(handle: *anyopaque, delta_x: i32, delta_y: i32) c_int {
    const app = getApp(handle);
    app.scroll(delta_x, delta_y) catch |e| {
        app.setError("scroll(dx={d}, dy={d}): {s}", .{ delta_x, delta_y, @errorName(e) });
        return errToCode(e);
    };
    return 0;
}

// ================================================================
// 要素状態
// ================================================================

/// 要素が有効か。1=true, 0=false, 負=エラー。
export fn ph_is_enabled(handle: *anyopaque, role: ?[*:0]const u8, title: ?[*:0]const u8) c_int {
    const app = getApp(handle);
    const result = app.isEnabled(.{ .role = span(role), .title = span(title) }) catch |e| {
        var sel_buf: [256]u8 = undefined;
        const sel = fmtSelector(&sel_buf, span(role), "title", span(title));
        app.setError("isEnabled({s}): {s}", .{ sel, @errorName(e) });
        return errToCode(e);
    };
    return if (result) 1 else 0;
}

/// 要素がフォーカスを持っているか。1=true, 0=false, 負=エラー。
export fn ph_is_focused(handle: *anyopaque, role: ?[*:0]const u8, title: ?[*:0]const u8) c_int {
    const app = getApp(handle);
    const result = app.isFocused(.{ .role = span(role), .title = span(title) }) catch |e| {
        var sel_buf: [256]u8 = undefined;
        const sel = fmtSelector(&sel_buf, span(role), "title", span(title));
        app.setError("isFocused({s}): {s}", .{ sel, @errorName(e) });
        return errToCode(e);
    };
    return if (result) 1 else 0;
}

/// 要素が可視か。1=true, 0=false, 負=エラー。
export fn ph_is_visible(handle: *anyopaque, role: ?[*:0]const u8, title: ?[*:0]const u8) c_int {
    const app = getApp(handle);
    const result = app.isVisible(.{ .role = span(role), .title = span(title) }) catch |e| {
        var sel_buf: [256]u8 = undefined;
        const sel = fmtSelector(&sel_buf, span(role), "title", span(title));
        app.setError("isVisible({s}): {s}", .{ sel, @errorName(e) });
        return errToCode(e);
    };
    return if (result) 1 else 0;
}

/// チェックボックスがチェック状態か。1=true, 0=false, 負=エラー。
export fn ph_is_checked(handle: *anyopaque, role: ?[*:0]const u8, title: ?[*:0]const u8) c_int {
    const app = getApp(handle);
    const result = app.isChecked(.{ .role = span(role), .title = span(title) }) catch |e| {
        var sel_buf: [256]u8 = undefined;
        const sel = fmtSelector(&sel_buf, span(role), "title", span(title));
        app.setError("isChecked({s}): {s}", .{ sel, @errorName(e) });
        return errToCode(e);
    };
    return if (result) 1 else 0;
}

// ================================================================
// リトライ付きアサーション
// ================================================================

/// 要素の AXValue が期待値になるまで待機する (auto-retry)。
export fn ph_expect_text(handle: *anyopaque, role: ?[*:0]const u8, title: ?[*:0]const u8, expected: [*:0]const u8, timeout_ms: u64) c_int {
    const app = getApp(handle);
    const old_timeout = app.timeout_ms;
    if (timeout_ms > 0) app.setTimeout(timeout_ms);
    defer app.setTimeout(old_timeout);

    const expected_s = std.mem.span(expected);
    app.expectText(.{ .role = span(role), .title = span(title) }, expected_s) catch |e| {
        var sel_buf: [256]u8 = undefined;
        const sel = fmtSelector(&sel_buf, span(role), "title", span(title));
        app.setError("expectText({s}, expected=\"{s}\", timeout={d}ms): {s}", .{ sel, expected_s, app.timeout_ms, @errorName(e) });
        return errToCode(e);
    };
    return 0;
}

/// 要素の AXTitle が期待値になるまで待機する (auto-retry)。
export fn ph_expect_title(handle: *anyopaque, role: ?[*:0]const u8, title: ?[*:0]const u8, expected: [*:0]const u8, timeout_ms: u64) c_int {
    const app = getApp(handle);
    const old_timeout = app.timeout_ms;
    if (timeout_ms > 0) app.setTimeout(timeout_ms);
    defer app.setTimeout(old_timeout);

    const expected_s = std.mem.span(expected);
    app.expectTitle(.{ .role = span(role), .title = span(title) }, expected_s) catch |e| {
        var sel_buf: [256]u8 = undefined;
        const sel = fmtSelector(&sel_buf, span(role), "title", span(title));
        app.setError("expectTitle({s}, expected=\"{s}\", timeout={d}ms): {s}", .{ sel, expected_s, app.timeout_ms, @errorName(e) });
        return errToCode(e);
    };
    return 0;
}

/// 要素が有効 (enabled) になるまで待機する (auto-retry)。
export fn ph_expect_enabled(handle: *anyopaque, role: ?[*:0]const u8, title: ?[*:0]const u8, timeout_ms: u64) c_int {
    const app = getApp(handle);
    const old_timeout = app.timeout_ms;
    if (timeout_ms > 0) app.setTimeout(timeout_ms);
    defer app.setTimeout(old_timeout);

    app.expectEnabled(.{ .role = span(role), .title = span(title) }) catch |e| {
        var sel_buf: [256]u8 = undefined;
        const sel = fmtSelector(&sel_buf, span(role), "title", span(title));
        app.setError("expectEnabled({s}, timeout={d}ms): {s}", .{ sel, app.timeout_ms, @errorName(e) });
        return errToCode(e);
    };
    return 0;
}

// 待機戦略 (Wait Strategies)
//
// UI テストで必要な各種待機パターンを提供する。
// 条件ポーリング、画面安定待ち、OCR テキスト出現待ち、AX 要素出現待ち。

const std = @import("std");
const c = @import("ax/bindings.zig");
const cf = @import("ax/cf.zig");
const Element = @import("ax/element.zig").Element;
const screenshot = @import("screenshot.zig");
const image_compare = @import("image_compare.zig");
const ocr = @import("ocr.zig");
const query_mod = @import("query.zig");

pub const WaitError = error{
    Timeout,
};

/// 汎用待機オプション。
pub const WaitOptions = struct {
    timeout_ms: u64 = 5000,
    poll_interval_ms: u64 = 100,
};

/// 画面安定待ちオプション。
pub const StableOptions = struct {
    timeout_ms: u64 = 10000,
    stability_ms: u64 = 500,
    stability_threshold: f64 = 0.999,
    per_pixel_threshold: u8 = 2,
    region: ?image_compare.Region = null,
};

/// 汎用条件ポーリング。conditionFn が true を返すまで待機する。
pub fn waitUntil(
    conditionFn: *const fn () bool,
    options: WaitOptions,
) !void {
    var timer = try std.time.Timer.start();
    const timeout_ns = options.timeout_ms * std.time.ns_per_ms;
    const interval_ns = options.poll_interval_ms * std.time.ns_per_ms;

    while (true) {
        if (conditionFn()) return;

        if (timer.read() >= timeout_ns) {
            return error.Timeout;
        }

        std.Thread.sleep(interval_ns);
    }
}

/// 画面安定待ち。連続キャプチャを比較し、stability_ms の間変化がなければ安定と判定する。
///
/// アルゴリズム:
/// 1. キャプチャ A → stability_ms 待機 → キャプチャ B
/// 2. A と B を compare → match_ratio >= threshold → 安定 (return)
/// 3. 不一致 → A = B として 1 に戻る
/// 4. timeout_ms 超過 → error.Timeout
pub fn waitForStable(
    allocator: std.mem.Allocator,
    window_id: c.CGWindowID,
    options: StableOptions,
) !void {
    var timer = try std.time.Timer.start();
    const timeout_ns = options.timeout_ms * std.time.ns_per_ms;
    const stability_ns = options.stability_ms * std.time.ns_per_ms;

    // 最初のキャプチャ
    var prev_capture = try screenshot.captureWindow(window_id);
    var prev_pixels = try image_compare.getPixels(allocator, prev_capture.image);

    while (true) {
        // タイムアウトチェック
        if (timer.read() >= timeout_ns) {
            prev_pixels.deinit();
            prev_capture.deinit();
            return error.Timeout;
        }

        // stability_ms 待機
        std.Thread.sleep(stability_ns);

        // 次のキャプチャ
        const next_capture = screenshot.captureWindow(window_id) catch {
            prev_pixels.deinit();
            prev_capture.deinit();
            return error.Timeout;
        };
        const next_pixels = image_compare.getPixels(allocator, next_capture.image) catch {
            next_capture.deinit();
            prev_pixels.deinit();
            prev_capture.deinit();
            return error.Timeout;
        };

        // 比較
        const result = image_compare.compare(prev_pixels, next_pixels, options.per_pixel_threshold, options.region);

        if (result.match_ratio >= options.stability_threshold) {
            // 安定
            next_pixels.deinit();
            next_capture.deinit();
            prev_pixels.deinit();
            prev_capture.deinit();
            return;
        }

        // 不安定 → prev を更新して続行
        prev_pixels.deinit();
        prev_capture.deinit();
        prev_pixels = next_pixels;
        prev_capture = next_capture;
    }
}

/// OCR テキスト出現待ち。指定テキストが見つかるまでポーリングする。
pub fn waitForText(
    allocator: std.mem.Allocator,
    window: Element,
    search_text: []const u8,
    options: WaitOptions,
) !query_mod.TextMatch {
    var timer = try std.time.Timer.start();
    const timeout_ns = options.timeout_ms * std.time.ns_per_ms;
    const interval_ns = options.poll_interval_ms * std.time.ns_per_ms;

    while (true) {
        if (query_mod.findByText(allocator, window, search_text)) |match| {
            return match;
        } else |_| {}

        if (timer.read() >= timeout_ns) {
            return error.Timeout;
        }

        std.Thread.sleep(interval_ns);
    }
}

/// AX 要素出現待ち。指定クエリに一致する要素が見つかるまでポーリングする。
/// 返された Element は呼び出し側で deinit する必要がある。
pub fn waitForElement(
    allocator: std.mem.Allocator,
    root: Element,
    query: query_mod.Query,
    options: WaitOptions,
) !Element {
    var timer = try std.time.Timer.start();
    const timeout_ns = options.timeout_ms * std.time.ns_per_ms;
    const interval_ns = options.poll_interval_ms * std.time.ns_per_ms;

    while (true) {
        if (query_mod.findElement(allocator, root, query)) |elem| {
            return elem;
        } else |_| {}

        if (timer.read() >= timeout_ns) {
            return error.Timeout;
        }

        std.Thread.sleep(interval_ns);
    }
}

/// AX 要素の値 (AXValue) が期待値と一致するまでポーリングする。
pub fn waitForValue(
    allocator: std.mem.Allocator,
    root: Element,
    query: query_mod.Query,
    expected: []const u8,
    options: WaitOptions,
) !void {
    var timer = try std.time.Timer.start();
    const timeout_ns = options.timeout_ms * std.time.ns_per_ms;
    const interval_ns = options.poll_interval_ms * std.time.ns_per_ms;

    while (true) {
        if (query_mod.findElement(allocator, root, query)) |elem| {
            defer elem.deinit();
            if (elem.getValue(allocator)) |value| {
                defer allocator.free(value);
                if (std.mem.eql(u8, value, expected)) return;
            } else |_| {}
        } else |_| {}

        if (timer.read() >= timeout_ns) return error.Timeout;
        std.Thread.sleep(interval_ns);
    }
}

/// AX 要素のタイトル (AXTitle) が期待値と一致するまでポーリングする。
pub fn waitForTitle(
    allocator: std.mem.Allocator,
    root: Element,
    query: query_mod.Query,
    expected: []const u8,
    options: WaitOptions,
) !void {
    var timer = try std.time.Timer.start();
    const timeout_ns = options.timeout_ms * std.time.ns_per_ms;
    const interval_ns = options.poll_interval_ms * std.time.ns_per_ms;

    while (true) {
        if (query_mod.findElement(allocator, root, query)) |elem| {
            defer elem.deinit();
            if (elem.getTitle(allocator)) |title| {
                defer allocator.free(title);
                if (std.mem.eql(u8, title, expected)) return;
            } else |_| {}
        } else |_| {}

        if (timer.read() >= timeout_ns) return error.Timeout;
        std.Thread.sleep(interval_ns);
    }
}

/// AX 要素が有効 (AXEnabled=true) になるまで待機する。
pub fn waitForEnabled(
    allocator: std.mem.Allocator,
    root: Element,
    query: query_mod.Query,
    options: WaitOptions,
) !void {
    var timer = try std.time.Timer.start();
    const timeout_ns = options.timeout_ms * std.time.ns_per_ms;
    const interval_ns = options.poll_interval_ms * std.time.ns_per_ms;

    while (true) {
        if (query_mod.findElement(allocator, root, query)) |elem| {
            defer elem.deinit();
            if (elem.isEnabled() catch false) return;
        } else |_| {}

        if (timer.read() >= timeout_ns) return error.Timeout;
        std.Thread.sleep(interval_ns);
    }
}

// --- テスト ---

test "waitUntil: 即座に条件を満たす" {
    const cond = struct {
        fn f() bool {
            return true;
        }
    };
    try waitUntil(&cond.f, .{});
}

test "waitUntil: タイムアウト" {
    const cond = struct {
        fn f() bool {
            return false;
        }
    };
    const result = waitUntil(&cond.f, .{ .timeout_ms = 100, .poll_interval_ms = 10 });
    try std.testing.expectError(error.Timeout, result);
}

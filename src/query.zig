const std = @import("std");
const Element = @import("ax/element.zig").Element;
const cf = @import("ax/cf.zig");
const c = @import("ax/bindings.zig");
const mouse = @import("mouse.zig");
const ocr = @import("ocr.zig");
const screenshot = @import("screenshot.zig");
const image_compare = @import("image_compare.zig");
const wait = @import("wait.zig");

/// E2E テスト用クエリ。指定した条件に一致する UI 要素を検索する。
pub const Query = struct {
    role: ?[]const u8 = null,
    title: ?[]const u8 = null,
    description: ?[]const u8 = null,
    value: ?[]const u8 = null,
};

pub const QueryError = error{
    AssertionFailed,
};

/// ツリーを再帰探索し、最初に一致した要素を返す (retain 済み)。
pub fn findElement(allocator: std.mem.Allocator, root: Element, query: Query) !Element {
    // ルート自身をチェック
    if (try matchesQuery(allocator, root, query)) {
        cf.retain(root.ref);
        return root;
    }

    // 子要素を再帰探索
    const children = root.getChildren(allocator) catch return error.AssertionFailed;
    defer {
        for (children) |child| child.deinit();
        allocator.free(children);
    }

    for (children) |child| {
        if (findElement(allocator, child, query)) |found| {
            return found;
        } else |_| {}
    }

    return error.AssertionFailed;
}

/// ツリーを再帰探索し、一致する全要素を返す (各要素は retain 済み)。
pub fn findAll(allocator: std.mem.Allocator, root: Element, query: Query) ![]Element {
    var results: std.ArrayList(Element) = .empty;
    errdefer {
        for (results.items) |elem| elem.deinit();
        results.deinit(allocator);
    }

    try findAllRecursive(allocator, root, query, &results);
    return results.toOwnedSlice(allocator);
}

fn findAllRecursive(
    allocator: std.mem.Allocator,
    element: Element,
    query: Query,
    results: *std.ArrayList(Element),
) !void {
    if (try matchesQuery(allocator, element, query)) {
        cf.retain(element.ref);
        try results.append(allocator, element);
    }

    const children = element.getChildren(allocator) catch return;
    defer {
        for (children) |child| child.deinit();
        allocator.free(children);
    }

    for (children) |child| {
        try findAllRecursive(allocator, child, query, results);
    }
}

fn matchesQuery(allocator: std.mem.Allocator, element: Element, query: Query) !bool {
    if (query.role) |expected_role| {
        const role = element.getRole(allocator) catch return false;
        defer allocator.free(role);
        if (!std.mem.eql(u8, role, expected_role)) return false;
    }

    if (query.title) |expected_title| {
        const title = element.getTitle(allocator) catch return false;
        defer allocator.free(title);
        if (!std.mem.eql(u8, title, expected_title)) return false;
    }

    if (query.description) |expected_desc| {
        const desc = element.getDescription(allocator) catch return false;
        defer allocator.free(desc);
        if (!std.mem.eql(u8, desc, expected_desc)) return false;
    }

    if (query.value) |expected_value| {
        const value = element.getValue(allocator) catch return false;
        defer allocator.free(value);
        if (!std.mem.eql(u8, value, expected_value)) return false;
    }

    return true;
}

// --- アサーション ---

/// 要素が存在することを確認し、見つかった要素を返す。
pub fn assertExists(allocator: std.mem.Allocator, root: Element, query: Query) !Element {
    return findElement(allocator, root, query);
}

/// 要素のロールが期待値と一致することを確認する。
pub fn assertRole(allocator: std.mem.Allocator, element: Element, expected: []const u8) !void {
    const role = try element.getRole(allocator);
    defer allocator.free(role);
    if (!std.mem.eql(u8, role, expected)) return error.AssertionFailed;
}

/// 要素のタイトルが期待値と一致することを確認する。
pub fn assertTitle(allocator: std.mem.Allocator, element: Element, expected: []const u8) !void {
    const title = try element.getTitle(allocator);
    defer allocator.free(title);
    if (!std.mem.eql(u8, title, expected)) return error.AssertionFailed;
}

/// 要素の値が期待値と一致することを確認する。
pub fn assertValue(allocator: std.mem.Allocator, element: Element, expected: []const u8) !void {
    const value = try element.getValue(allocator);
    defer allocator.free(value);
    if (!std.mem.eql(u8, value, expected)) return error.AssertionFailed;
}

// --- アクション (便利ラッパー) ---

/// AXPress アクションを実行する (ボタンクリック等)。
pub fn click(element: Element) !void {
    try element.performAction("AXPress");
}

/// AXFocused 属性を true に設定する。
pub fn focus(element: Element) !void {
    try element.setAttributeValue("AXFocused", @ptrCast(c.kCFBooleanTrue));
}

/// AXRaise アクションを実行する (ウィンドウを前面に)。
pub fn raise(element: Element) !void {
    try element.performAction("AXRaise");
}

/// AXValue 属性に文字列を設定する (テキストフィールド等)。
pub fn setValue(element: Element, value: [*:0]const u8) !void {
    const cf_str = cf.createString(value) orelse return error.Failure;
    defer cf.release(cf_str);
    try element.setAttributeValue("AXValue", @ptrCast(cf_str));
}

// --- 座標ベースマウス操作 ---

/// 指定スクリーン座標で左クリックする。
pub fn clickAt(x: f64, y: f64) !void {
    try mouse.clickAt(x, y);
}

/// 指定スクリーン座標でダブルクリックする。
pub fn doubleClickAt(x: f64, y: f64) !void {
    try mouse.doubleClickAt(x, y);
}

/// 指定スクリーン座標で右クリックする。
pub fn rightClickAt(x: f64, y: f64) !void {
    try mouse.rightClickAt(x, y);
}

/// マウスカーソルを指定スクリーン座標に移動する。
pub fn moveTo(x: f64, y: f64) !void {
    try mouse.moveTo(x, y);
}

// --- OCR テキスト検索 ---

/// OCR で見つかったテキストとスクリーン座標。
pub const TextMatch = struct {
    text: []const u8,
    screen_point: c.CGPoint,
    confidence: f64,
};

/// ウィンドウをキャプチャし、OCR でテキストを検索する。
/// search_text を含む最初の TextObservation のスクリーン座標を返す。
pub fn findByText(allocator: std.mem.Allocator, window: Element, search_text: []const u8) !TextMatch {
    // ウィンドウの位置とサイズを取得
    const position = try window.getPosition();
    const size = try window.getSize();

    // ウィンドウをキャプチャ
    const window_id = try window.getWindowId();
    const capture = try screenshot.captureWindow(window_id);
    defer capture.deinit();

    // OCR 実行
    const observations = try ocr.recognizeText(allocator, capture.image);
    defer ocr.freeObservations(allocator, observations);

    // テキスト部分一致検索
    for (observations) |obs| {
        if (std.mem.indexOf(u8, obs.text, search_text) != null) {
            const screen_point = ocr.normalizedToScreen(
                obs.bounds,
                size.width,
                size.height,
                position,
            );
            return .{
                .text = try allocator.dupe(u8, obs.text),
                .screen_point = screen_point,
                .confidence = obs.confidence,
            };
        }
    }

    return error.AssertionFailed;
}

/// OCR でテキストを検索し、見つかった座標をクリックする。
pub fn clickByText(allocator: std.mem.Allocator, window: Element, search_text: []const u8) !void {
    const match = try findByText(allocator, window, search_text);
    defer allocator.free(match.text);
    try mouse.clickAt(match.screen_point.x, match.screen_point.y);
}

// --- Visual Regression ---

/// スクリーンショットをベースラインと比較する。
/// ベースラインが存在しない場合は現在のキャプチャを保存して成功とする。
pub fn assertScreenshot(
    allocator: std.mem.Allocator,
    window: Element,
    name: []const u8,
    threshold: f64,
    options: image_compare.AssertScreenshotOptions,
) !image_compare.CompareResult {
    const window_id = try window.getWindowId();
    return image_compare.assertScreenshot(allocator, window_id, name, threshold, options);
}

// --- 待機 ---

/// 汎用条件ポーリング。conditionFn が true を返すまで待機する。
pub fn waitUntil(conditionFn: *const fn () bool, options: wait.WaitOptions) !void {
    return wait.waitUntil(conditionFn, options);
}

/// 画面安定待ち。連続キャプチャを比較し、stability_ms の間変化がなければ安定と判定する。
pub fn waitForStable(allocator: std.mem.Allocator, window: Element, options: wait.StableOptions) !void {
    const window_id = try window.getWindowId();
    return wait.waitForStable(allocator, window_id, options);
}

/// OCR テキスト出現待ち。指定テキストが見つかるまでポーリングする。
pub fn waitForText(allocator: std.mem.Allocator, window: Element, search_text: []const u8, options: wait.WaitOptions) !TextMatch {
    return wait.waitForText(allocator, window, search_text, options);
}

/// OCR テキスト出現を待ち、見つかった座標をクリックする。
pub fn waitAndClickByText(allocator: std.mem.Allocator, window: Element, search_text: []const u8, options: wait.WaitOptions) !void {
    const match = try wait.waitForText(allocator, window, search_text, options);
    defer allocator.free(match.text);
    try mouse.clickAt(match.screen_point.x, match.screen_point.y);
}

/// AX 要素出現待ち。指定クエリに一致する要素が見つかるまでポーリングする。
/// 返された Element は呼び出し側で deinit する必要がある。
pub fn waitForElement(allocator: std.mem.Allocator, root: Element, query: Query, options: wait.WaitOptions) !Element {
    return wait.waitForElement(allocator, root, query, options);
}

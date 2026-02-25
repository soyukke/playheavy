// OCR テキスト認識 (Vision Framework)
//
// VNRecognizeTextRequest を使い、CGImage からテキストと座標を認識する。
// Objective-C ランタイム経由で Vision Framework を呼び出す。

const std = @import("std");
const c = @import("ax/bindings.zig");
const objc = @import("ax/objc.zig");

pub const OcrError = error{
    ClassNotFound,
    AllocFailed,
    InitFailed,
    RequestFailed,
    ResultError,
    OutOfMemory,
};

/// OCR 認識結果の1要素。
pub const TextObservation = struct {
    text: []const u8,
    bounds: c.CGRect,
    confidence: f64,

    pub fn deinit(self: TextObservation, allocator: std.mem.Allocator) void {
        allocator.free(self.text);
    }
};

/// CGImage からテキストを認識し、TextObservation の配列を返す。
/// 返された配列と各要素の text は allocator で管理される。
pub fn recognizeText(allocator: std.mem.Allocator, image: c.CGImageRef) OcrError![]TextObservation {
    // NSAutoreleasePool
    const pool_cls = objc.objc_getClass("NSAutoreleasePool") orelse return error.ClassNotFound;
    const sel_alloc = objc.sel_registerName("alloc");
    const sel_init = objc.sel_registerName("init");
    const sel_drain = objc.sel_registerName("drain");

    const allocFn: *const fn (*objc.Class, *objc.Sel) callconv(.c) objc.id = @ptrCast(&objc.objc_msgSend);
    const initFn: *const fn (objc.id, *objc.Sel) callconv(.c) objc.id = @ptrCast(&objc.objc_msgSend);
    const drainFn: *const fn (objc.id, *objc.Sel) callconv(.c) void = @ptrCast(&objc.objc_msgSend);

    const pool_raw = allocFn(pool_cls, sel_alloc);
    const pool = initFn(pool_raw, sel_init);
    defer drainFn(pool, sel_drain);

    // VNImageRequestHandler
    const handler_cls = objc.objc_getClass("VNImageRequestHandler") orelse return error.ClassNotFound;
    const handler_raw = allocFn(handler_cls, sel_alloc);

    // initWithCGImage:options:
    const sel_initWithCGImage = objc.sel_registerName("initWithCGImage:options:");
    const initWithCGImageFn: *const fn (objc.id, *objc.Sel, c.CGImageRef, objc.id) callconv(.c) objc.id = @ptrCast(&objc.objc_msgSend);

    // 空の NSDictionary を options として渡す
    const dict_cls = objc.objc_getClass("NSDictionary") orelse return error.ClassNotFound;
    const sel_dict = objc.sel_registerName("dictionary");
    const dictFn: *const fn (*objc.Class, *objc.Sel) callconv(.c) objc.id = @ptrCast(&objc.objc_msgSend);
    const empty_dict = dictFn(dict_cls, sel_dict);

    const handler = initWithCGImageFn(handler_raw, sel_initWithCGImage, image, empty_dict) orelse return error.InitFailed;

    // VNRecognizeTextRequest
    const request_cls = objc.objc_getClass("VNRecognizeTextRequest") orelse return error.ClassNotFound;
    const request_raw = allocFn(request_cls, sel_alloc);
    const request = initFn(request_raw, sel_init) orelse return error.InitFailed;

    // 日本語・英語を認識対象に設定
    const sel_setRecognitionLanguages = objc.sel_registerName("setRecognitionLanguages:");
    const setLangFn: *const fn (objc.id, *objc.Sel, objc.id) callconv(.c) void = @ptrCast(&objc.objc_msgSend);

    const nsarray_cls = objc.objc_getClass("NSArray") orelse return error.ClassNotFound;
    const nsstring_cls = objc.objc_getClass("NSString") orelse return error.ClassNotFound;

    // NSString を作成
    const sel_stringWithUTF8String = objc.sel_registerName("stringWithUTF8String:");
    const stringFn: *const fn (*objc.Class, *objc.Sel, [*:0]const u8) callconv(.c) objc.id = @ptrCast(&objc.objc_msgSend);

    const lang_ja = stringFn(nsstring_cls, sel_stringWithUTF8String, "ja");
    const lang_en = stringFn(nsstring_cls, sel_stringWithUTF8String, "en");

    // NSArray を作成
    const sel_arrayWithObjects_count = objc.sel_registerName("arrayWithObjects:count:");
    const langs = [_]objc.id{ lang_ja, lang_en };
    const arrayWithFn: *const fn (*objc.Class, *objc.Sel, [*]const objc.id, usize) callconv(.c) objc.id = @ptrCast(&objc.objc_msgSend);
    const lang_array = arrayWithFn(nsarray_cls, sel_arrayWithObjects_count, @constCast(&langs), 2);

    setLangFn(request, sel_setRecognitionLanguages, lang_array);

    // performRequests:error:
    const sel_perform = objc.sel_registerName("performRequests:error:");
    const performFn: *const fn (objc.id, *objc.Sel, objc.id, *objc.id) callconv(.c) bool = @ptrCast(&objc.objc_msgSend);

    // リクエスト配列を作成
    const requests = [_]objc.id{request};
    const request_array = arrayWithFn(nsarray_cls, sel_arrayWithObjects_count, @constCast(&requests), 1);

    var err: objc.id = null;
    const success = performFn(handler, sel_perform, request_array, &err);
    if (!success) return error.RequestFailed;

    // results を取得
    const sel_results = objc.sel_registerName("results");
    const resultsFn: *const fn (objc.id, *objc.Sel) callconv(.c) objc.id = @ptrCast(&objc.objc_msgSend);
    const results = resultsFn(request, sel_results) orelse return error.ResultError;

    const count = objc.arrayCount(results);
    var observations = allocator.alloc(TextObservation, count) catch return error.OutOfMemory;
    errdefer {
        for (observations) |obs| obs.deinit(allocator);
        allocator.free(observations);
    }

    // 各 observation からテキスト・信頼度・バウンディングボックスを取得
    const sel_topCandidates = objc.sel_registerName("topCandidates:");
    const topCandidatesFn: *const fn (objc.id, *objc.Sel, usize) callconv(.c) objc.id = @ptrCast(&objc.objc_msgSend);
    const sel_string = objc.sel_registerName("string");
    const stringGetFn: *const fn (objc.id, *objc.Sel) callconv(.c) objc.id = @ptrCast(&objc.objc_msgSend);
    const sel_confidence = objc.sel_registerName("confidence");
    const confidenceFn: *const fn (objc.id, *objc.Sel) callconv(.c) f32 = @ptrCast(&objc.objc_msgSend);
    const sel_boundingBox = objc.sel_registerName("boundingBox");
    const boundingBoxFn: *const fn (objc.id, *objc.Sel) callconv(.c) c.CGRect = @ptrCast(&objc.objc_msgSend);
    const sel_utf8string = objc.sel_registerName("UTF8String");
    const utf8Fn: *const fn (objc.id, *objc.Sel) callconv(.c) [*:0]const u8 = @ptrCast(&objc.objc_msgSend);

    var valid_count: usize = 0;
    for (0..count) |i| {
        const observation = objc.arrayObjectAtIndex(results, i) orelse continue;

        // topCandidates(1) で最良の候補を取得
        const candidates = topCandidatesFn(observation, sel_topCandidates, 1) orelse continue;
        if (objc.arrayCount(candidates) == 0) continue;
        const candidate = objc.arrayObjectAtIndex(candidates, 0) orelse continue;

        // テキスト取得
        const ns_string = stringGetFn(candidate, sel_string) orelse continue;
        const utf8_ptr = utf8Fn(ns_string, sel_utf8string);
        const text_len = std.mem.len(utf8_ptr);
        const text = allocator.dupe(u8, utf8_ptr[0..text_len]) catch return error.OutOfMemory;

        // 信頼度
        const confidence: f64 = @floatCast(confidenceFn(candidate, sel_confidence));

        // バウンディングボックス (正規化座標, 左下原点)
        const bounds = boundingBoxFn(observation, sel_boundingBox);

        observations[valid_count] = .{
            .text = text,
            .bounds = bounds,
            .confidence = confidence,
        };
        valid_count += 1;
    }

    // 有効な結果のみ返す
    if (valid_count < count) {
        const result = allocator.alloc(TextObservation, valid_count) catch return error.OutOfMemory;
        @memcpy(result, observations[0..valid_count]);
        allocator.free(observations);
        return result;
    }

    return observations;
}

/// Vision 正規化座標 (左下原点, 0-1) をスクリーン座標 (左上原点, ピクセル) に変換する。
/// バウンディングボックスの中心点を返す。
pub fn normalizedToScreen(
    bounds: c.CGRect,
    image_width: f64,
    image_height: f64,
    window_origin: c.CGPoint,
) c.CGPoint {
    const center_x = (bounds.origin.x + bounds.size.width / 2.0) * image_width + window_origin.x;
    const center_y = (1.0 - (bounds.origin.y + bounds.size.height / 2.0)) * image_height + window_origin.y;
    return .{ .x = center_x, .y = center_y };
}

/// TextObservation 配列を解放する。
pub fn freeObservations(allocator: std.mem.Allocator, observations: []TextObservation) void {
    for (observations) |obs| obs.deinit(allocator);
    allocator.free(observations);
}

// --- テスト ---

test "normalizedToScreen: 左上角" {
    // Vision 座標 (0, 1) の左上角 → スクリーン座標 (0, 0) + offset
    const bounds = c.CGRect{
        .origin = .{ .x = 0.0, .y = 0.9 },
        .size = .{ .width = 0.2, .height = 0.1 },
    };
    const result = normalizedToScreen(bounds, 1000.0, 800.0, .{ .x = 100.0, .y = 50.0 });
    // center_x = (0.0 + 0.1) * 1000 + 100 = 200
    // center_y = (1.0 - (0.9 + 0.05)) * 800 + 50 = 0.05 * 800 + 50 = 90
    try std.testing.expectApproxEqAbs(200.0, result.x, 0.01);
    try std.testing.expectApproxEqAbs(90.0, result.y, 0.01);
}

test "normalizedToScreen: 中央" {
    const bounds = c.CGRect{
        .origin = .{ .x = 0.4, .y = 0.4 },
        .size = .{ .width = 0.2, .height = 0.2 },
    };
    const result = normalizedToScreen(bounds, 1920.0, 1080.0, .{ .x = 0.0, .y = 0.0 });
    // center_x = (0.4 + 0.1) * 1920 = 960
    // center_y = (1.0 - (0.4 + 0.1)) * 1080 = 0.5 * 1080 = 540
    try std.testing.expectApproxEqAbs(960.0, result.x, 0.01);
    try std.testing.expectApproxEqAbs(540.0, result.y, 0.01);
}

test "normalizedToScreen: ウィンドウオフセット" {
    const bounds = c.CGRect{
        .origin = .{ .x = 0.0, .y = 0.0 },
        .size = .{ .width = 1.0, .height = 1.0 },
    };
    const result = normalizedToScreen(bounds, 800.0, 600.0, .{ .x = 200.0, .y = 100.0 });
    // center_x = 0.5 * 800 + 200 = 600
    // center_y = (1.0 - 0.5) * 600 + 100 = 400
    try std.testing.expectApproxEqAbs(600.0, result.x, 0.01);
    try std.testing.expectApproxEqAbs(400.0, result.y, 0.01);
}

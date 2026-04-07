const std = @import("std");
const c = @import("ax/bindings.zig");
const cf = @import("ax/cf.zig");

pub const CaptureResult = struct {
    image: c.CGImageRef,

    pub fn deinit(self: CaptureResult) void {
        c.CGImageRelease(self.image);
    }
};

pub const PngData = struct {
    data_ref: c.CFMutableDataRef,

    pub fn slice(self: PngData) []const u8 {
        const ptr = c.CFDataGetBytePtr(self.data_ref);
        const len: usize = @intCast(c.CFDataGetLength(self.data_ref));
        return ptr[0..len];
    }

    pub fn deinit(self: PngData) void {
        cf.release(self.data_ref);
    }
};

/// 画面収録の権限があるかチェックする (macOS 11.0+)。
pub fn hasScreenCaptureAccess() bool {
    return c.CGPreflightScreenCaptureAccess();
}

/// 画面収録の権限を要求する (macOS 11.0+)。
/// 権限ダイアログを表示し、結果を返す。
pub fn requestScreenCaptureAccess() bool {
    return c.CGRequestScreenCaptureAccess();
}

/// CGWindowListCreateImage でウィンドウをキャプチャする。
/// CGRectNull (infinity origin, zero size) でウィンドウ全体をキャプチャ。
pub fn captureWindow(window_id: c.CGWindowID) !CaptureResult {
    const cg_rect_null = c.CGRect{
        .origin = .{ .x = std.math.inf(f64), .y = std.math.inf(f64) },
        .size = .{ .width = 0, .height = 0 },
    };

    const image = c.CGWindowListCreateImage(
        cg_rect_null,
        c.kCGWindowListOptionIncludingWindow,
        window_id,
        c.kCGWindowImageBoundsIgnoreFraming | c.kCGWindowImageNominalResolution,
    ) orelse return error.CaptureFailure;

    return .{ .image = image };
}

/// PID からメインウィンドウの CGWindowID を取得する。
/// レイヤー 0 (通常ウィンドウ) の最初のウィンドウを返す。
pub fn findWindowIdByPid(pid: i32) !c.CGWindowID {
    const info_list = c.CGWindowListCopyWindowInfo(
        c.kCGWindowListOptionOnScreenOnly | c.kCGWindowListExcludeDesktopElements,
        c.kCGNullWindowID,
    ) orelse return error.CaptureFailure;
    defer cf.release(info_list);

    const count: usize = @intCast(c.CFArrayGetCount(info_list));
    for (0..count) |i| {
        const dict: c.CFDictionaryRef = @ptrCast(@alignCast(
            c.CFArrayGetValueAtIndex(info_list, @intCast(i)),
        ));

        // PID をチェック
        const pid_ref: *const c.CFNumber = @ptrCast(@alignCast(
            c.CFDictionaryGetValue(dict, @ptrCast(c.kCGWindowOwnerPID)) orelse continue,
        ));
        var owner_pid: i32 = 0;
        if (!c.CFNumberGetValue(pid_ref, c.kCFNumberSInt32Type, @ptrCast(&owner_pid))) continue;
        if (owner_pid != pid) continue;

        // レイヤー 0 (通常ウィンドウ) のみ
        const layer_ref: *const c.CFNumber = @ptrCast(@alignCast(
            c.CFDictionaryGetValue(dict, @ptrCast(c.kCGWindowLayer)) orelse continue,
        ));
        var layer: i32 = 0;
        if (!c.CFNumberGetValue(layer_ref, c.kCFNumberSInt32Type, @ptrCast(&layer))) continue;
        if (layer != 0) continue;

        // ウィンドウ番号を取得
        const wid_ref: *const c.CFNumber = @ptrCast(@alignCast(
            c.CFDictionaryGetValue(dict, @ptrCast(c.kCGWindowNumber)) orelse continue,
        ));
        var wid: i32 = 0;
        if (!c.CFNumberGetValue(wid_ref, c.kCFNumberSInt32Type, @ptrCast(&wid))) continue;
        return @intCast(wid);
    }
    return error.CaptureFailure;
}

/// PID を指定してウィンドウをキャプチャする。
pub fn captureWindowByPid(pid: i32) !CaptureResult {
    const wid = try findWindowIdByPid(pid);
    return captureWindow(wid);
}

/// CGImage を PNG バイト列に変換する (ImageIO 使用)。
pub fn imageToPng(image: c.CGImageRef) !PngData {
    const data = c.CFDataCreateMutable(c.kCFAllocatorDefault, 0) orelse
        return error.Failure;
    errdefer cf.release(data);

    const png_type = cf.createString("public.png") orelse return error.Failure;
    defer cf.release(png_type);

    const dest = c.CGImageDestinationCreateWithData(
        data,
        png_type,
        1,
        null,
    ) orelse return error.Failure;
    defer cf.release(dest);

    c.CGImageDestinationAddImage(dest, image, null);

    if (c.CGImageDestinationFinalize(dest) == 0)
        return error.Failure;

    return .{ .data_ref = data };
}

/// PNG データを base64 エンコードして writer にストリーミング書き出しする。
pub fn writeBase64(writer: *std.Io.Writer, data: []const u8) !void {
    const encoder = std.base64.standard.Encoder;
    const chunk_size = 3072; // 3の倍数 (base64 パディングなし)

    var offset: usize = 0;
    while (offset < data.len) {
        const end = @min(offset + chunk_size, data.len);
        const chunk = data[offset..end];

        var buf: [4096]u8 = undefined; // 3072 * 4/3 = 4096
        const encoded_len = encoder.calcSize(chunk.len);
        const encoded = encoder.encode(buf[0..encoded_len], chunk);
        try writer.writeAll(encoded);

        offset = end;
    }
}

// --- テスト ---

test "writeBase64: 空データ" {
    var a: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer a.deinit();
    try writeBase64(&a.writer, "");
    try std.testing.expectEqualStrings("", a.written());
}

test "writeBase64: 短いデータ" {
    var a: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer a.deinit();
    try writeBase64(&a.writer, "Hello");
    try std.testing.expectEqualStrings("SGVsbG8=", a.written());
}

test "writeBase64: 3の倍数バイト" {
    var a: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer a.deinit();
    try writeBase64(&a.writer, "abc"); // 3バイト → パディングなし
    try std.testing.expectEqualStrings("YWJj", a.written());
}

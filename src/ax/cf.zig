const std = @import("std");
const c = @import("bindings.zig");

/// 任意の CF/AX ポインタを CFRelease する。
pub fn release(ptr: anytype) void {
    c.CFRelease(@ptrCast(ptr));
}

/// 任意の CF/AX ポインタを CFRetain する。
pub fn retain(ptr: anytype) void {
    _ = c.CFRetain(@ptrCast(ptr));
}

/// Zig 文字列リテラルから CFStringRef を作成する。
/// 呼び出し側で release する必要がある。
pub fn createString(str: [*:0]const u8) ?c.CFStringRef {
    return c.CFStringCreateWithCString(
        c.kCFAllocatorDefault,
        str,
        c.kCFStringEncodingUTF8,
    );
}

/// CFStringRef を Zig の []const u8 (allocator 管理) に変換する。
/// 返された slice は allocator.free で解放する必要がある。
pub fn cfStringToSlice(allocator: std.mem.Allocator, cf_str: c.CFStringRef) ![]const u8 {
    const length = c.CFStringGetLength(cf_str);
    const max_size: usize = @intCast(
        c.CFStringGetMaximumSizeForEncoding(length, c.kCFStringEncodingUTF8) + 1,
    );

    var buffer = try allocator.alloc(u8, max_size);
    defer allocator.free(buffer);

    if (c.CFStringGetCString(cf_str, buffer.ptr, @intCast(max_size), c.kCFStringEncodingUTF8) == 0) {
        return error.ConversionFailed;
    }

    const actual_len = std.mem.indexOfScalar(u8, buffer, 0) orelse max_size;
    return try allocator.dupe(u8, buffer[0..actual_len]);
}

// --- テスト ---

test "createString: ASCII 文字列" {
    const cf_str = createString("hello") orelse return error.TestUnexpectedResult;
    defer release(cf_str);
    const length = c.CFStringGetLength(cf_str);
    try std.testing.expectEqual(@as(c.CFIndex, 5), length);
}

test "cfStringToSlice: ラウンドトリップ" {
    const cf_str = createString("hello") orelse return error.TestUnexpectedResult;
    defer release(cf_str);

    const slice = try cfStringToSlice(std.testing.allocator, cf_str);
    defer std.testing.allocator.free(slice);

    try std.testing.expectEqualStrings("hello", slice);
}

test "cfStringToSlice: 日本語文字列" {
    const cf_str = createString("こんにちは") orelse return error.TestUnexpectedResult;
    defer release(cf_str);

    const slice = try cfStringToSlice(std.testing.allocator, cf_str);
    defer std.testing.allocator.free(slice);

    try std.testing.expectEqualStrings("こんにちは", slice);
}

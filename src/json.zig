const std = @import("std");
const c = @import("ax/bindings.zig");
const Element = @import("ax/element.zig").Element;

/// JSON 文字列をエスケープして writer に書き込む。
/// `"`, `\`, 制御文字をエスケープし、`<` は `\u003c` にして
/// `</script>` の誤認識を防止する。
pub fn writeJsonString(writer: *std.Io.Writer, str: []const u8) !void {
    try writer.writeAll("\"");
    for (str) |ch| {
        switch (ch) {
            '"' => try writer.writeAll("\\\""),
            '\\' => try writer.writeAll("\\\\"),
            '\n' => try writer.writeAll("\\n"),
            '\r' => try writer.writeAll("\\r"),
            '\t' => try writer.writeAll("\\t"),
            '<' => try writer.writeAll("\\u003c"),
            else => {
                if (ch < 0x20) {
                    try writer.print("\\u{x:0>4}", .{ch});
                } else {
                    try writer.writeByte(ch);
                }
            },
        }
    }
    try writer.writeAll("\"");
}

/// Element ツリーを再帰的に JSON として writer に出力する。
/// 中間データ構造を作らず、ストリーミング方式で直接書き込む。
/// 出力形式: {"role":"...","title":"...","value":"...","children":[...]}
pub fn writeElementTree(
    allocator: std.mem.Allocator,
    writer: *std.Io.Writer,
    element: Element,
) !void {
    try writer.writeAll("{");

    // role
    try writer.writeAll("\"role\":");
    if (element.getRole(allocator)) |role| {
        defer allocator.free(role);
        try writeJsonString(writer, role);
    } else |_| {
        try writer.writeAll("\"(unknown)\"");
    }

    // title
    try writer.writeAll(",\"title\":");
    if (element.getTitle(allocator)) |title| {
        defer allocator.free(title);
        try writeJsonString(writer, title);
    } else |_| {
        try writer.writeAll("null");
    }

    // value
    try writer.writeAll(",\"value\":");
    if (element.getValue(allocator)) |value| {
        defer allocator.free(value);
        try writeJsonString(writer, value);
    } else |_| {
        try writer.writeAll("null");
    }

    // position (x, y)
    if (element.getPosition()) |pos| {
        try writer.print(",\"x\":{d},\"y\":{d}", .{ pos.x, pos.y });
    } else |_| {
        try writer.writeAll(",\"x\":null,\"y\":null");
    }

    // size (w, h)
    if (element.getSize()) |size| {
        try writer.print(",\"w\":{d},\"h\":{d}", .{ size.width, size.height });
    } else |_| {
        try writer.writeAll(",\"w\":null,\"h\":null");
    }

    // children
    try writer.writeAll(",\"children\":[");
    const children = element.getChildren(allocator) catch &.{};
    defer {
        for (children) |child| {
            child.deinit();
        }
        if (children.len > 0) allocator.free(children);
    }

    for (children, 0..) |child, i| {
        if (i > 0) try writer.writeAll(",");
        try writeElementTree(allocator, writer, child);
    }

    try writer.writeAll("]}");
}

// --- テスト ---

test "writeJsonString: 通常文字列" {
    var a: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer a.deinit();
    try writeJsonString(&a.writer, "hello");
    try std.testing.expectEqualStrings("\"hello\"", a.written());
}

test "writeJsonString: ダブルクォートのエスケープ" {
    var a: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer a.deinit();
    try writeJsonString(&a.writer, "say \"hi\"");
    try std.testing.expectEqualStrings("\"say \\\"hi\\\"\"", a.written());
}

test "writeJsonString: バックスラッシュのエスケープ" {
    var a: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer a.deinit();
    try writeJsonString(&a.writer, "a\\b");
    try std.testing.expectEqualStrings("\"a\\\\b\"", a.written());
}

test "writeJsonString: 制御文字のエスケープ" {
    var a: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer a.deinit();
    try writeJsonString(&a.writer, "a\nb\rc\td");
    try std.testing.expectEqualStrings("\"a\\nb\\rc\\td\"", a.written());
}

test "writeJsonString: < のエスケープ" {
    var a: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer a.deinit();
    try writeJsonString(&a.writer, "<script>");
    try std.testing.expectEqualStrings("\"\\u003cscript>\"", a.written());
}

test "writeJsonString: 制御コード 0x01" {
    var a: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer a.deinit();
    try writeJsonString(&a.writer, &[_]u8{0x01});
    try std.testing.expectEqualStrings("\"\\u0001\"", a.written());
}

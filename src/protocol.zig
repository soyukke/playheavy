// playheavy Inspector Protocol — JSON-RPC 2.0 over TCP
//
// 改行区切り JSON-RPC 2.0 over TCP。テスト対象アプリに Inspector SDK を組み込み、
// playheavy テストランナーから TCP 経由で UI 要素の検索・操作を行う。
//
// サポートメソッド:
//   ping         — 死活確認
//   list         — 全登録要素を取得
//   find         — 条件に一致する最初の要素を検索
//   find_all     — 条件に一致する全要素を検索
//   click        — 要素をクリック (座標返却)
//   get_text     — 要素のテキスト取得
//   fill         — 要素にテキスト設定
//   type_text    — テキスト入力 (eid 指定可、省略時は最初の text_field)
//   screenshot   — スクリーンショット (Base64 PNG)
//   health       — ヘルスチェック (ready 状態 + 要素数 + PID)
//   subscribe    — イベント購読 (element_added, element_removed, text_changed, bounds_changed, property_changed)
//   unsubscribe  — イベント購読解除
//   [カスタム]   — Inspector.registerMethod() で登録したアプリ固有メソッド
//
// イベント通知は JSON-RPC 2.0 Notification として送信:
//   {"jsonrpc":"2.0","method":"event.<kind>","params":{...}}

const std = @import("std");

pub const DEFAULT_PORT: u16 = 9274;

/// JSON-RPC 2.0 エラーコード。
pub const ErrorCode = struct {
    // JSON-RPC 2.0 標準エラー
    pub const PARSE_ERROR: i32 = -32700;
    pub const METHOD_NOT_FOUND: i32 = -32601;
    pub const INVALID_PARAMS: i32 = -32602;
    pub const INTERNAL_ERROR: i32 = -32603;

    // アプリケーション固有エラー
    pub const NOT_FOUND: i32 = 1;
    pub const INVALID_EID: i32 = 2;
    pub const NO_TEXT_FIELD: i32 = 3;
    pub const UNKNOWN_EVENT: i32 = 4;
    pub const SCREENSHOT_FAILED: i32 = 5;
    pub const SCREENSHOT_READ_FAILED: i32 = 6;
    pub const SCREENSHOT_TOO_LARGE: i32 = 7;
};

/// UI 要素の矩形領域 (スクリーン座標)。
pub const Bounds = struct {
    x: f64 = 0,
    y: f64 = 0,
    width: f64 = 0,
    height: f64 = 0,

    pub fn centerX(self: Bounds) f64 {
        return self.x + self.width / 2.0;
    }

    pub fn centerY(self: Bounds) f64 {
        return self.y + self.height / 2.0;
    }
};

/// UI 要素のロール。
pub const Role = enum {
    button,
    text,
    text_field,
    image,
    group,
    window,
    custom,

    pub fn toString(self: Role) []const u8 {
        return @tagName(self);
    }

    pub fn fromString(s: []const u8) ?Role {
        inline for (std.meta.fields(Role)) |f| {
            if (std.mem.eql(u8, s, f.name)) return @enumFromInt(f.value);
        }
        return null;
    }
};

/// 要素情報 (検索結果)。
pub const ElementInfo = struct {
    eid: usize,
    role: Role,
    name: []const u8,
    bounds: Bounds,
    text: []const u8,
};

// ================================================================
// TCP ストリーム I/O — 改行区切りメッセージ
// ================================================================

/// ストリームから1行読み取る。
pub fn readLine(handle: std.posix.socket_t, buf: []u8) ![]const u8 {
    var i: usize = 0;
    while (i < buf.len) {
        var byte_buf: [1]u8 = undefined;
        const n = std.posix.read(handle, &byte_buf) catch return error.ReadError;
        if (n == 0) return error.EndOfStream;
        if (byte_buf[0] == '\n') return buf[0..i];
        buf[i] = byte_buf[0];
        i += 1;
    }
    return error.MessageTooLong;
}

/// ストリームに1行書き込む (改行付き)。
pub fn writeLine(handle: std.posix.socket_t, data: []const u8) !void {
    var total: usize = 0;
    while (total < data.len) {
        total += std.posix.write(handle, data[total..]) catch return error.WriteError;
    }
    _ = std.posix.write(handle, "\n") catch return error.WriteError;
}

// ================================================================
// JSON パースヘルパー — std.json.Value からフィールドを安全に抽出
// ================================================================

/// JSON-RPC 2.0 リクエストのパース結果。
pub const ParsedRequest = struct {
    id: i64,
    method: []const u8,
    params: ?std.json.ObjectMap,
};

/// JSON 文字列から JSON-RPC 2.0 リクエストをパースする。
/// 返り値の文字列は arena が保持するため、arena の lifetime 内で使用すること。
pub fn parseRequest(arena: std.mem.Allocator, line: []const u8) !ParsedRequest {
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, arena, line, .{}) catch
        return error.ParseError;

    if (parsed != .object) return error.ParseError;
    const obj = parsed.object;

    const method = if (obj.get("method")) |v| switch (v) {
        .string => |s| s,
        else => return error.InvalidMessage,
    } else return error.InvalidMessage;

    const id: i64 = if (obj.get("id")) |v| switch (v) {
        .integer => |i| i,
        else => 0,
    } else 0;

    const params: ?std.json.ObjectMap = if (obj.get("params")) |v| switch (v) {
        .object => |o| o,
        else => null,
    } else null;

    return .{ .id = id, .method = method, .params = params };
}

/// JSON-RPC 2.0 レスポンスのパース結果。
pub const ParsedResponse = struct {
    id: i64,
    result: ?std.json.ObjectMap,
    err_code: ?i32,
    err_message: ?[]const u8,

    pub fn isError(self: ParsedResponse) bool {
        return self.err_code != null;
    }
};

/// JSON 文字列から JSON-RPC 2.0 レスポンスをパースする。
pub fn parseResponse(arena: std.mem.Allocator, line: []const u8) !ParsedResponse {
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, arena, line, .{}) catch
        return error.ParseError;

    if (parsed != .object) return error.ParseError;
    const obj = parsed.object;

    const id: i64 = if (obj.get("id")) |v| switch (v) {
        .integer => |i| i,
        else => 0,
    } else 0;

    // エラーレスポンスかチェック
    if (obj.get("error")) |err_val| {
        if (err_val == .object) {
            const err_obj = err_val.object;
            const code: ?i32 = if (err_obj.get("code")) |v| switch (v) {
                .integer => |i| @intCast(i),
                else => null,
            } else null;
            const message: ?[]const u8 = if (err_obj.get("message")) |v| switch (v) {
                .string => |s| s,
                else => null,
            } else null;
            return .{ .id = id, .result = null, .err_code = code, .err_message = message };
        }
    }

    // 成功レスポンス
    const result: ?std.json.ObjectMap = if (obj.get("result")) |v| switch (v) {
        .object => |o| o,
        else => null,
    } else null;

    return .{ .id = id, .result = result, .err_code = null, .err_message = null };
}

/// ObjectMap (nullable) から文字列値を取得する。
pub fn getStr(obj: ?std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const o = obj orelse return null;
    const val = o.get(key) orelse return null;
    return switch (val) {
        .string => |s| s,
        else => null,
    };
}

/// ObjectMap (nullable) から整数値を取得する。
pub fn getInt(obj: ?std.json.ObjectMap, key: []const u8) ?i64 {
    const o = obj orelse return null;
    const val = o.get(key) orelse return null;
    return switch (val) {
        .integer => |i| i,
        else => null,
    };
}

/// ObjectMap (nullable) から浮動小数点値を取得する (整数も受け付ける)。
pub fn getFloat(obj: ?std.json.ObjectMap, key: []const u8) ?f64 {
    const o = obj orelse return null;
    const val = o.get(key) orelse return null;
    return switch (val) {
        .float => |f| f,
        .integer => |i| @floatFromInt(i),
        else => null,
    };
}

/// ObjectMap (nullable) から真偽値を取得する。
pub fn getBool(obj: ?std.json.ObjectMap, key: []const u8) ?bool {
    const o = obj orelse return null;
    const val = o.get(key) orelse return null;
    return switch (val) {
        .bool => |b| b,
        else => null,
    };
}

/// ObjectMap (nullable) にキーが存在するか。
pub fn hasKey(obj: ?std.json.ObjectMap, key: []const u8) bool {
    const o = obj orelse return false;
    return o.get(key) != null;
}

// ================================================================
// JSON-RPC 2.0 レスポンス生成ヘルパー
// ================================================================

/// 成功レスポンス (result にカスタム JSON を埋め込む)。
pub fn fmtResult(buf: []u8, id: i64, result_body: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf,
        \\{{"jsonrpc":"2.0","result":{s},"id":{d}}}
    , .{ result_body, id });
}

/// 成功レスポンス (result が空オブジェクト)。
pub fn fmtEmptyResult(buf: []u8, id: i64) ![]const u8 {
    return std.fmt.bufPrint(buf,
        \\{{"jsonrpc":"2.0","result":{{}},"id":{d}}}
    , .{id});
}

/// エラーレスポンス。
pub fn fmtError(buf: []u8, id: i64, code: i32, msg: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf,
        \\{{"jsonrpc":"2.0","error":{{"code":{d},"message":"{s}"}},"id":{d}}}
    , .{ code, msg, id });
}

// ================================================================
// テスト
// ================================================================

test "fmtResult: カスタム result body" {
    var buf: [256]u8 = undefined;
    const result = try fmtResult(&buf, 1,
        \\{"ok":true}
    );
    try std.testing.expectEqualStrings(
        \\{"jsonrpc":"2.0","result":{"ok":true},"id":1}
    , result);
}

test "fmtResult: ネストされた result" {
    var buf: [512]u8 = undefined;
    const result = try fmtResult(&buf, 42,
        \\{"ready":true,"element_count":5,"pid":12345}
    );
    try std.testing.expectEqualStrings(
        \\{"jsonrpc":"2.0","result":{"ready":true,"element_count":5,"pid":12345},"id":42}
    , result);
}

test "fmtEmptyResult: 空オブジェクト result" {
    var buf: [256]u8 = undefined;
    const result = try fmtEmptyResult(&buf, 7);
    try std.testing.expectEqualStrings(
        \\{"jsonrpc":"2.0","result":{},"id":7}
    , result);
}

test "fmtError: アプリケーション固有エラー" {
    var buf: [256]u8 = undefined;
    const result = try fmtError(&buf, 3, ErrorCode.NOT_FOUND, "not found");
    try std.testing.expectEqualStrings(
        \\{"jsonrpc":"2.0","error":{"code":1,"message":"not found"},"id":3}
    , result);
}

test "fmtError: JSON-RPC 標準エラー" {
    var buf: [256]u8 = undefined;
    const result = try fmtError(&buf, 5, ErrorCode.METHOD_NOT_FOUND, "unknown method");
    try std.testing.expectEqualStrings(
        \\{"jsonrpc":"2.0","error":{"code":-32601,"message":"unknown method"},"id":5}
    , result);
}

test "fmtError: INVALID_PARAMS" {
    var buf: [256]u8 = undefined;
    const result = try fmtError(&buf, 2, ErrorCode.INVALID_PARAMS, "missing value");
    try std.testing.expectEqualStrings(
        \\{"jsonrpc":"2.0","error":{"code":-32602,"message":"missing value"},"id":2}
    , result);
}

test "Role: 文字列変換のラウンドトリップ" {
    try std.testing.expectEqualStrings("button", Role.button.toString());
    try std.testing.expectEqualStrings("text_field", Role.text_field.toString());
    try std.testing.expectEqual(Role.button, Role.fromString("button").?);
    try std.testing.expectEqual(Role.custom, Role.fromString("custom").?);
    try std.testing.expect(Role.fromString("invalid") == null);
}

test "Bounds: 中心座標の計算" {
    const b = Bounds{ .x = 100, .y = 200, .width = 80, .height = 30 };
    try std.testing.expectEqual(@as(f64, 140.0), b.centerX());
    try std.testing.expectEqual(@as(f64, 215.0), b.centerY());
}

test "Bounds: デフォルト値" {
    const b = Bounds{};
    try std.testing.expectEqual(@as(f64, 0.0), b.centerX());
    try std.testing.expectEqual(@as(f64, 0.0), b.centerY());
}

test "parseRequest: 基本リクエスト" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const req = try parseRequest(arena.allocator(),
        \\{"jsonrpc":"2.0","method":"find","params":{"role":"button","name":"OK"},"id":3}
    );
    try std.testing.expectEqual(@as(i64, 3), req.id);
    try std.testing.expectEqualStrings("find", req.method);
    try std.testing.expectEqualStrings("button", getStr(req.params, "role").?);
    try std.testing.expectEqualStrings("OK", getStr(req.params, "name").?);
}

test "parseRequest: params 省略" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const req = try parseRequest(arena.allocator(),
        \\{"jsonrpc":"2.0","method":"ping","id":1}
    );
    try std.testing.expectEqualStrings("ping", req.method);
    try std.testing.expect(getStr(req.params, "role") == null);
}

test "parseRequest: 不正な JSON" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(error.ParseError, parseRequest(arena.allocator(), "not json"));
}

test "parseResponse: 成功レスポンス" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const resp = try parseResponse(arena.allocator(),
        \\{"jsonrpc":"2.0","result":{"eid":5,"role":"button"},"id":2}
    );
    try std.testing.expectEqual(@as(i64, 2), resp.id);
    try std.testing.expect(!resp.isError());
    try std.testing.expectEqual(@as(i64, 5), getInt(resp.result.?, "eid").?);
    try std.testing.expectEqualStrings("button", getStr(resp.result.?, "role").?);
}

test "parseResponse: エラーレスポンス" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const resp = try parseResponse(arena.allocator(),
        \\{"jsonrpc":"2.0","error":{"code":1,"message":"not found"},"id":4}
    );
    try std.testing.expectEqual(@as(i64, 4), resp.id);
    try std.testing.expect(resp.isError());
    try std.testing.expectEqual(@as(i32, 1), resp.err_code.?);
    try std.testing.expectEqualStrings("not found", resp.err_message.?);
}

test "parseResponse: 空 result" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const resp = try parseResponse(arena.allocator(),
        \\{"jsonrpc":"2.0","result":{},"id":7}
    );
    try std.testing.expect(!resp.isError());
    try std.testing.expect(resp.result != null);
}

test "getStr / getInt / getFloat / getBool: 型安全な抽出" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(),
        \\{"name":"test","count":42,"score":3.14,"flag":true}
    , .{});
    const obj = parsed.object;
    try std.testing.expectEqualStrings("test", getStr(obj, "name").?);
    try std.testing.expectEqual(@as(i64, 42), getInt(obj, "count").?);
    try std.testing.expect(getFloat(obj, "score").? > 3.13);
    try std.testing.expectEqual(true, getBool(obj, "flag").?);
    // 型が違うとnull
    try std.testing.expect(getStr(obj, "count") == null);
    try std.testing.expect(getInt(obj, "name") == null);
    // 存在しないキー
    try std.testing.expect(getStr(obj, "missing") == null);
}

test "getFloat: 整数値も浮動小数点として取得できる" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(),
        \\{"x":140}
    , .{});
    const obj = parsed.object;
    try std.testing.expectEqual(@as(f64, 140.0), getFloat(obj, "x").?);
}

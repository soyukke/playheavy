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
    pub const INVALID_REQUEST: i32 = -32600;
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

/// バッファ付きライン読み取り。複数バイトを一度に read して改行を探索する。
pub const LineReader = struct {
    handle: std.posix.socket_t,
    internal_buf: [4096]u8 = undefined,
    start: usize = 0,
    end: usize = 0,

    pub fn init(handle: std.posix.socket_t) LineReader {
        return .{ .handle = handle };
    }

    /// 1行読み取ってユーザーバッファにコピーする。
    pub fn readLine(self: *LineReader, buf: []u8) ![]const u8 {
        var out_pos: usize = 0;
        while (true) {
            // 内部バッファにデータがあれば改行を探す
            while (self.start < self.end) {
                const ch = self.internal_buf[self.start];
                self.start += 1;
                if (ch == '\n') return buf[0..out_pos];
                if (out_pos >= buf.len) return error.MessageTooLong;
                buf[out_pos] = ch;
                out_pos += 1;
            }
            // 内部バッファが空 → ソケットから読み込み
            self.start = 0;
            self.end = std.posix.read(self.handle, &self.internal_buf) catch return error.ReadError;
            if (self.end == 0) {
                if (out_pos > 0) return error.EndOfStream; // 不完全な行
                return error.EndOfStream;
            }
        }
    }
};

/// ストリームに1行書き込む (改行付き)。
/// data + "\n" を連結バッファ経由で送信し、分離 write による混線を防止する。
pub fn writeLine(handle: std.posix.socket_t, data: []const u8) !void {
    // iovec で data + "\n" を writev する。
    // 単一 syscall で改行込みの送信を試みるため、大半のケースで分離 write を回避できる。
    // 完全な排他保証が必要な場合は呼び出し側で mutex 等を使うこと。
    var vecs = [_]std.posix.iovec_const{
        .{ .base = data.ptr, .len = data.len },
        .{ .base = "\n", .len = 1 },
    };
    var total: usize = 0;
    const total_len = data.len + 1;
    while (total < total_len) {
        const written = std.posix.writev(handle, &vecs) catch return error.WriteError;
        if (written == 0) return error.WriteError;
        total += written;
        // writev が部分書き込みした場合、iovec を進める
        var remaining = written;
        for (&vecs) |*v| {
            if (remaining >= v.len) {
                remaining -= v.len;
                v.base += v.len;
                v.len = 0;
            } else {
                v.base += remaining;
                v.len -= remaining;
                break;
            }
        }
    }
}

// ================================================================
// JSON パースヘルパー — std.json.Value からフィールドを安全に抽出
// ================================================================

/// JSON-RPC 2.0 リクエストのパース結果。
/// id が null の場合は Notification (応答不要)。
pub const ParsedRequest = struct {
    id: ?i64,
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

    // JSON-RPC 2.0 仕様: "jsonrpc" フィールドは "2.0" でなければならない
    const jsonrpc = if (obj.get("jsonrpc")) |v| switch (v) {
        .string => |s| s,
        else => return error.InvalidMessage,
    } else return error.InvalidMessage;
    if (!std.mem.eql(u8, jsonrpc, "2.0")) return error.InvalidMessage;

    const method = if (obj.get("method")) |v| switch (v) {
        .string => |s| s,
        else => return error.InvalidMessage,
    } else return error.InvalidMessage;

    const id: ?i64 = if (obj.get("id")) |v| switch (v) {
        .integer => |i| i,
        .null => null, // JSON null の id は仕様上有効 (パースエラー応答用)
        else => return error.InvalidMessage, // 型不正は拒否
    } else null; // id フィールドなし = notification

    const params: ?std.json.ObjectMap = if (obj.get("params")) |v| switch (v) {
        .object => |o| o,
        else => null,
    } else null;

    return .{ .id = id, .method = method, .params = params };
}

/// JSON-RPC 2.0 レスポンスのパース結果。
/// id が null の場合はパースエラー応答 (JSON-RPC 2.0 §5.1: id が特定できない場合 null)。
pub const ParsedResponse = struct {
    id: ?i64,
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

    const id: ?i64 = if (obj.get("id")) |v| switch (v) {
        .integer => |i| i,
        .null => null,
        else => return error.ParseError, // id の型が不正
    } else null;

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
// JSON 文字列エスケープ
// ================================================================

/// JSON 文字列をエスケープして dest バッファに書き込む (引用符なし)。
/// `"`, `\`, 制御文字をエスケープし、`<` は `\u003c` にする。
/// src/json.zig の writeJsonString と同じエスケープルール。
pub fn jsonEscapeString(dest: []u8, src: []const u8) ![]const u8 {
    var i: usize = 0;
    for (src) |ch| {
        switch (ch) {
            '"' => {
                if (i + 2 > dest.len) return error.NoSpaceLeft;
                dest[i] = '\\';
                dest[i + 1] = '"';
                i += 2;
            },
            '\\' => {
                if (i + 2 > dest.len) return error.NoSpaceLeft;
                dest[i] = '\\';
                dest[i + 1] = '\\';
                i += 2;
            },
            '\n' => {
                if (i + 2 > dest.len) return error.NoSpaceLeft;
                dest[i] = '\\';
                dest[i + 1] = 'n';
                i += 2;
            },
            '\r' => {
                if (i + 2 > dest.len) return error.NoSpaceLeft;
                dest[i] = '\\';
                dest[i + 1] = 'r';
                i += 2;
            },
            '\t' => {
                if (i + 2 > dest.len) return error.NoSpaceLeft;
                dest[i] = '\\';
                dest[i + 1] = 't';
                i += 2;
            },
            '<' => {
                if (i + 6 > dest.len) return error.NoSpaceLeft;
                @memcpy(dest[i..][0..6], "\\u003c");
                i += 6;
            },
            else => {
                if (ch < 0x20) {
                    if (i + 6 > dest.len) return error.NoSpaceLeft;
                    const hex_result = std.fmt.bufPrint(dest[i..][0..6], "\\u{x:0>4}", .{ch}) catch return error.NoSpaceLeft;
                    i += hex_result.len;
                } else {
                    if (i >= dest.len) return error.NoSpaceLeft;
                    dest[i] = ch;
                    i += 1;
                }
            },
        }
    }
    return dest[0..i];
}

// ================================================================
// JSON-RPC 2.0 レスポンス生成ヘルパー
// ================================================================

/// id を JSON 形式でバッファに書き込む (数値 or null)。
pub fn fmtId(id_buf: []u8, id: ?i64) ![]const u8 {
    if (id) |i| {
        return std.fmt.bufPrint(id_buf, "{d}", .{i});
    } else {
        return "null";
    }
}

/// 成功レスポンス (result にカスタム JSON を埋め込む)。
pub fn fmtResult(buf: []u8, id: ?i64, result_body: []const u8) ![]const u8 {
    var id_buf: [24]u8 = undefined;
    const id_str = try fmtId(&id_buf, id);
    return std.fmt.bufPrint(buf,
        \\{{"jsonrpc":"2.0","result":{s},"id":{s}}}
    , .{ result_body, id_str });
}

/// 成功レスポンス (result が空オブジェクト)。
pub fn fmtEmptyResult(buf: []u8, id: ?i64) ![]const u8 {
    var id_buf: [24]u8 = undefined;
    const id_str = try fmtId(&id_buf, id);
    return std.fmt.bufPrint(buf,
        \\{{"jsonrpc":"2.0","result":{{}},"id":{s}}}
    , .{id_str});
}

/// エラーレスポンス。msg は JSON エスケープされる。
pub fn fmtError(buf: []u8, id: ?i64, code: i32, msg: []const u8) ![]const u8 {
    var esc_buf: [512]u8 = undefined;
    const escaped_msg = try jsonEscapeString(&esc_buf, msg);
    var id_buf: [24]u8 = undefined;
    const id_str = try fmtId(&id_buf, id);
    return std.fmt.bufPrint(buf,
        \\{{"jsonrpc":"2.0","error":{{"code":{d},"message":"{s}"}},"id":{s}}}
    , .{ code, escaped_msg, id_str });
}

// ================================================================
// テスト
// ================================================================

test "jsonEscapeString: 特殊文字のエスケープ" {
    var buf: [256]u8 = undefined;

    // 基本エスケープ
    const r1 = try jsonEscapeString(&buf, "hello");
    try std.testing.expectEqualStrings("hello", r1);

    // ダブルクォート
    const r2 = try jsonEscapeString(&buf, "say \"hi\"");
    try std.testing.expectEqualStrings("say \\\"hi\\\"", r2);

    // バックスラッシュ
    const r3 = try jsonEscapeString(&buf, "a\\b");
    try std.testing.expectEqualStrings("a\\\\b", r3);

    // 改行・タブ
    const r4 = try jsonEscapeString(&buf, "line1\nline2\ttab");
    try std.testing.expectEqualStrings("line1\\nline2\\ttab", r4);

    // < のエスケープ
    const r5 = try jsonEscapeString(&buf, "<script>");
    try std.testing.expectEqualStrings("\\u003cscript>", r5);

    // 制御文字
    const r6 = try jsonEscapeString(&buf, "null\x00char");
    try std.testing.expectEqualStrings("null\\u0000char", r6);
}

test "fmtError: 特殊文字を含むメッセージがエスケープされる" {
    var buf: [512]u8 = undefined;
    const result = try fmtError(&buf, 1, ErrorCode.INTERNAL_ERROR, "value has \"quotes\" and \\backslash");
    // パース可能な JSON であることを確認
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), result, .{});
    const err_obj = parsed.object.get("error").?.object;
    try std.testing.expectEqualStrings("value has \"quotes\" and \\backslash", err_obj.get("message").?.string);
}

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
    try std.testing.expectEqual(@as(?i64, 3), req.id);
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

test "parseRequest: jsonrpc フィールドが欠落している場合はエラー" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    // jsonrpc フィールドなし
    try std.testing.expectError(error.InvalidMessage, parseRequest(arena.allocator(),
        \\{"method":"ping","id":1}
    ));
}

test "parseRequest: jsonrpc が 2.0 以外の場合はエラー" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    // jsonrpc が "1.0"
    try std.testing.expectError(error.InvalidMessage, parseRequest(arena.allocator(),
        \\{"jsonrpc":"1.0","method":"ping","id":1}
    ));
}

test "parseRequest: jsonrpc が文字列以外の場合はエラー" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(error.InvalidMessage, parseRequest(arena.allocator(),
        \\{"jsonrpc":2,"method":"ping","id":1}
    ));
}

test "parseResponse: 成功レスポンス" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const resp = try parseResponse(arena.allocator(),
        \\{"jsonrpc":"2.0","result":{"eid":5,"role":"button"},"id":2}
    );
    try std.testing.expectEqual(@as(?i64, 2), resp.id);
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
    try std.testing.expectEqual(@as(?i64, 4), resp.id);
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

test "parseResponse: id=0 は有効な id として扱う" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const resp = try parseResponse(arena.allocator(),
        \\{"jsonrpc":"2.0","result":{},"id":0}
    );
    try std.testing.expectEqual(@as(?i64, 0), resp.id);
}

test "parseResponse: id フィールド欠落は null" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const resp = try parseResponse(arena.allocator(),
        \\{"jsonrpc":"2.0","result":{}}
    );
    try std.testing.expectEqual(@as(?i64, null), resp.id);
}

test "parseResponse: id が JSON null の場合は null" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const resp = try parseResponse(arena.allocator(),
        \\{"jsonrpc":"2.0","error":{"code":-32700,"message":"parse error"},"id":null}
    );
    try std.testing.expectEqual(@as(?i64, null), resp.id);
    try std.testing.expect(resp.isError());
}

test "parseResponse: id が文字列の場合はエラー" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(error.ParseError, parseResponse(arena.allocator(),
        \\{"jsonrpc":"2.0","result":{},"id":"abc"}
    ));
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

test "writeLine: データ+改行が正しく書き込まれる" {
    // socketpair で writeLine→readLine のラウンドトリップを検証
    var fds: [2]std.posix.fd_t = undefined;
    if (std.c.socketpair(std.posix.AF.UNIX, std.posix.SOCK.STREAM, 0, &fds) != 0) return;
    defer std.posix.close(fds[0]);
    defer std.posix.close(fds[1]);

    try writeLine(fds[0], "hello world");

    var reader = LineReader.init(fds[1]);
    var read_buf: [256]u8 = undefined;
    const line = try reader.readLine(&read_buf);
    try std.testing.expectEqualStrings("hello world", line);
}

test "writeLine: 空データでも改行が送信される" {
    var fds: [2]std.posix.fd_t = undefined;
    if (std.c.socketpair(std.posix.AF.UNIX, std.posix.SOCK.STREAM, 0, &fds) != 0) return;
    defer std.posix.close(fds[0]);
    defer std.posix.close(fds[1]);

    try writeLine(fds[0], "");

    var reader = LineReader.init(fds[1]);
    var read_buf: [256]u8 = undefined;
    const line = try reader.readLine(&read_buf);
    try std.testing.expectEqualStrings("", line);
}

test "readLine: バッファを正確に満たすメッセージを正しく読み取る" {
    var fds: [2]std.posix.fd_t = undefined;
    if (std.c.socketpair(std.posix.AF.UNIX, std.posix.SOCK.STREAM, 0, &fds) != 0) return;
    defer std.posix.close(fds[0]);
    defer std.posix.close(fds[1]);

    // 5バイトのバッファに "hello\n" を送信 → ちょうど収まる
    try writeLine(fds[0], "hello");
    var reader = LineReader.init(fds[1]);
    var buf: [5]u8 = undefined;
    const line = try reader.readLine(&buf);
    try std.testing.expectEqualStrings("hello", line);
}

test "readLine: バッファを超えるメッセージで MessageTooLong" {
    var fds: [2]std.posix.fd_t = undefined;
    if (std.c.socketpair(std.posix.AF.UNIX, std.posix.SOCK.STREAM, 0, &fds) != 0) return;
    defer std.posix.close(fds[0]);
    defer std.posix.close(fds[1]);

    // 3バイトのバッファに "hello\n" → 超過
    try writeLine(fds[0], "hello");
    var reader = LineReader.init(fds[1]);
    var buf: [3]u8 = undefined;
    try std.testing.expectError(error.MessageTooLong, reader.readLine(&buf));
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

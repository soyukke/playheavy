// playheavy 独自プロトコル — Inspector SDK とテスト側の通信定義
//
// 改行区切り JSON over TCP。テスト対象アプリに Inspector SDK を組み込み、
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
//   health       — ヘルスチェック (ready 状態 + 要素数)
//   subscribe    — イベント購読 (element_added, element_removed, text_changed, bounds_changed, property_changed)
//   unsubscribe  — イベント購読解除
//   [カスタム]   — Inspector.registerMethod() で登録したアプリ固有メソッド
//
// 要素情報にはカスタムプロパティ (key-value) を任意に追加可能。

const std = @import("std");

pub const DEFAULT_PORT: u16 = 9274;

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
// JSON レスポンス生成ヘルパー
// ================================================================

pub fn fmtOk(buf: []u8, id: i64) ![]const u8 {
    return std.fmt.bufPrint(buf, "{{\"id\":{d},\"ok\":true}}", .{id});
}

pub fn fmtError(buf: []u8, id: i64, msg: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "{{\"id\":{d},\"error\":\"{s}\"}}", .{ id, msg });
}

pub fn fmtText(buf: []u8, id: i64, text: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "{{\"id\":{d},\"text\":\"{s}\"}}", .{ id, text });
}

pub fn fmtElement(buf: []u8, id: i64, eid: usize, role: Role, name: []const u8, b: Bounds, text: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf,
        \\{{"id":{d},"eid":{d},"role":"{s}","name":"{s}","x":{d:.1},"y":{d:.1},"w":{d:.1},"h":{d:.1},"text":"{s}"}}
    , .{ id, eid, role.toString(), name, b.x, b.y, b.width, b.height, text });
}

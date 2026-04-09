// Inspector クライアント — playheavy テスト側から Inspector SDK に接続
//
// JSON-RPC 2.0 over TCP で Inspector に接続し、UI 要素の検索・操作を行う。
// メソッド: ping, health, waitUntilReady, list, find, findAll, click, getText,
//          fill, typeText (eid 対応), subscribe, unsubscribe (イベント購読),
//          sendCustom (カスタムメソッド呼び出し)

const std = @import("std");
const protocol = @import("protocol.zig");
const mouse = @import("mouse.zig");

pub const InspectorClient = struct {
    allocator: std.mem.Allocator,
    fd: std.posix.socket_t,
    next_id: i64,
    reader: protocol.LineReader,

    /// Inspector に接続する。
    pub fn connect(allocator: std.mem.Allocator, port: u16) !InspectorClient {
        const addr = std.net.Address.initIp4(.{ 127, 0, 0, 1 }, port);
        const fd = try std.posix.socket(std.posix.AF.INET, std.posix.SOCK.STREAM, 0);
        errdefer std.posix.close(fd);
        try std.posix.connect(fd, &addr.any, @intCast(@as(usize, @sizeOf(std.posix.sockaddr.in))));
        return .{
            .allocator = allocator,
            .fd = fd,
            .next_id = 1,
            .reader = protocol.LineReader.init(fd),
        };
    }

    pub fn close(self: *InspectorClient) void {
        std.posix.close(self.fd);
    }

    fn readResponseLine(self: *InspectorClient, buf: []u8, expected_id: i64) ![]const u8 {
        while (true) {
            const line = try self.reader.readLine(buf);

            var arena = std.heap.ArenaAllocator.init(self.allocator);
            defer arena.deinit();

            const parsed = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), line, .{}) catch
                return error.InvalidResponse;
            if (parsed != .object) return error.InvalidResponse;

            const obj = parsed.object;
            if (obj.get("method")) |method_val| switch (method_val) {
                .string => |method| {
                    if (std.mem.startsWith(u8, method, "event.") and obj.get("id") == null) {
                        continue;
                    }
                },
                else => {},
            };

            const resp = try protocol.parseResponse(arena.allocator(), line);
            if (resp.id == null or resp.id.? != expected_id) return error.UnexpectedResponse;
            return line;
        }
    }

    /// 死活確認。
    pub fn ping(self: *InspectorClient) !bool {
        var buf: [256]u8 = undefined;
        const id = self.nextId();
        const req = try std.fmt.bufPrint(&buf,
            \\{{"jsonrpc":"2.0","method":"ping","id":{d}}}
        , .{id});
        try protocol.writeLine(self.fd, req);

        var resp_buf: [4096]u8 = undefined;
        const line = try self.readResponseLine(&resp_buf, id);

        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const resp = protocol.parseResponse(arena.allocator(), line) catch return false;
        return !resp.isError();
    }

    /// 全登録要素を取得 (JSON 生レスポンスを返す)。
    pub fn listRaw(self: *InspectorClient) ![]const u8 {
        var buf: [256]u8 = undefined;
        const id = self.nextId();
        const req = try std.fmt.bufPrint(&buf,
            \\{{"jsonrpc":"2.0","method":"list","id":{d}}}
        , .{id});
        try protocol.writeLine(self.fd, req);

        var resp_buf: [8192]u8 = undefined;
        const resp = try self.readResponseLine(&resp_buf, id);
        return self.allocator.dupe(u8, resp);
    }

    /// 条件に一致する要素を検索する。見つかれば要素 ID を返す。
    pub fn find(self: *InspectorClient, role: ?protocol.Role, name: ?[]const u8) !FindResult {
        var buf: [512]u8 = undefined;
        var offset: usize = 0;
        const id = self.nextId();

        offset += (try std.fmt.bufPrint(buf[offset..],
            \\{{"jsonrpc":"2.0","method":"find","params":{{
        , .{})).len;

        var first = true;
        if (role) |r| {
            offset += (try std.fmt.bufPrint(buf[offset..], "\"role\":\"{s}\"", .{r.toString()})).len;
            first = false;
        }
        if (name) |n| {
            if (!first) {
                buf[offset] = ',';
                offset += 1;
            }
            offset += try fmtEscaped(&buf, offset, "name", n);
        }
        offset += (try std.fmt.bufPrint(buf[offset..], "}},\"id\":{d}}}", .{id})).len;

        try protocol.writeLine(self.fd, buf[0..offset]);

        var resp_buf: [4096]u8 = undefined;
        const line = try self.readResponseLine(&resp_buf, id);

        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const resp = try protocol.parseResponse(arena.allocator(), line);

        if (resp.isError()) return error.NotFound;

        const eid = protocol.getInt(resp.result, "eid") orelse return error.NotFound;
        return .{ .eid = @intCast(@max(0, eid)) };
    }

    /// 要素をクリックする (Inspector から座標を取得し、CGEvent でクリック)。
    pub fn click(self: *InspectorClient, eid: usize) !void {
        var buf: [256]u8 = undefined;
        const id = self.nextId();
        const req = try std.fmt.bufPrint(&buf,
            \\{{"jsonrpc":"2.0","method":"click","params":{{"eid":{d}}},"id":{d}}}
        , .{ eid, id });
        try protocol.writeLine(self.fd, req);

        var resp_buf: [4096]u8 = undefined;
        const line = try self.readResponseLine(&resp_buf, id);

        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const resp = try protocol.parseResponse(arena.allocator(), line);

        if (resp.isError()) return error.ClickFailed;

        const x = protocol.getFloat(resp.result, "x") orelse return error.ClickFailed;
        const y = protocol.getFloat(resp.result, "y") orelse return error.ClickFailed;
        try mouse.clickAt(x, y);
    }

    /// 名前で検索してクリック (find + click の便利ラッパー)。
    pub fn clickByName(self: *InspectorClient, name: []const u8) !void {
        const result = try self.find(null, name);
        try self.click(result.eid);
    }

    /// 要素のテキストを取得する。返り値は caller が allocator.free する。
    pub fn getText(self: *InspectorClient, eid: usize) ![]const u8 {
        var buf: [256]u8 = undefined;
        const id = self.nextId();
        const req = try std.fmt.bufPrint(&buf,
            \\{{"jsonrpc":"2.0","method":"get_text","params":{{"eid":{d}}},"id":{d}}}
        , .{ eid, id });
        try protocol.writeLine(self.fd, req);

        var resp_buf: [4096]u8 = undefined;
        const line = try self.readResponseLine(&resp_buf, id);

        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const resp = try protocol.parseResponse(arena.allocator(), line);

        if (resp.isError()) return error.GetTextFailed;

        const text = protocol.getStr(resp.result, "text") orelse return error.GetTextFailed;
        return self.allocator.dupe(u8, text);
    }

    /// 名前でテキストを取得 (find + getText の便利ラッパー)。
    pub fn getTextByName(self: *InspectorClient, name: []const u8) ![]const u8 {
        const result = try self.find(null, name);
        return self.getText(result.eid);
    }

    /// 条件に一致する全要素を検索する (JSON 生レスポンスを返す)。
    pub fn findAllRaw(self: *InspectorClient, role: ?protocol.Role, name: ?[]const u8) ![]const u8 {
        var buf: [512]u8 = undefined;
        var offset: usize = 0;
        const id = self.nextId();

        offset += (try std.fmt.bufPrint(buf[offset..],
            \\{{"jsonrpc":"2.0","method":"find_all","params":{{
        , .{})).len;

        var first = true;
        if (role) |r| {
            offset += (try std.fmt.bufPrint(buf[offset..], "\"role\":\"{s}\"", .{r.toString()})).len;
            first = false;
        }
        if (name) |n| {
            if (!first) {
                buf[offset] = ',';
                offset += 1;
            }
            offset += try fmtEscaped(&buf, offset, "name", n);
        }
        offset += (try std.fmt.bufPrint(buf[offset..], "}},\"id\":{d}}}", .{id})).len;

        try protocol.writeLine(self.fd, buf[0..offset]);

        var resp_buf: [8192]u8 = undefined;
        const resp = try self.readResponseLine(&resp_buf, id);
        return self.allocator.dupe(u8, resp);
    }

    /// 要素にテキストを設定する。
    pub fn fill(self: *InspectorClient, eid: usize, value: []const u8) !void {
        var buf: [4096]u8 = undefined;
        var offset: usize = 0;
        const id = self.nextId();
        offset += (try std.fmt.bufPrint(buf[offset..],
            \\{{"jsonrpc":"2.0","method":"fill","params":{{"eid":{d},
        , .{eid})).len;
        offset += try fmtEscaped(&buf, offset, "value", value);
        offset += (try std.fmt.bufPrint(buf[offset..], "}},\"id\":{d}}}", .{id})).len;
        try protocol.writeLine(self.fd, buf[0..offset]);

        var resp_buf: [4096]u8 = undefined;
        const line = try self.readResponseLine(&resp_buf, id);

        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const resp = try protocol.parseResponse(arena.allocator(), line);
        if (resp.isError()) return error.FillFailed;
    }

    /// テキストを入力する。eid 指定時はその要素に、省略時は最初の text_field に追記。
    pub fn typeText(self: *InspectorClient, text: []const u8, eid: ?usize) !void {
        var buf: [4096]u8 = undefined;
        var offset: usize = 0;
        const id = self.nextId();
        offset += (try std.fmt.bufPrint(buf[offset..],
            \\{{"jsonrpc":"2.0","method":"type_text","params":{{
        , .{})).len;
        offset += try fmtEscaped(&buf, offset, "text", text);
        if (eid) |e| {
            offset += (try std.fmt.bufPrint(buf[offset..], ",\"eid\":{d}", .{e})).len;
        }
        offset += (try std.fmt.bufPrint(buf[offset..], "}},\"id\":{d}}}", .{id})).len;
        try protocol.writeLine(self.fd, buf[0..offset]);

        var resp_buf: [4096]u8 = undefined;
        const line = try self.readResponseLine(&resp_buf, id);

        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const resp = try protocol.parseResponse(arena.allocator(), line);
        if (resp.isError()) return error.TypeTextFailed;
    }

    /// イベントを購読する。
    pub fn subscribe(self: *InspectorClient, event: []const u8, eid: ?usize) !void {
        var buf: [512]u8 = undefined;
        var offset: usize = 0;
        const id = self.nextId();

        offset += (try std.fmt.bufPrint(buf[offset..],
            \\{{"jsonrpc":"2.0","method":"subscribe","params":{{"event":"{s}"
        , .{event})).len;
        if (eid) |e| {
            offset += (try std.fmt.bufPrint(buf[offset..], ",\"eid\":{d}", .{e})).len;
        }
        offset += (try std.fmt.bufPrint(buf[offset..], "}},\"id\":{d}}}", .{id})).len;

        try protocol.writeLine(self.fd, buf[0..offset]);

        var resp_buf: [4096]u8 = undefined;
        const line = try self.readResponseLine(&resp_buf, id);

        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const resp = try protocol.parseResponse(arena.allocator(), line);
        if (resp.isError()) return error.SubscribeFailed;
    }

    /// イベント購読を解除する。
    pub fn unsubscribe(self: *InspectorClient, event: []const u8) !void {
        var buf: [256]u8 = undefined;
        const id = self.nextId();
        const req = try std.fmt.bufPrint(&buf,
            \\{{"jsonrpc":"2.0","method":"unsubscribe","params":{{"event":"{s}"}},"id":{d}}}
        , .{ event, id });
        try protocol.writeLine(self.fd, req);

        var resp_buf: [4096]u8 = undefined;
        const line = try self.readResponseLine(&resp_buf, id);

        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const resp = try protocol.parseResponse(arena.allocator(), line);
        if (resp.isError()) return error.UnsubscribeFailed;
    }

    /// カスタムメソッドを呼び出す。レスポンスの JSON 生文字列を返す (caller が free)。
    /// params_json は JSON オブジェクトのフィールド列 (例: `"key":"value","count":3`)。
    /// 外側の `{}` は不要。空文字列ならパラメータなし。
    pub fn sendCustom(self: *InspectorClient, method: []const u8, params_json: []const u8) ![]const u8 {
        var buf: [4096]u8 = undefined;
        var offset: usize = 0;
        const id = self.nextId();
        offset += (try std.fmt.bufPrint(buf[offset..],
            \\{{"jsonrpc":"2.0","method":"{s}"
        , .{method})).len;
        if (params_json.len > 0) {
            offset += (try std.fmt.bufPrint(buf[offset..], ",\"params\":{{", .{})).len;
            @memcpy(buf[offset..][0..params_json.len], params_json);
            offset += params_json.len;
            buf[offset] = '}';
            offset += 1;
        }
        offset += (try std.fmt.bufPrint(buf[offset..], ",\"id\":{d}}}", .{id})).len;
        try protocol.writeLine(self.fd, buf[0..offset]);

        var resp_buf: [8192]u8 = undefined;
        const resp = try self.readResponseLine(&resp_buf, id);
        return self.allocator.dupe(u8, resp);
    }

    /// ヘルスチェック。アプリの初期化完了状態と要素数を返す。
    pub fn health(self: *InspectorClient) !HealthResult {
        var buf: [256]u8 = undefined;
        const id = self.nextId();
        const req = try std.fmt.bufPrint(&buf,
            \\{{"jsonrpc":"2.0","method":"health","id":{d}}}
        , .{id});
        try protocol.writeLine(self.fd, req);

        var resp_buf: [4096]u8 = undefined;
        const line = try self.readResponseLine(&resp_buf, id);

        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const resp = try protocol.parseResponse(arena.allocator(), line);

        if (resp.isError()) return error.HealthFailed;

        const result = resp.result orelse return error.HealthFailed;
        const ready = protocol.getBool(result, "ready") orelse false;
        const element_count: usize = @intCast(@max(0, protocol.getInt(result, "element_count") orelse 0));
        const pid_raw = protocol.getInt(result, "pid") orelse 0;
        const pid: ?i32 = if (pid_raw > 0) @intCast(pid_raw) else null;
        return .{ .ready = ready, .element_count = element_count, .pid = pid };
    }

    /// アプリが ready になるまでポーリング待機する。タイムアウト時はエラー。
    pub fn waitUntilReady(self: *InspectorClient, timeout_ms: u64) !void {
        const poll_interval_ns: u64 = 100 * std.time.ns_per_ms;
        const start = std.time.nanoTimestamp();
        const timeout_ns: i128 = @as(i128, timeout_ms) * std.time.ns_per_ms;
        while (std.time.nanoTimestamp() - start < timeout_ns) {
            const result = self.health() catch {
                std.time.sleep(poll_interval_ns);
                continue;
            };
            if (result.ready) return;
            std.time.sleep(poll_interval_ns);
        }
        return error.WaitUntilReadyTimeout;
    }

    fn nextId(self: *InspectorClient) i64 {
        const id = self.next_id;
        self.next_id += 1;
        return id;
    }
};

pub const FindResult = struct {
    eid: usize,
};

pub const HealthResult = struct {
    ready: bool,
    element_count: usize,
    pid: ?i32,
};

/// リクエスト JSON にユーザー文字列を安全に埋め込むヘルパー。
/// buf[offset..] に直接 `"key":"escaped_value"` を書き込む。
/// 中間バッファを使わないため、サイズ上限は呼び出し元のバッファ残量のみ。
fn fmtEscaped(buf: []u8, offset: usize, key: []const u8, value: []const u8) !usize {
    const rest = buf[offset..];
    // `"key":"` を書き込む
    const prefix_len = (try std.fmt.bufPrint(rest, "\"{s}\":\"", .{key})).len;
    // value をエスケープして直接書き込む
    const escaped = try protocol.jsonEscapeString(rest[prefix_len..], value);
    // 閉じ `"` を書き込む
    const total = prefix_len + escaped.len;
    if (total >= rest.len) return error.NoSpaceLeft;
    rest[total] = '"';
    return total + 1;
}

// ================================================================
// テスト
// ================================================================

test "fmtEscaped: 特殊文字を含む値が有効な JSON になる" {
    var buf: [512]u8 = undefined;
    // ダブルクォートとバックスラッシュを含む値
    const len = try fmtEscaped(&buf, 0, "value", "say \"hello\" \\ world\nnewline");

    // 結果を JSON オブジェクトとしてパースできることを検証
    var json_buf: [1024]u8 = undefined;
    const json = try std.fmt.bufPrint(&json_buf, "{{{s}}}", .{buf[0..len]});
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), json, .{});
    const obj = parsed.object;
    try std.testing.expectEqualStrings("say \"hello\" \\ world\nnewline", obj.get("value").?.string);
}

test "fmtEscaped: 空文字列" {
    var buf: [512]u8 = undefined;
    const len = try fmtEscaped(&buf, 0, "text", "");

    var json_buf: [1024]u8 = undefined;
    const json = try std.fmt.bufPrint(&json_buf, "{{{s}}}", .{buf[0..len]});
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), json, .{});
    try std.testing.expectEqualStrings("", parsed.object.get("text").?.string);
}

// Inspector クライアント — playheavy テスト側から Inspector SDK に接続
//
// TCP 経由で Inspector に接続し、UI 要素の検索・操作を行う。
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
        };
    }

    pub fn close(self: *InspectorClient) void {
        std.posix.close(self.fd);
    }

    /// 死活確認。
    pub fn ping(self: *InspectorClient) !bool {
        var buf: [256]u8 = undefined;
        const req = try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"method\":\"ping\"}}", .{self.nextId()});
        try protocol.writeLine(self.fd, req);

        var resp_buf: [4096]u8 = undefined;
        const resp = try protocol.readLine(self.fd, &resp_buf);
        return std.mem.indexOf(u8, resp, "\"ok\":true") != null;
    }

    /// 全登録要素を取得 (JSON 生レスポンスを返す)。
    pub fn listRaw(self: *InspectorClient) ![]const u8 {
        var buf: [256]u8 = undefined;
        const req = try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"method\":\"list\"}}", .{self.nextId()});
        try protocol.writeLine(self.fd, req);

        var resp_buf: [8192]u8 = undefined;
        const resp = try protocol.readLine(self.fd, &resp_buf);
        return self.allocator.dupe(u8, resp);
    }

    /// 条件に一致する要素を検索する。見つかれば要素 ID を返す。
    pub fn find(self: *InspectorClient, role: ?protocol.Role, name: ?[]const u8) !FindResult {
        var buf: [512]u8 = undefined;
        var offset: usize = 0;

        offset += (try std.fmt.bufPrint(buf[offset..], "{{\"id\":{d},\"method\":\"find\"", .{self.nextId()})).len;
        if (role) |r| {
            offset += (try std.fmt.bufPrint(buf[offset..], ",\"role\":\"{s}\"", .{r.toString()})).len;
        }
        if (name) |n| {
            offset += (try std.fmt.bufPrint(buf[offset..], ",\"name\":\"{s}\"", .{n})).len;
        }
        buf[offset] = '}';
        offset += 1;

        try protocol.writeLine(self.fd, buf[0..offset]);

        var resp_buf: [4096]u8 = undefined;
        const resp = try protocol.readLine(self.fd, &resp_buf);

        // エラーチェック
        if (std.mem.indexOf(u8, resp, "\"error\":") != null) {
            return error.NotFound;
        }

        // eid を抽出
        const eid = extractInt(resp, "\"eid\":");
        return .{ .eid = @intCast(@max(0, eid)) };
    }

    /// 要素をクリックする (Inspector から座標を取得し、CGEvent でクリック)。
    pub fn click(self: *InspectorClient, eid: usize) !void {
        var buf: [256]u8 = undefined;
        const req = try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"method\":\"click\",\"eid\":{d}}}", .{ self.nextId(), eid });
        try protocol.writeLine(self.fd, req);

        var resp_buf: [4096]u8 = undefined;
        const resp = try protocol.readLine(self.fd, &resp_buf);

        if (std.mem.indexOf(u8, resp, "\"error\":") != null) {
            return error.ClickFailed;
        }

        // レスポンスから座標を取得してクリック
        const x = extractFloat(resp, "\"x\":");
        const y = extractFloat(resp, "\"y\":");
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
        const req = try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"method\":\"get_text\",\"eid\":{d}}}", .{ self.nextId(), eid });
        try protocol.writeLine(self.fd, req);

        var resp_buf: [4096]u8 = undefined;
        const resp = try protocol.readLine(self.fd, &resp_buf);

        if (std.mem.indexOf(u8, resp, "\"error\":") != null) {
            return error.GetTextFailed;
        }

        const text = extractString(resp, "\"text\":\"") orelse return error.GetTextFailed;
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

        offset += (try std.fmt.bufPrint(buf[offset..], "{{\"id\":{d},\"method\":\"find_all\"", .{self.nextId()})).len;
        if (role) |r| {
            offset += (try std.fmt.bufPrint(buf[offset..], ",\"role\":\"{s}\"", .{r.toString()})).len;
        }
        if (name) |n| {
            offset += (try std.fmt.bufPrint(buf[offset..], ",\"name\":\"{s}\"", .{n})).len;
        }
        buf[offset] = '}';
        offset += 1;

        try protocol.writeLine(self.fd, buf[0..offset]);

        var resp_buf: [8192]u8 = undefined;
        const resp = try protocol.readLine(self.fd, &resp_buf);
        return self.allocator.dupe(u8, resp);
    }

    /// 要素にテキストを設定する。
    pub fn fill(self: *InspectorClient, eid: usize, value: []const u8) !void {
        var buf: [4096]u8 = undefined;
        const req = try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"method\":\"fill\",\"eid\":{d},\"value\":\"{s}\"}}", .{ self.nextId(), eid, value });
        try protocol.writeLine(self.fd, req);

        var resp_buf: [4096]u8 = undefined;
        const resp = try protocol.readLine(self.fd, &resp_buf);
        if (std.mem.indexOf(u8, resp, "\"error\":") != null) {
            return error.FillFailed;
        }
    }

    /// テキストを入力する。eid 指定時はその要素に、省略時は最初の text_field に追記。
    pub fn typeText(self: *InspectorClient, text: []const u8, eid: ?usize) !void {
        var buf: [4096]u8 = undefined;
        var offset: usize = 0;
        offset += (try std.fmt.bufPrint(buf[offset..], "{{\"id\":{d},\"method\":\"type_text\",\"text\":\"{s}\"", .{ self.nextId(), text })).len;
        if (eid) |e| {
            offset += (try std.fmt.bufPrint(buf[offset..], ",\"eid\":{d}", .{e})).len;
        }
        buf[offset] = '}';
        offset += 1;
        try protocol.writeLine(self.fd, buf[0..offset]);

        var resp_buf: [4096]u8 = undefined;
        const resp = try protocol.readLine(self.fd, &resp_buf);
        if (std.mem.indexOf(u8, resp, "\"error\":") != null) {
            return error.TypeTextFailed;
        }
    }

    /// イベントを購読する。
    pub fn subscribe(self: *InspectorClient, event: []const u8, eid: ?usize) !void {
        var buf: [512]u8 = undefined;
        var offset: usize = 0;

        offset += (try std.fmt.bufPrint(buf[offset..], "{{\"id\":{d},\"method\":\"subscribe\",\"event\":\"{s}\"", .{ self.nextId(), event })).len;
        if (eid) |e| {
            offset += (try std.fmt.bufPrint(buf[offset..], ",\"eid\":{d}", .{e})).len;
        }
        buf[offset] = '}';
        offset += 1;

        try protocol.writeLine(self.fd, buf[0..offset]);

        var resp_buf: [4096]u8 = undefined;
        _ = try protocol.readLine(self.fd, &resp_buf);
    }

    /// イベント購読を解除する。
    pub fn unsubscribe(self: *InspectorClient, event: []const u8) !void {
        var buf: [256]u8 = undefined;
        const req = try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"method\":\"unsubscribe\",\"event\":\"{s}\"}}", .{ self.nextId(), event });
        try protocol.writeLine(self.fd, req);

        var resp_buf: [4096]u8 = undefined;
        _ = try protocol.readLine(self.fd, &resp_buf);
    }

    /// カスタムメソッドを呼び出す。レスポンスの JSON 生文字列を返す (caller が free)。
    /// params_json は JSON オブジェクトのフィールド列 (例: `"key":"value","count":3`)。
    /// 外側の `{}` は不要。空文字列ならパラメータなし。
    pub fn sendCustom(self: *InspectorClient, method: []const u8, params_json: []const u8) ![]const u8 {
        var buf: [4096]u8 = undefined;
        var offset: usize = 0;
        offset += (try std.fmt.bufPrint(buf[offset..], "{{\"id\":{d},\"method\":\"{s}\"", .{ self.nextId(), method })).len;
        if (params_json.len > 0) {
            buf[offset] = ',';
            offset += 1;
            @memcpy(buf[offset..][0..params_json.len], params_json);
            offset += params_json.len;
        }
        buf[offset] = '}';
        offset += 1;
        try protocol.writeLine(self.fd, buf[0..offset]);

        var resp_buf: [8192]u8 = undefined;
        const resp = try protocol.readLine(self.fd, &resp_buf);
        return self.allocator.dupe(u8, resp);
    }

    /// ヘルスチェック。アプリの初期化完了状態と要素数を返す。
    pub fn health(self: *InspectorClient) !HealthResult {
        var buf: [256]u8 = undefined;
        const req = try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"method\":\"health\"}}", .{self.nextId()});
        try protocol.writeLine(self.fd, req);

        var resp_buf: [4096]u8 = undefined;
        const resp = try protocol.readLine(self.fd, &resp_buf);
        if (std.mem.indexOf(u8, resp, "\"error\":") != null) {
            return error.HealthFailed;
        }
        const ready = if (std.mem.indexOf(u8, resp, "\"ready\":true") != null) true else false;
        const element_count: usize = @intCast(@max(0, extractInt(resp, "\"element_count\":")));
        return .{ .ready = ready, .element_count = element_count };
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
};

// ================================================================
// JSON フィールド抽出 (inspector.zig と同じ)
// ================================================================

fn extractString(json: []const u8, key: []const u8) ?[]const u8 {
    const start_idx = std.mem.indexOf(u8, json, key) orelse return null;
    const val_start = start_idx + key.len;
    if (val_start >= json.len) return null;
    const val_end = std.mem.indexOfScalarPos(u8, json, val_start, '"') orelse return null;
    return json[val_start..val_end];
}

fn extractInt(json: []const u8, key: []const u8) i64 {
    const start_idx = std.mem.indexOf(u8, json, key) orelse return 0;
    const val_start = start_idx + key.len;
    if (val_start >= json.len) return 0;
    var end = val_start;
    while (end < json.len and (json[end] >= '0' and json[end] <= '9' or json[end] == '-')) : (end += 1) {}
    if (end == val_start) return 0;
    return std.fmt.parseInt(i64, json[val_start..end], 10) catch 0;
}

fn extractFloat(json: []const u8, key: []const u8) f64 {
    const start_idx = std.mem.indexOf(u8, json, key) orelse return 0;
    const val_start = start_idx + key.len;
    if (val_start >= json.len) return 0;
    var end = val_start;
    while (end < json.len and (json[end] >= '0' and json[end] <= '9' or json[end] == '.' or json[end] == '-')) : (end += 1) {}
    if (end == val_start) return 0;
    return std.fmt.parseFloat(f64, json[val_start..end]) catch 0;
}

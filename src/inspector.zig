// Inspector SDK — テスト対象アプリに組み込むサーバー
//
// ゲームやカスタム描画アプリに組み込み、UI 要素を登録・操作する。
// playheavy テストランナーから JSON-RPC 2.0 over TCP でクエリ・操作を受け付ける。
//
// プロトコルメソッド:
//   ping, health, list, find, find_all, click, get_text, fill, type_text,
//   screenshot, subscribe, unsubscribe, [カスタムメソッド]
//
// 使い方:
//   var inspector = try Inspector.init(allocator, .{});
//   defer inspector.deinit();
//
//   // 要素登録 (カスタムプロパティ付き)
//   _ = try inspector.register(.{ .role = .button, .name = "Start",
//       .bounds = .{ .x = 100, .y = 200, .width = 80, .height = 30 },
//       .properties = &.{.{ .key = "status", .value = "idle" }} });
//
//   // ゲームループ内で動的更新
//   inspector.updateBounds(eid, new_bounds);
//   try inspector.updateText(eid, "Score: 100");
//   try inspector.updateProperty(eid, "status", "running");
//
//   // カスタムメソッド登録
//   try inspector.registerMethod("reset_game", .{
//       .ctx = @ptrCast(&game_state),
//       .func = &resetGameHandler,
//   });

const std = @import("std");
const protocol = @import("protocol.zig");

pub const Options = struct {
    port: u16 = protocol.DEFAULT_PORT,
};

/// カスタムプロパティ (key-value ペア)。
pub const Property = struct {
    key: []const u8,
    value: []const u8,
};

/// 登録された UI 要素。
const RegisteredElement = struct {
    role: protocol.Role,
    name: []const u8,
    bounds: protocol.Bounds,
    text: []const u8,
    active: bool,
    properties: []const Property,
};

/// カスタムメソッドハンドラ。アプリ固有のメソッドを Inspector に登録する。
pub const MethodHandler = struct {
    ctx: *anyopaque,
    func: *const fn (ctx: *anyopaque, params_json: []const u8, resp_buf: []u8) anyerror![]const u8,
};

/// イベント種類。
pub const EventKind = enum {
    element_added,
    element_removed,
    text_changed,
    bounds_changed,
    property_changed,

    pub fn toString(self: EventKind) []const u8 {
        return @tagName(self);
    }

    pub fn fromString(s: []const u8) ?EventKind {
        inline for (std.meta.fields(EventKind)) |f| {
            if (std.mem.eql(u8, s, f.name)) return @enumFromInt(f.value);
        }
        return null;
    }
};

/// サブスクリプション (クライアント fd + イベント種類 + オプションの eid フィルタ)。
const Subscription = struct {
    fd: std.posix.socket_t,
    event: EventKind,
    eid_filter: ?usize, // null = 全要素
};

pub const Inspector = struct {
    allocator: std.mem.Allocator,
    elements: std.ArrayList(RegisteredElement),
    custom_methods: std.StringHashMapUnmanaged(MethodHandler),
    subscriptions: std.ArrayList(Subscription),
    mutex: std.Thread.Mutex,
    write_mutex: std.Thread.Mutex,
    thread: ?std.Thread,
    running: std.atomic.Value(bool),
    ready: std.atomic.Value(bool),
    port: u16,
    server_fd: ?std.posix.socket_t,
    client_fd: ?std.posix.socket_t,

    /// Inspector をヒープに確保して初期化する。ポインタが安定するためスレッドに渡せる。
    pub fn init(allocator: std.mem.Allocator, options: Options) !*Inspector {
        const self = try allocator.create(Inspector);
        errdefer allocator.destroy(self);

        self.* = .{
            .allocator = allocator,
            .elements = .empty,
            .custom_methods = .empty,
            .subscriptions = .empty,
            .mutex = .{},
            .write_mutex = .{},
            .thread = null,
            .running = std.atomic.Value(bool).init(true),
            .ready = std.atomic.Value(bool).init(false),
            .port = options.port,
            .server_fd = null,
            .client_fd = null,
        };

        self.thread = try std.Thread.spawn(.{}, serverThread, .{self});
        return self;
    }

    pub fn deinit(self: *Inspector) void {
        self.running.store(false, .release);

        // サーバーソケットを閉じて accept を unblock
        if (self.server_fd) |fd| {
            std.posix.close(fd);
            self.server_fd = null;
        }

        // クライアント接続を shutdown して readLine をアンブロック
        {
            self.write_mutex.lock();
            defer self.write_mutex.unlock();
            if (self.client_fd) |cfd| {
                std.posix.shutdown(cfd, .both) catch {};
            }
        }

        if (self.thread) |t| t.join();

        // サブスクリプション解放
        self.subscriptions.deinit(self.allocator);

        // カスタムメソッドのキー解放
        var it = self.custom_methods.iterator();
        while (it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
        }
        self.custom_methods.deinit(self.allocator);

        // 登録要素のメモリ解放
        for (self.elements.items) |elem| {
            self.allocator.free(elem.name);
            if (elem.text.len > 0) self.allocator.free(elem.text);
            for (elem.properties) |prop| {
                self.allocator.free(prop.key);
                if (prop.value.len > 0) self.allocator.free(prop.value);
            }
            if (elem.properties.len > 0) self.allocator.free(elem.properties);
        }
        self.elements.deinit(self.allocator);

        const allocator = self.allocator;
        allocator.destroy(self);
    }

    /// UI 要素を登録する。返り値は要素 ID (eid)。
    pub fn register(self: *Inspector, def: struct {
        role: protocol.Role = .custom,
        name: []const u8,
        bounds: protocol.Bounds = .{},
        text: []const u8 = "",
        properties: []const Property = &.{},
    }) !usize {
        self.mutex.lock();
        defer self.mutex.unlock();

        const name_copy = try self.allocator.dupe(u8, def.name);
        errdefer self.allocator.free(name_copy);
        const text_copy = if (def.text.len > 0) try self.allocator.dupe(u8, def.text) else "";

        // カスタムプロパティをコピー
        const props = try self.allocator.alloc(Property, def.properties.len);
        errdefer self.allocator.free(props);
        for (def.properties, 0..) |prop, i| {
            props[i] = .{
                .key = try self.allocator.dupe(u8, prop.key),
                .value = try self.allocator.dupe(u8, prop.value),
            };
        }

        const eid = self.elements.items.len;
        try self.elements.append(self.allocator, .{
            .role = def.role,
            .name = name_copy,
            .bounds = def.bounds,
            .text = text_copy,
            .active = true,
            .properties = props,
        });
        self.notifyElementAdded(eid);
        return eid;
    }

    /// 要素の座標を更新する。
    pub fn updateBounds(self: *Inspector, eid: usize, bounds: protocol.Bounds) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (eid < self.elements.items.len) {
            self.elements.items[eid].bounds = bounds;
            self.notifyEvent(.bounds_changed, eid);
        }
    }

    /// 要素のテキストを更新する。
    pub fn updateText(self: *Inspector, eid: usize, text: []const u8) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (eid >= self.elements.items.len) return;

        const elem = &self.elements.items[eid];
        const new_text = try self.allocator.dupe(u8, text);
        if (elem.text.len > 0) self.allocator.free(elem.text);
        elem.text = new_text;
        self.notifyEvent(.text_changed, eid);
    }

    /// 要素のカスタムプロパティを更新する。キーが存在すれば値を上書き、なければ追加。
    pub fn updateProperty(self: *Inspector, eid: usize, key: []const u8, value: []const u8) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (eid >= self.elements.items.len) return;

        const elem = &self.elements.items[eid];

        // 既存キーを検索
        for (elem.properties) |*prop| {
            if (std.mem.eql(u8, prop.key, key)) {
                const old_value = prop.value;
                const new_value = try self.allocator.dupe(u8, value);
                prop.value = new_value;
                if (old_value.len > 0) self.allocator.free(old_value);
                self.notifyPropertyChanged(eid, key, value);
                return;
            }
        }

        // 新規追加
        const old_props = elem.properties;
        const new_props = try self.allocator.alloc(Property, old_props.len + 1);
        @memcpy(new_props[0..old_props.len], old_props);
        new_props[old_props.len] = .{
            .key = try self.allocator.dupe(u8, key),
            .value = try self.allocator.dupe(u8, value),
        };
        if (old_props.len > 0) self.allocator.free(old_props);
        elem.properties = new_props;
        self.notifyPropertyChanged(eid, key, value);
    }

    /// 要素を無効化する。
    pub fn unregister(self: *Inspector, eid: usize) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (eid < self.elements.items.len) {
            self.elements.items[eid].active = false;
            self.notifyEvent(.element_removed, eid);
        }
    }

    /// アプリの初期化完了を通知する。health メソッドが ready:true を返すようになる。
    pub fn setReady(self: *Inspector) void {
        self.ready.store(true, .release);
    }

    /// カスタムメソッドを登録する。アプリ固有の操作を Inspector 経由で実行可能にする。
    pub fn registerMethod(self: *Inspector, name: []const u8, handler: MethodHandler) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const name_copy = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(name_copy);
        try self.custom_methods.put(self.allocator, name_copy, handler);
    }

    // ================================================================
    // TCP サーバー (バックグラウンドスレッド)
    // ================================================================

    fn serverThread(self: *Inspector) void {
        self.runServer() catch |err| {
            std.log.err("Inspector server failed: {s}", .{@errorName(err)});
        };
    }

    fn runServer(self: *Inspector) !void {
        const addr = std.net.Address.initIp4(.{ 127, 0, 0, 1 }, self.port);
        const fd = try std.posix.socket(std.posix.AF.INET, std.posix.SOCK.STREAM, 0);

        // SO_REUSEADDR
        const one: u32 = 1;
        std.posix.setsockopt(fd, std.posix.SOL.SOCKET, std.posix.SO.REUSEADDR, std.mem.asBytes(&one)) catch {};

        try std.posix.bind(fd, &addr.any, @intCast(@as(usize, @sizeOf(std.posix.sockaddr.in))));
        try std.posix.listen(fd, 1);

        self.mutex.lock();
        self.server_fd = fd;
        self.mutex.unlock();

        while (self.running.load(.acquire)) {
            const conn_fd = std.posix.accept(fd, null, null, 0) catch |e| {
                if (!self.running.load(.acquire)) return;
                if (e == error.ConnectionAborted) continue;
                return e;
            };
            self.handleConnection(conn_fd);
            std.posix.close(conn_fd);
        }
    }

    fn handleConnection(self: *Inspector, fd: std.posix.socket_t) void {
        // client_fd を記録 (deinit で shutdown するため)
        {
            self.write_mutex.lock();
            defer self.write_mutex.unlock();
            self.client_fd = fd;
        }
        defer {
            self.write_mutex.lock();
            defer self.write_mutex.unlock();
            self.client_fd = null;
        }
        defer self.removeSubscriptionsForFd(fd);

        var reader = protocol.LineReader.init(fd);
        while (self.running.load(.acquire)) {
            var read_buf: [4096]u8 = undefined;
            const line = reader.readLine(&read_buf) catch return;

            var resp_buf: [8192]u8 = undefined;
            const response = self.processRequest(fd, line, &resp_buf) catch continue;

            // screenshot は大きなレスポンスを直接 fd に書き込み済みなので空文字列が返る
            if (response.len > 0) {
                self.safeWriteLine(fd, response) catch return;
            }
        }
    }

    /// write_mutex で排他制御して writeLine を実行する。
    fn safeWriteLine(self: *Inspector, fd: std.posix.socket_t, data: []const u8) !void {
        self.write_mutex.lock();
        defer self.write_mutex.unlock();
        return protocol.writeLine(fd, data);
    }

    fn processRequest(self: *Inspector, conn_fd: std.posix.socket_t, line: []const u8, resp_buf: []u8) ![]const u8 {
        // JSON-RPC 2.0 リクエストを std.json でパース
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();

        const req = protocol.parseRequest(arena.allocator(), line) catch |err| {
            return switch (err) {
                error.InvalidMessage => protocol.fmtError(resp_buf, null, protocol.ErrorCode.INVALID_REQUEST, "Invalid Request"),
                else => protocol.fmtError(resp_buf, null, protocol.ErrorCode.PARSE_ERROR, "Parse error"),
            };
        };

        const id = req.id;
        const method = req.method;
        const params = req.params;

        const response = self.dispatchMethod(conn_fd, id, method, params, line, resp_buf) catch |err| {
            if (err == error.MessageTooLong) {
                // バッファ超過時はレスポンスバッファを再利用してエラーレスポンスを返す
                return protocol.fmtError(resp_buf, id, protocol.ErrorCode.INTERNAL_ERROR, "response too large") catch return err;
            }
            return err;
        };

        // Notification (id なし) はメソッドを実行するが応答しない
        if (id == null) return "";

        return response;
    }

    /// i64 の eid 値を安全に usize に変換する。範囲外の場合は null。
    fn parseEid(val: i64) ?usize {
        if (val < 0 or val > std.math.maxInt(usize)) return null;
        return @intCast(val);
    }

    /// メソッドディスパッチ。対応するハンドラを呼び出してレスポンスを返す。
    fn dispatchMethod(self: *Inspector, conn_fd: std.posix.socket_t, id: ?i64, method: []const u8, params: ?std.json.ObjectMap, line: []const u8, resp_buf: []u8) ![]const u8 {
        if (std.mem.eql(u8, method, "ping")) {
            return protocol.fmtResult(resp_buf, id,
                \\{"ok":true}
            );
        } else if (std.mem.eql(u8, method, "health")) {
            return self.handleHealth(resp_buf, id);
        } else if (std.mem.eql(u8, method, "list")) {
            return self.handleList(resp_buf, id);
        } else if (std.mem.eql(u8, method, "find")) {
            return self.handleFind(resp_buf, id, protocol.getStr(params, "role"), protocol.getStr(params, "name"));
        } else if (std.mem.eql(u8, method, "find_all")) {
            return self.handleFindAll(resp_buf, id, protocol.getStr(params, "role"), protocol.getStr(params, "name"));
        } else if (std.mem.eql(u8, method, "click")) {
            const eid_val = protocol.getInt(params, "eid") orelse return protocol.fmtError(resp_buf, id, protocol.ErrorCode.INVALID_PARAMS, "missing eid");
            const eid = parseEid(eid_val) orelse return protocol.fmtError(resp_buf, id, protocol.ErrorCode.INVALID_PARAMS, "invalid eid");
            return self.handleClick(resp_buf, id, eid);
        } else if (std.mem.eql(u8, method, "get_text")) {
            const eid_val = protocol.getInt(params, "eid") orelse return protocol.fmtError(resp_buf, id, protocol.ErrorCode.INVALID_PARAMS, "missing eid");
            const eid = parseEid(eid_val) orelse return protocol.fmtError(resp_buf, id, protocol.ErrorCode.INVALID_PARAMS, "invalid eid");
            return self.handleGetText(resp_buf, id, eid);
        } else if (std.mem.eql(u8, method, "fill")) {
            const eid_val = protocol.getInt(params, "eid") orelse return protocol.fmtError(resp_buf, id, protocol.ErrorCode.INVALID_PARAMS, "missing eid");
            const eid = parseEid(eid_val) orelse return protocol.fmtError(resp_buf, id, protocol.ErrorCode.INVALID_PARAMS, "invalid eid");
            const value = protocol.getStr(params, "value") orelse return protocol.fmtError(resp_buf, id, protocol.ErrorCode.INVALID_PARAMS, "missing value");
            return self.handleFill(resp_buf, id, eid, value);
        } else if (std.mem.eql(u8, method, "type_text")) {
            const text = protocol.getStr(params, "text") orelse return protocol.fmtError(resp_buf, id, protocol.ErrorCode.INVALID_PARAMS, "missing text");
            const eid_opt: ?usize = if (protocol.getInt(params, "eid")) |e|
                parseEid(e) orelse return protocol.fmtError(resp_buf, id, protocol.ErrorCode.INVALID_PARAMS, "invalid eid")
            else
                null;
            return self.handleTypeText(resp_buf, id, text, eid_opt);
        } else if (std.mem.eql(u8, method, "subscribe")) {
            const event_str = protocol.getStr(params, "event") orelse return protocol.fmtError(resp_buf, id, protocol.ErrorCode.INVALID_PARAMS, "missing event");
            const eid_filter: ?usize = if (protocol.getInt(params, "eid")) |e|
                parseEid(e) orelse return protocol.fmtError(resp_buf, id, protocol.ErrorCode.INVALID_PARAMS, "invalid eid")
            else
                null;
            return self.handleSubscribe(resp_buf, id, conn_fd, event_str, eid_filter);
        } else if (std.mem.eql(u8, method, "unsubscribe")) {
            const event_str = protocol.getStr(params, "event") orelse return protocol.fmtError(resp_buf, id, protocol.ErrorCode.INVALID_PARAMS, "missing event");
            return self.handleUnsubscribe(resp_buf, id, conn_fd, event_str);
        } else if (std.mem.eql(u8, method, "screenshot")) {
            // screenshot は大きなレスポンスを返すため、直接 fd に書き込む
            // notification の場合はスキップ (直書きなので processRequest の notification チェックが効かない)
            if (id != null) {
                self.handleScreenshotDirect(conn_fd, id) catch {};
            }
            return ""; // 空文字列を返して writeLine をスキップ
        } else {
            // カスタムメソッドを検索（mutex なしで呼び出す — ハンドラ側で必要に応じてロック）
            if (self.custom_methods.get(method)) |handler| {
                // ハンドラは result の中身を返す。JSON-RPC 2.0 でラップする。
                var custom_buf: [4096]u8 = undefined;
                const result_body = handler.func(handler.ctx, line, &custom_buf) catch |e| {
                    return protocol.fmtError(resp_buf, id, protocol.ErrorCode.INTERNAL_ERROR, @errorName(e));
                };
                return protocol.fmtResult(resp_buf, id, result_body);
            }
            return protocol.fmtError(resp_buf, id, protocol.ErrorCode.METHOD_NOT_FOUND, "unknown method");
        }
    }

    /// 要素の JSON を buf に書き込む。返り値は書き込んだバイト数。
    /// 文字列フィールドは JSON エスケープされる。
    fn fmtElementJson(buf: []u8, eid: usize, elem: RegisteredElement) !usize {
        // name と text をエスケープ (worst case: 全文字が6バイトに展開)
        var name_esc_buf: [4096]u8 = undefined;
        const name_esc = protocol.jsonEscapeString(&name_esc_buf, elem.name) catch return error.MessageTooLong;
        var text_esc_buf: [4096]u8 = undefined;
        const text_esc = protocol.jsonEscapeString(&text_esc_buf, elem.text) catch return error.MessageTooLong;

        var offset: usize = 0;
        offset += (std.fmt.bufPrint(buf[offset..],
            \\{{"eid":{d},"role":"{s}","name":"{s}","x":{d:.1},"y":{d:.1},"w":{d:.1},"h":{d:.1},"text":"{s}"
        , .{ eid, elem.role.toString(), name_esc, elem.bounds.x, elem.bounds.y, elem.bounds.width, elem.bounds.height, text_esc }) catch return error.MessageTooLong).len;

        // カスタムプロパティを追加 (キーと値をエスケープ)
        for (elem.properties) |prop| {
            var key_esc_buf: [2048]u8 = undefined;
            const key_esc = protocol.jsonEscapeString(&key_esc_buf, prop.key) catch return error.MessageTooLong;
            var val_esc_buf: [2048]u8 = undefined;
            const val_esc = protocol.jsonEscapeString(&val_esc_buf, prop.value) catch return error.MessageTooLong;
            offset += (std.fmt.bufPrint(buf[offset..],
                \\,"{s}":"{s}"
            , .{ key_esc, val_esc }) catch return error.MessageTooLong).len;
        }

        if (offset >= buf.len) return error.MessageTooLong;
        buf[offset] = '}';
        offset += 1;
        return offset;
    }

    fn handleHealth(self: *Inspector, buf: []u8, id: ?i64) ![]const u8 {
        const is_ready = self.ready.load(.acquire);
        self.mutex.lock();
        defer self.mutex.unlock();
        var count: usize = 0;
        for (self.elements.items) |elem| {
            if (elem.active) count += 1;
        }
        const pid = std.c.getpid();
        var result_buf: [256]u8 = undefined;
        const result_body = try std.fmt.bufPrint(&result_buf, "{{\"ready\":{},\"element_count\":{d},\"pid\":{d}}}", .{ is_ready, count, pid });
        return protocol.fmtResult(buf, id, result_body);
    }

    fn handleList(self: *Inspector, buf: []u8, id: ?i64) ![]const u8 {
        self.mutex.lock();
        defer self.mutex.unlock();

        var offset: usize = 0;
        offset += (std.fmt.bufPrint(buf[offset..],
            \\{{"jsonrpc":"2.0","result":{{"elements":[
        , .{}) catch return error.MessageTooLong).len;

        var first = true;
        for (self.elements.items, 0..) |elem, eid| {
            if (!elem.active) continue;
            if (!first) {
                if (offset >= buf.len) return error.MessageTooLong;
                buf[offset] = ',';
                offset += 1;
            }
            offset += try fmtElementJson(buf[offset..], eid, elem);
            first = false;
        }

        var id_buf: [24]u8 = undefined;
        const id_str = protocol.fmtId(&id_buf, id) catch return error.MessageTooLong;
        offset += (std.fmt.bufPrint(buf[offset..], "]}},\"id\":{s}}}", .{id_str}) catch return error.MessageTooLong).len;
        return buf[0..offset];
    }

    fn handleFind(self: *Inspector, buf: []u8, id: ?i64, role_str: ?[]const u8, name: ?[]const u8) ![]const u8 {
        self.mutex.lock();
        defer self.mutex.unlock();

        const role = if (role_str) |r| protocol.Role.fromString(r) else null;

        for (self.elements.items, 0..) |elem, eid| {
            if (!elem.active) continue;
            if (role) |r| {
                if (elem.role != r) continue;
            }
            if (name) |n| {
                if (!std.mem.eql(u8, elem.name, n)) continue;
            }
            // result に ElementInfo を含める
            var offset: usize = 0;
            offset += (std.fmt.bufPrint(buf[offset..],
                \\{{"jsonrpc":"2.0","result":
            , .{}) catch return error.MessageTooLong).len;

            var elem_buf: [4096]u8 = undefined;
            const elem_len = try fmtElementJson(&elem_buf, eid, elem);
            @memcpy(buf[offset..][0..elem_len], elem_buf[0..elem_len]);
            offset += elem_len;

            var id_buf2: [24]u8 = undefined;
            const id_str2 = protocol.fmtId(&id_buf2, id) catch return error.MessageTooLong;
            offset += (std.fmt.bufPrint(buf[offset..], ",\"id\":{s}}}", .{id_str2}) catch return error.MessageTooLong).len;
            return buf[0..offset];
        }
        return protocol.fmtError(buf, id, protocol.ErrorCode.NOT_FOUND, "not found");
    }

    fn handleFindAll(self: *Inspector, buf: []u8, id: ?i64, role_str: ?[]const u8, name: ?[]const u8) ![]const u8 {
        self.mutex.lock();
        defer self.mutex.unlock();

        const role = if (role_str) |r| protocol.Role.fromString(r) else null;

        var offset: usize = 0;
        offset += (std.fmt.bufPrint(buf[offset..],
            \\{{"jsonrpc":"2.0","result":{{"elements":[
        , .{}) catch return error.MessageTooLong).len;

        var first = true;
        for (self.elements.items, 0..) |elem, eid| {
            if (!elem.active) continue;
            if (role) |r| {
                if (elem.role != r) continue;
            }
            if (name) |n| {
                if (!std.mem.eql(u8, elem.name, n)) continue;
            }
            if (!first) {
                if (offset >= buf.len) return error.MessageTooLong;
                buf[offset] = ',';
                offset += 1;
            }
            offset += try fmtElementJson(buf[offset..], eid, elem);
            first = false;
        }

        var id_buf3: [24]u8 = undefined;
        const id_str3 = protocol.fmtId(&id_buf3, id) catch return error.MessageTooLong;
        offset += (std.fmt.bufPrint(buf[offset..], "]}},\"id\":{s}}}", .{id_str3}) catch return error.MessageTooLong).len;
        return buf[0..offset];
    }

    fn handleClick(self: *Inspector, buf: []u8, id: ?i64, eid: usize) ![]const u8 {
        self.mutex.lock();
        defer self.mutex.unlock();

        if (eid >= self.elements.items.len or !self.elements.items[eid].active) {
            return protocol.fmtError(buf, id, protocol.ErrorCode.INVALID_EID, "invalid eid");
        }

        // 要素の中心座標を返す (クライアントが CGEvent を送信する)
        const b = self.elements.items[eid].bounds;
        var result_buf: [128]u8 = undefined;
        const result_body = try std.fmt.bufPrint(&result_buf, "{{\"x\":{d:.1},\"y\":{d:.1}}}", .{ b.centerX(), b.centerY() });
        return protocol.fmtResult(buf, id, result_body);
    }

    fn handleGetText(self: *Inspector, buf: []u8, id: ?i64, eid: usize) ![]const u8 {
        self.mutex.lock();
        defer self.mutex.unlock();

        if (eid >= self.elements.items.len or !self.elements.items[eid].active) {
            return protocol.fmtError(buf, id, protocol.ErrorCode.INVALID_EID, "invalid eid");
        }

        var text_esc_buf: [2048]u8 = undefined;
        const text_esc = protocol.jsonEscapeString(&text_esc_buf, self.elements.items[eid].text) catch
            return protocol.fmtError(buf, id, protocol.ErrorCode.INTERNAL_ERROR, "text too long");
        var result_buf: [4096]u8 = undefined;
        const result_body = try std.fmt.bufPrint(&result_buf, "{{\"text\":\"{s}\"}}", .{text_esc});
        return protocol.fmtResult(buf, id, result_body);
    }

    fn handleFill(self: *Inspector, buf: []u8, id: ?i64, eid: usize, value: []const u8) ![]const u8 {
        self.mutex.lock();
        defer self.mutex.unlock();

        if (eid >= self.elements.items.len or !self.elements.items[eid].active) {
            return protocol.fmtError(buf, id, protocol.ErrorCode.INVALID_EID, "invalid eid");
        }

        const elem = &self.elements.items[eid];
        const new_text = self.allocator.dupe(u8, value) catch
            return protocol.fmtError(buf, id, protocol.ErrorCode.INTERNAL_ERROR, "alloc failed");
        if (elem.text.len > 0) self.allocator.free(elem.text);
        elem.text = new_text;
        self.notifyEvent(.text_changed, eid);

        return protocol.fmtEmptyResult(buf, id);
    }

    fn handleTypeText(self: *Inspector, buf: []u8, id: ?i64, text: []const u8, eid_opt: ?usize) ![]const u8 {
        // type_text はテキスト追記として扱う。
        // eid が指定されていればその要素に、省略時は最初の text_field に追記する。
        self.mutex.lock();
        defer self.mutex.unlock();

        if (eid_opt) |eid| {
            if (eid >= self.elements.items.len or !self.elements.items[eid].active) {
                return protocol.fmtError(buf, id, protocol.ErrorCode.INVALID_EID, "invalid eid");
            }
            self.appendElemText(&self.elements.items[eid], text) catch
                return protocol.fmtError(buf, id, protocol.ErrorCode.INTERNAL_ERROR, "alloc failed");
            self.notifyEvent(.text_changed, eid);
            return protocol.fmtEmptyResult(buf, id);
        }

        // eid 省略時: 最初の text_field にフォールバック
        for (self.elements.items, 0..) |*elem, eid| {
            if (!elem.active) continue;
            if (elem.role == .text_field) {
                self.appendElemText(elem, text) catch
                    return protocol.fmtError(buf, id, protocol.ErrorCode.INTERNAL_ERROR, "alloc failed");
                self.notifyEvent(.text_changed, eid);
                return protocol.fmtEmptyResult(buf, id);
            }
        }

        return protocol.fmtError(buf, id, protocol.ErrorCode.NO_TEXT_FIELD, "no text_field element");
    }

    /// 要素のテキスト末尾に追記する。mutex は呼び出し側で保持済みの前提。
    fn appendElemText(self: *Inspector, elem: *RegisteredElement, text: []const u8) !void {
        const old = elem.text;
        const new_text = try self.allocator.alloc(u8, old.len + text.len);
        @memcpy(new_text[0..old.len], old);
        @memcpy(new_text[old.len..], text);
        if (old.len > 0) self.allocator.free(old);
        elem.text = new_text;
    }

    /// screenshot を直接 fd に書き込む (大きなレスポンス対応)。
    fn handleScreenshotDirect(self: *Inspector, fd: std.posix.socket_t, id: ?i64) !void {
        // screencapture で一時ファイルにキャプチャ
        var tmp_path_buf: [128]u8 = undefined;
        const tmp_path = std.fmt.bufPrint(
            &tmp_path_buf,
            "/tmp/playheavy_screenshot_{d}_{x}.png",
            .{ std.c.getpid(), std.crypto.random.int(u64) },
        ) catch {
            var err_buf: [256]u8 = undefined;
            const err_msg = protocol.fmtError(&err_buf, id, protocol.ErrorCode.SCREENSHOT_FAILED, "screencapture failed") catch return;
            self.safeWriteLine(fd, err_msg) catch {};
            return;
        };
        defer std.fs.deleteFileAbsolute(tmp_path) catch {};

        var child = std.process.Child.init(
            &.{ "/usr/sbin/screencapture", "-x", tmp_path },
            self.allocator,
        );
        const term = child.spawnAndWait() catch {
            var err_buf: [256]u8 = undefined;
            const err_msg = protocol.fmtError(&err_buf, id, protocol.ErrorCode.SCREENSHOT_FAILED, "screencapture failed") catch return;
            self.safeWriteLine(fd, err_msg) catch {};
            return;
        };
        switch (term) {
            .Exited => |code| {
                if (code != 0) {
                    var err_buf: [256]u8 = undefined;
                    const err_msg = protocol.fmtError(&err_buf, id, protocol.ErrorCode.SCREENSHOT_FAILED, "screencapture failed") catch return;
                    self.safeWriteLine(fd, err_msg) catch {};
                    return;
                }
            },
            else => {
                var err_buf: [256]u8 = undefined;
                const err_msg = protocol.fmtError(&err_buf, id, protocol.ErrorCode.SCREENSHOT_FAILED, "screencapture failed") catch return;
                self.safeWriteLine(fd, err_msg) catch {};
                return;
            },
        }

        // PNG ファイルを読み込み
        const file = std.fs.openFileAbsolute(tmp_path, .{}) catch {
            var err_buf: [256]u8 = undefined;
            const err_msg = protocol.fmtError(&err_buf, id, protocol.ErrorCode.SCREENSHOT_READ_FAILED, "cannot read screenshot") catch return;
            self.safeWriteLine(fd, err_msg) catch {};
            return;
        };
        defer file.close();

        const png_data = file.readToEndAlloc(self.allocator, 10 * 1024 * 1024) catch {
            var err_buf: [256]u8 = undefined;
            const err_msg = protocol.fmtError(&err_buf, id, protocol.ErrorCode.SCREENSHOT_TOO_LARGE, "screenshot too large") catch return;
            self.safeWriteLine(fd, err_msg) catch {};
            return;
        };
        defer self.allocator.free(png_data);

        // Base64 エンコード → JSON-RPC 2.0 レスポンス
        const b64_len = std.base64.standard.Encoder.calcSize(png_data.len);
        // {"jsonrpc":"2.0","result":{"image":"...BASE64..."},"id":N}
        const header = std.fmt.allocPrint(self.allocator,
            \\{{"jsonrpc":"2.0","result":{{"image":"
        , .{}) catch return;
        defer self.allocator.free(header);

        var ss_id_buf: [24]u8 = undefined;
        const ss_id_str = protocol.fmtId(&ss_id_buf, id) catch return;
        const footer = std.fmt.allocPrint(self.allocator, "\"}},\"id\":{s}}}", .{ss_id_str}) catch return;
        defer self.allocator.free(footer);

        const total_len = header.len + b64_len + footer.len;
        const response = self.allocator.alloc(u8, total_len) catch return;
        defer self.allocator.free(response);

        @memcpy(response[0..header.len], header);
        _ = std.base64.standard.Encoder.encode(response[header.len..][0..b64_len], png_data);
        @memcpy(response[header.len + b64_len ..][0..footer.len], footer);

        self.safeWriteLine(fd, response) catch {};
    }

    fn handleSubscribe(self: *Inspector, buf: []u8, id: ?i64, fd: std.posix.socket_t, event_str: []const u8, eid_filter: ?usize) ![]const u8 {
        const event = EventKind.fromString(event_str) orelse
            return protocol.fmtError(buf, id, protocol.ErrorCode.UNKNOWN_EVENT, "unknown event");

        self.mutex.lock();
        defer self.mutex.unlock();

        // 重複チェック
        for (self.subscriptions.items) |sub| {
            if (sub.fd == fd and sub.event == event and sub.eid_filter == eid_filter) {
                return protocol.fmtEmptyResult(buf, id);
            }
        }

        self.subscriptions.append(self.allocator, .{
            .fd = fd,
            .event = event,
            .eid_filter = eid_filter,
        }) catch return protocol.fmtError(buf, id, protocol.ErrorCode.INTERNAL_ERROR, "subscribe failed");

        return protocol.fmtEmptyResult(buf, id);
    }

    fn handleUnsubscribe(self: *Inspector, buf: []u8, id: ?i64, fd: std.posix.socket_t, event_str: []const u8) ![]const u8 {
        const event = EventKind.fromString(event_str) orelse
            return protocol.fmtError(buf, id, protocol.ErrorCode.UNKNOWN_EVENT, "unknown event");

        self.mutex.lock();
        defer self.mutex.unlock();

        // fd + event が一致するサブスクリプションを全削除
        var i: usize = 0;
        while (i < self.subscriptions.items.len) {
            if (self.subscriptions.items[i].fd == fd and self.subscriptions.items[i].event == event) {
                _ = self.subscriptions.swapRemove(i);
            } else {
                i += 1;
            }
        }

        return protocol.fmtEmptyResult(buf, id);
    }

    /// 接続切断時にサブスクリプションをクリーンアップする。
    fn removeSubscriptionsForFd(self: *Inspector, fd: std.posix.socket_t) void {
        self.mutex.lock();
        defer self.mutex.unlock();

        var i: usize = 0;
        while (i < self.subscriptions.items.len) {
            if (self.subscriptions.items[i].fd == fd) {
                _ = self.subscriptions.swapRemove(i);
            } else {
                i += 1;
            }
        }
    }

    /// イベントを通知する (内部用)。mutex は呼び出し側で保持済みの前提。
    /// メッセージと宛先 fd をコピーし、mutex 外で送信する。
    fn notifyEvent(self: *Inspector, event: EventKind, eid: usize) void {
        var evt_buf: [8192]u8 = undefined;
        const msg = self.fmtEventJson(&evt_buf, event, eid, null, null) orelse {
            std.log.warn("playheavy: event notification dropped (buffer overflow): event={s} eid={d}", .{ event.toString(), eid });
            return;
        };
        self.broadcastToSubscribers(event, eid, msg);
    }

    /// property_changed イベントを通知する。変更されたキーと値を含む。
    fn notifyPropertyChanged(self: *Inspector, eid: usize, key: []const u8, value: []const u8) void {
        var evt_buf: [8192]u8 = undefined;
        const msg = self.fmtEventJson(&evt_buf, .property_changed, eid, key, value) orelse {
            std.log.warn("playheavy: property_changed notification dropped (buffer overflow): eid={d} key={s}", .{ eid, key });
            return;
        };
        self.broadcastToSubscribers(.property_changed, eid, msg);
    }

    /// サブスクライバにメッセージを送信する共通ヘルパー。
    /// mutex は呼び出し側で保持済みの前提。送信中は一時的に解放する。
    fn broadcastToSubscribers(self: *Inspector, event: EventKind, eid: usize, msg: []const u8) void {
        if (!self.hasSubscriber(event, eid)) return;

        // 宛先 fd をスタックバッファにコピー (64件超はヒープフォールバック)
        var stack_fds: [64]std.posix.socket_t = undefined;
        const need_heap = self.subscriptions.items.len > stack_fds.len;
        const fds = if (need_heap)
            self.allocator.alloc(std.posix.socket_t, self.subscriptions.items.len) catch return
        else
            stack_fds[0..self.subscriptions.items.len];
        defer if (need_heap) self.allocator.free(fds);

        var fd_count: usize = 0;
        for (self.subscriptions.items) |sub| {
            if (sub.event != event) continue;
            if (sub.eid_filter) |filter_eid| {
                if (filter_eid != eid) continue;
            }
            fds[fd_count] = sub.fd;
            fd_count += 1;
        }

        // メッセージをコピーして mutex 外で送信
        var msg_copy: [8192]u8 = undefined;
        const msg_len = @min(msg.len, msg_copy.len);
        @memcpy(msg_copy[0..msg_len], msg[0..msg_len]);

        self.mutex.unlock();
        defer self.mutex.lock();
        for (fds[0..fd_count]) |fd| {
            self.safeWriteLine(fd, msg_copy[0..msg_len]) catch {};
        }
    }

    /// 指定イベント・eid に対するサブスクライバが存在するか確認する。
    fn hasSubscriber(self: *Inspector, event: EventKind, eid: usize) bool {
        for (self.subscriptions.items) |sub| {
            if (sub.event != event) continue;
            if (sub.eid_filter) |filter_eid| {
                if (filter_eid != eid) continue;
            }
            return true;
        }
        return false;
    }

    /// イベント JSON を JSON-RPC 2.0 Notification 形式でバッファに書き込む。
    /// 文字列フィールドは JSON エスケープされる。
    fn fmtEventJson(self: *Inspector, evt_buf: []u8, event: EventKind, eid: usize, prop_key: ?[]const u8, prop_value: ?[]const u8) ?[]const u8 {
        const elem = if (eid < self.elements.items.len) self.elements.items[eid] else return null;

        // name と text をエスケープ (バッファ拡大)
        var name_esc_buf: [4096]u8 = undefined;
        const name_esc = protocol.jsonEscapeString(&name_esc_buf, elem.name) catch return null;
        var text_esc_buf: [4096]u8 = undefined;
        const text_esc = protocol.jsonEscapeString(&text_esc_buf, elem.text) catch return null;

        var offset: usize = 0;
        offset += (std.fmt.bufPrint(evt_buf[offset..],
            \\{{"jsonrpc":"2.0","method":"event.{s}","params":{{"eid":{d},"role":"{s}","name":"{s}","text":"{s}"
        , .{ event.toString(), eid, elem.role.toString(), name_esc, text_esc }) catch return null).len;

        // カスタムプロパティを含める (エスケープ済み)
        for (elem.properties) |prop| {
            var key_esc_buf: [2048]u8 = undefined;
            const key_esc = protocol.jsonEscapeString(&key_esc_buf, prop.key) catch return null;
            var val_esc_buf: [2048]u8 = undefined;
            const val_esc = protocol.jsonEscapeString(&val_esc_buf, prop.value) catch return null;
            offset += (std.fmt.bufPrint(evt_buf[offset..],
                \\,"{s}":"{s}"
            , .{ key_esc, val_esc }) catch return null).len;
        }

        // property_changed の場合、変更されたキーと値を追加 (エスケープ済み)
        if (prop_key) |key| {
            if (prop_value) |val| {
                var pk_esc_buf: [512]u8 = undefined;
                const pk_esc = protocol.jsonEscapeString(&pk_esc_buf, key) catch return null;
                var pv_esc_buf: [512]u8 = undefined;
                const pv_esc = protocol.jsonEscapeString(&pv_esc_buf, val) catch return null;
                offset += (std.fmt.bufPrint(evt_buf[offset..],
                    \\,"key":"{s}","value":"{s}"
                , .{ pk_esc, pv_esc }) catch return null).len;
            }
        }

        // params オブジェクトとトップレベルオブジェクトを閉じる
        if (offset + 2 > evt_buf.len) return null;
        evt_buf[offset] = '}';
        offset += 1;
        evt_buf[offset] = '}';
        offset += 1;
        return evt_buf[0..offset];
    }

    /// イベント通知付き要素登録。register() の結果に対して element_added を発火。
    fn notifyElementAdded(self: *Inspector, eid: usize) void {
        self.notifyEvent(.element_added, eid);
    }
};

// ================================================================
// テスト
// ================================================================

test "updateProperty: 既存キーの値更新で旧値が正しく解放される" {
    const allocator = std.testing.allocator;
    const inspector = try Inspector.init(allocator, .{ .port = 0 });
    defer inspector.deinit();

    const eid = try inspector.register(.{
        .name = "test_elem",
        .properties = &.{.{ .key = "color", .value = "red" }},
    });

    // 値を更新
    try inspector.updateProperty(eid, "color", "blue");

    // 更新後の値を確認
    inspector.mutex.lock();
    defer inspector.mutex.unlock();
    const elem = inspector.elements.items[eid];
    for (elem.properties) |prop| {
        if (std.mem.eql(u8, prop.key, "color")) {
            try std.testing.expectEqualStrings("blue", prop.value);
            return;
        }
    }
    return error.TestUnexpectedResult; // "color" キーが見つからない
}

test "updateProperty: 新規キーの追加" {
    const allocator = std.testing.allocator;
    const inspector = try Inspector.init(allocator, .{ .port = 0 });
    defer inspector.deinit();

    const eid = try inspector.register(.{
        .name = "test_elem",
    });

    // 新規プロパティ追加
    try inspector.updateProperty(eid, "status", "active");

    inspector.mutex.lock();
    defer inspector.mutex.unlock();
    const elem = inspector.elements.items[eid];
    try std.testing.expectEqual(@as(usize, 1), elem.properties.len);
    try std.testing.expectEqualStrings("status", elem.properties[0].key);
    try std.testing.expectEqualStrings("active", elem.properties[0].value);
}

test "updateProperty: 複数回更新してもメモリリークしない" {
    const allocator = std.testing.allocator;
    const inspector = try Inspector.init(allocator, .{ .port = 0 });
    defer inspector.deinit();

    const eid = try inspector.register(.{
        .name = "test_elem",
        .properties = &.{.{ .key = "score", .value = "0" }},
    });

    // 同じキーを複数回更新 — リークがあれば testing.allocator が検出する
    try inspector.updateProperty(eid, "score", "10");
    try inspector.updateProperty(eid, "score", "20");
    try inspector.updateProperty(eid, "score", "30");

    inspector.mutex.lock();
    defer inspector.mutex.unlock();
    const elem = inspector.elements.items[eid];
    for (elem.properties) |prop| {
        if (std.mem.eql(u8, prop.key, "score")) {
            try std.testing.expectEqualStrings("30", prop.value);
            return;
        }
    }
    return error.TestUnexpectedResult;
}

test "updateProperty: 空文字列から非空文字列への更新" {
    const allocator = std.testing.allocator;
    const inspector = try Inspector.init(allocator, .{ .port = 0 });
    defer inspector.deinit();

    const eid = try inspector.register(.{
        .name = "test_elem",
        .properties = &.{.{ .key = "tag", .value = "" }},
    });

    try inspector.updateProperty(eid, "tag", "important");

    inspector.mutex.lock();
    defer inspector.mutex.unlock();
    const elem = inspector.elements.items[eid];
    for (elem.properties) |prop| {
        if (std.mem.eql(u8, prop.key, "tag")) {
            try std.testing.expectEqualStrings("important", prop.value);
            return;
        }
    }
    return error.TestUnexpectedResult;
}

test "updateProperty: dupe 失敗時に旧値がダングリングしない (パターン検証)" {
    // updateProperty の既存キー更新パスと同じメモリ操作パターンを再現する。
    //
    // 安全なパターン (現在のコード):
    //   new = try alloc(value);  // 失敗しても old は有効
    //   prop.value = new;
    //   free(old);
    //
    // 危険なパターン (旧コード — Segfault する):
    //   free(old);               // old を先に解放
    //   prop.value = try alloc(value);  // 失敗 → prop.value はダングリング
    //   → deinit で double-free → Segmentation fault (実証済み)

    const base = std.testing.allocator;
    // alloc #0 = dupe("old") 成功, alloc #1 = dupe("new") を失敗させる
    var failing = std.testing.FailingAllocator.init(base, .{ .fail_index = 1 });
    const allocator = failing.allocator();

    const old_value = allocator.dupe(u8, "old") catch unreachable;

    // 安全なパターン: 先に dupe、成功したら旧値を free
    const result = allocator.dupe(u8, "new");
    if (result) |new_value| {
        allocator.free(old_value);
        allocator.free(new_value);
        unreachable;
    } else |_| {
        // dupe 失敗。old_value はまだ有効 → 安全に free できる
        try std.testing.expectEqualStrings("old", old_value);
        allocator.free(old_value);
    }
}

test "updateProperty: 非空文字列から空文字列への更新" {
    const allocator = std.testing.allocator;
    const inspector = try Inspector.init(allocator, .{ .port = 0 });
    defer inspector.deinit();

    const eid = try inspector.register(.{
        .name = "test_elem",
        .properties = &.{.{ .key = "tag", .value = "important" }},
    });

    try inspector.updateProperty(eid, "tag", "");

    inspector.mutex.lock();
    defer inspector.mutex.unlock();
    const elem = inspector.elements.items[eid];
    for (elem.properties) |prop| {
        if (std.mem.eql(u8, prop.key, "tag")) {
            try std.testing.expectEqualStrings("", prop.value);
            return;
        }
    }
    return error.TestUnexpectedResult;
}

test "fmtElementJson: バッファ末端で閉じ括弧がオーバーフローしない" {
    const elem = RegisteredElement{
        .role = .button,
        .name = "a",
        .bounds = .{},
        .text = "",
        .active = true,
        .properties = &.{},
    };

    // 十分なバッファで正常な出力サイズを測定
    var large_buf: [4096]u8 = undefined;
    const full_len = try Inspector.fmtElementJson(&large_buf, 0, elem);

    // 閉じ括弧の1バイト分足りないバッファ → MessageTooLong を返すべき (パニックではなく)
    const result = Inspector.fmtElementJson(large_buf[0 .. full_len - 1], 0, elem);
    try std.testing.expectError(error.MessageTooLong, result);
}

test "fmtElementJson: バッファがゼロの場合にパニックしない" {
    const elem = RegisteredElement{
        .role = .button,
        .name = "test",
        .bounds = .{},
        .text = "",
        .active = true,
        .properties = &.{},
    };

    var empty_buf: [0]u8 = undefined;
    const result = Inspector.fmtElementJson(&empty_buf, 0, elem);
    try std.testing.expectError(error.MessageTooLong, result);
}

const std = @import("std");
const c = @import("bindings.zig");
const errors = @import("errors.zig");
const cf = @import("cf.zig");

pub const Element = struct {
    ref: c.AXUIElementRef,

    /// PID からアプリケーションの AXUIElement を作成する。
    pub fn fromPid(pid: c_int) !Element {
        const ref = c.AXUIElementCreateApplication(pid) orelse return error.InvalidUIElement;
        return .{ .ref = ref };
    }

    /// CFRelease で参照を解放する。
    pub fn deinit(self: Element) void {
        cf.release(self.ref);
    }

    /// 指定した属性名の値を取得する (CF "Copy" ルール: 呼び出し側で release が必要)。
    fn copyAttributeValue(self: Element, attribute: [*:0]const u8) !c.CFTypeRef {
        const attr_str = cf.createString(attribute) orelse return error.Failure;
        defer cf.release(attr_str);

        var value: ?c.CFTypeRef = null;
        try errors.check(c.AXUIElementCopyAttributeValue(self.ref, attr_str, &value));
        return value orelse error.NoValue;
    }

    /// AXRole 属性を取得する (例: "AXWindow", "AXButton")。
    pub fn getRole(self: Element, allocator: std.mem.Allocator) ![]const u8 {
        const value = try self.copyAttributeValue("AXRole");
        defer cf.release(value);
        return cf.cfStringToSlice(allocator, @ptrCast(value));
    }

    /// AXTitle 属性を取得する (例: "Calculator", "OK")。
    pub fn getTitle(self: Element, allocator: std.mem.Allocator) ![]const u8 {
        const value = try self.copyAttributeValue("AXTitle");
        defer cf.release(value);
        return cf.cfStringToSlice(allocator, @ptrCast(value));
    }

    /// AXDescription 属性を取得する (例: "clear", "five")。
    pub fn getDescription(self: Element, allocator: std.mem.Allocator) ![]const u8 {
        const value = try self.copyAttributeValue("AXDescription");
        defer cf.release(value);
        return cf.cfStringToSlice(allocator, @ptrCast(value));
    }

    /// AXValue 属性を取得する。CFString, CFBoolean, CFNumber を文字列に変換して返す。
    pub fn getValue(self: Element, allocator: std.mem.Allocator) ![]const u8 {
        const value = try self.copyAttributeValue("AXValue");
        defer cf.release(value);

        const type_id = c.CFGetTypeID(value);

        // CFString
        if (type_id == c.CFStringGetTypeID()) {
            return cf.cfStringToSlice(allocator, @ptrCast(value));
        }

        // CFBoolean
        if (type_id == c.CFBooleanGetTypeID()) {
            const b = c.CFBooleanGetValue(@ptrCast(value));
            return allocator.dupe(u8, if (b) "1" else "0");
        }

        // CFNumber
        if (type_id == c.CFNumberGetTypeID()) {
            var int_val: i64 = 0;
            if (c.CFNumberGetValue(@ptrCast(value), c.kCFNumberSInt64Type, @ptrCast(&int_val))) {
                return std.fmt.allocPrint(allocator, "{d}", .{int_val});
            }
        }

        return error.Failure;
    }

    /// AXPosition 属性を取得する (スクリーン座標)。
    pub fn getPosition(self: Element) !c.CGPoint {
        const value = try self.copyAttributeValue("AXPosition");
        defer cf.release(value);
        var point: c.CGPoint = undefined;
        if (c.AXValueGetValue(value, c.kAXValueTypeCGPoint, @ptrCast(&point)) == 0)
            return error.Failure;
        return point;
    }

    /// AXSize 属性を取得する。
    pub fn getSize(self: Element) !c.CGSize {
        const value = try self.copyAttributeValue("AXSize");
        defer cf.release(value);
        var size: c.CGSize = undefined;
        if (c.AXValueGetValue(value, c.kAXValueTypeCGSize, @ptrCast(&size)) == 0)
            return error.Failure;
        return size;
    }

    /// Private API でウィンドウ ID を取得する。
    pub fn getWindowId(self: Element) !c.CGWindowID {
        var wid: c.CGWindowID = 0;
        try errors.check(c._AXUIElementGetWindow(self.ref, &wid));
        return wid;
    }

    /// 指定したアクションを実行する (例: "AXPress", "AXRaise")。
    pub fn performAction(self: Element, action: [*:0]const u8) !void {
        const action_str = cf.createString(action) orelse return error.Failure;
        defer cf.release(action_str);
        try errors.check(c.AXUIElementPerformAction(self.ref, action_str));
    }

    /// 指定した属性に値を設定する (例: "AXFocused" に kCFBooleanTrue)。
    pub fn setAttributeValue(self: Element, attribute: [*:0]const u8, value: c.CFTypeRef) !void {
        const attr_str = cf.createString(attribute) orelse return error.Failure;
        defer cf.release(attr_str);
        try errors.check(c.AXUIElementSetAttributeValue(self.ref, attr_str, value));
    }

    /// この要素がサポートするアクション名の一覧を取得する。
    pub fn getActionNames(self: Element, allocator: std.mem.Allocator) ![][]const u8 {
        var names_ref: ?c.CFArrayRef = null;
        try errors.check(c.AXUIElementCopyActionNames(self.ref, &names_ref));
        const arr = names_ref orelse return error.NoValue;
        defer cf.release(arr);

        const count: usize = @intCast(c.CFArrayGetCount(arr));
        var result = try allocator.alloc([]const u8, count);
        errdefer {
            for (result) |s| allocator.free(s);
            allocator.free(result);
        }

        for (0..count) |i| {
            const val = c.CFArrayGetValueAtIndex(arr, @intCast(i));
            result[i] = try cf.cfStringToSlice(allocator, @ptrCast(val));
        }
        return result;
    }

    /// この要素がサポートする属性名の一覧を取得する。
    pub fn getAttributeNames(self: Element, allocator: std.mem.Allocator) ![][]const u8 {
        var names_ref: ?c.CFArrayRef = null;
        try errors.check(c.AXUIElementCopyAttributeNames(self.ref, &names_ref));
        const arr = names_ref orelse return error.NoValue;
        defer cf.release(arr);

        const count: usize = @intCast(c.CFArrayGetCount(arr));
        var result = try allocator.alloc([]const u8, count);
        errdefer {
            for (result) |s| allocator.free(s);
            allocator.free(result);
        }

        for (0..count) |i| {
            const val = c.CFArrayGetValueAtIndex(arr, @intCast(i));
            result[i] = try cf.cfStringToSlice(allocator, @ptrCast(val));
        }
        return result;
    }

    /// 指定した属性が設定可能かどうかを返す。
    pub fn isAttributeSettable(self: Element, attribute: [*:0]const u8) !bool {
        const attr_str = cf.createString(attribute) orelse return error.Failure;
        defer cf.release(attr_str);
        var settable: c.Boolean = 0;
        try errors.check(c.AXUIElementIsAttributeSettable(self.ref, attr_str, &settable));
        return settable != 0;
    }

    /// AXEnabled 属性を取得する (ボタン等が有効かどうか)。
    pub fn isEnabled(self: Element) !bool {
        return self.getBoolAttribute("AXEnabled");
    }

    /// AXFocused 属性を取得する。
    pub fn isFocused(self: Element) !bool {
        return self.getBoolAttribute("AXFocused");
    }

    /// 要素が画面上で可視かどうかを推定する。
    /// AXPosition + AXSize が取得可能でサイズが正なら可視と判定。
    pub fn isVisible(self: Element) bool {
        const size = self.getSize() catch return false;
        return size.width > 0 and size.height > 0;
    }

    /// CFBoolean 型の属性を bool として取得する。
    fn getBoolAttribute(self: Element, attribute: [*:0]const u8) !bool {
        const value = try self.copyAttributeValue(attribute);
        defer cf.release(value);
        if (c.CFGetTypeID(value) == c.CFBooleanGetTypeID()) {
            return c.CFBooleanGetValue(@ptrCast(value));
        }
        return false;
    }

    /// AXChildren 属性を取得し、子要素の配列として返す。
    /// 返された各 Element は呼び出し側で deinit する必要がある。
    /// 配列自体も allocator.free する必要がある。
    pub fn getChildren(self: Element, allocator: std.mem.Allocator) ![]Element {
        const value = try self.copyAttributeValue("AXChildren");
        defer cf.release(value);

        const array: c.CFArrayRef = @ptrCast(value);
        const count: usize = @intCast(c.CFArrayGetCount(array));

        var children = try allocator.alloc(Element, count);
        errdefer allocator.free(children);

        for (0..count) |i| {
            const child_ref = c.CFArrayGetValueAtIndex(array, @intCast(i));
            // CFArrayGetValueAtIndex は非保持参照を返すので CFRetain する
            cf.retain(child_ref);
            children[i] = .{ .ref = @ptrCast(child_ref) };
        }

        return children;
    }
};

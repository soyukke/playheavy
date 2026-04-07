// キーボードイベント送信
//
// CGEventCreateKeyboardEvent + CGEventPost でキーボードイベントを送信する。
// mouse.zig と同じパターン。
// - press / pressKey: 単一キー＋修飾キーの押下
// - hotkey: "Cmd+Shift+a" 形式の複合キー文字列をパースして送信
// - typeText: 文字列を1文字ずつ送信

const std = @import("std");
const c = @import("ax/bindings.zig");
const cf = @import("ax/cf.zig");

pub const KeyboardError = error{
    EventCreationFailed,
    UnknownKey,
};

/// 修飾キーフラグ。
pub const Modifiers = struct {
    shift: bool = false,
    control: bool = false,
    alt: bool = false,
    command: bool = false,

    pub fn toFlags(self: Modifiers) c.CGEventFlags {
        var flags: c.CGEventFlags = 0;
        if (self.shift) flags |= c.kCGEventFlagMaskShift;
        if (self.control) flags |= c.kCGEventFlagMaskControl;
        if (self.alt) flags |= c.kCGEventFlagMaskAlternate;
        if (self.command) flags |= c.kCGEventFlagMaskCommand;
        return flags;
    }

    pub fn none() Modifiers {
        return .{};
    }
};

/// 単一キーの押下・解放 (keyDown + keyUp)。修飾キー付き。
pub fn press(keycode: u16, modifiers: Modifiers) KeyboardError!void {
    const flags = modifiers.toFlags();

    const down = c.CGEventCreateKeyboardEvent(null, keycode, true) orelse return error.EventCreationFailed;
    defer cf.release(down);

    const up = c.CGEventCreateKeyboardEvent(null, keycode, false) orelse return error.EventCreationFailed;
    defer cf.release(up);

    if (flags != 0) {
        c.CGEventSetFlags(down, flags);
        c.CGEventSetFlags(up, flags);
    }

    c.CGEventPost(c.kCGHIDEventTap, down);
    c.CGEventPost(c.kCGHIDEventTap, up);
}

/// キー名文字列で押す。例: "Return", "Tab", "a", "Space"。
pub fn pressKey(name: []const u8, modifiers: Modifiers) KeyboardError!void {
    const keycode = keyNameToCode(name) orelse return error.UnknownKey;
    try press(keycode, modifiers);
}

/// 複合キー文字列をパースして1回で送信する。
/// 例: "Cmd+Shift+a", "Ctrl+Alt+Delete", "Cmd+c"。
/// "+" 区切りで修飾キー (Cmd/Ctrl/Alt/Shift) とキー名を指定する。
/// 最後のトークンがキー名、それ以外が修飾キーとして解釈される。
pub fn hotkey(combo: []const u8) KeyboardError!void {
    var modifiers = Modifiers{};
    var key_name: ?[]const u8 = null;

    var iter = TokenIterator{ .data = combo };
    var last: ?[]const u8 = null;
    while (iter.next()) |token| {
        // 前回のトークンを修飾キーとして処理
        if (last) |prev| {
            if (!applyModifier(&modifiers, prev)) {
                // 修飾キーでないトークンが途中にある → 不正
                return error.UnknownKey;
            }
        }
        last = token;
    }
    key_name = last;

    const name = key_name orelse return error.UnknownKey;
    try pressKey(name, modifiers);
}

/// "+" 区切りのトークンイテレータ。
const TokenIterator = struct {
    data: []const u8,
    pos: usize = 0,

    fn next(self: *TokenIterator) ?[]const u8 {
        if (self.pos >= self.data.len) return null;
        const start = self.pos;
        while (self.pos < self.data.len and self.data[self.pos] != '+') {
            self.pos += 1;
        }
        const token = self.data[start..self.pos];
        if (self.pos < self.data.len) self.pos += 1; // '+' をスキップ
        if (token.len == 0) return self.next(); // 空トークンをスキップ
        return token;
    }
};

/// 修飾キー名を Modifiers に適用する。修飾キーでなければ false。
fn applyModifier(modifiers: *Modifiers, name: []const u8) bool {
    if (std.ascii.eqlIgnoreCase(name, "Cmd") or std.ascii.eqlIgnoreCase(name, "Command")) {
        modifiers.command = true;
        return true;
    }
    if (std.ascii.eqlIgnoreCase(name, "Ctrl") or std.ascii.eqlIgnoreCase(name, "Control")) {
        modifiers.control = true;
        return true;
    }
    if (std.ascii.eqlIgnoreCase(name, "Alt") or std.ascii.eqlIgnoreCase(name, "Option")) {
        modifiers.alt = true;
        return true;
    }
    if (std.ascii.eqlIgnoreCase(name, "Shift")) {
        modifiers.shift = true;
        return true;
    }
    return false;
}

/// 文字列を1文字ずつキーイベントとして送信する。
/// CGEventKeyboardSetUnicodeString で文字を設定する方式。
pub fn typeText(text: []const u8) KeyboardError!void {
    var i: usize = 0;
    while (i < text.len) {
        const cp_len = std.unicode.utf8ByteSequenceLength(text[i]) catch 1;
        const end = @min(i + cp_len, text.len);
        const codepoint = std.unicode.utf8Decode(text[i..end]) catch {
            i = end;
            continue;
        };

        // UTF-32 → UTF-16 変換
        var utf16_buf: [2]u16 = undefined;
        const utf16_len: c_ulong = if (codepoint <= 0xFFFF) blk: {
            utf16_buf[0] = @intCast(codepoint);
            break :blk 1;
        } else blk: {
            const cp = codepoint - 0x10000;
            utf16_buf[0] = @intCast(0xD800 + (cp >> 10));
            utf16_buf[1] = @intCast(0xDC00 + (cp & 0x3FF));
            break :blk 2;
        };

        const down = c.CGEventCreateKeyboardEvent(null, 0, true) orelse return error.EventCreationFailed;
        defer cf.release(down);

        const up = c.CGEventCreateKeyboardEvent(null, 0, false) orelse return error.EventCreationFailed;
        defer cf.release(up);

        c.CGEventKeyboardSetUnicodeString(down, utf16_len, &utf16_buf);
        c.CGEventKeyboardSetUnicodeString(up, utf16_len, &utf16_buf);

        c.CGEventPost(c.kCGHIDEventTap, down);
        c.CGEventPost(c.kCGHIDEventTap, up);

        i = end;
    }
}

/// キー名文字列 → macOS 仮想キーコード変換。
pub fn keyNameToCode(name: []const u8) ?u16 {
    // 1文字のアルファベット/数字
    if (name.len == 1) {
        return charToKeyCode(name[0]);
    }

    // 特殊キー名 (大文字小文字無視)
    const keys = .{
        .{ "Return", 0x24 },        .{ "Enter", 0x24 },
        .{ "Tab", 0x30 },           .{ "Space", 0x31 },
        .{ "Delete", 0x33 },        .{ "Backspace", 0x33 },
        .{ "Escape", 0x35 },        .{ "Esc", 0x35 },
        .{ "ForwardDelete", 0x75 }, .{ "Left", 0x7B },
        .{ "Right", 0x7C },         .{ "Down", 0x7D },
        .{ "Up", 0x7E },            .{ "Home", 0x73 },
        .{ "End", 0x77 },           .{ "PageUp", 0x74 },
        .{ "PageDown", 0x79 },      .{ "F1", 0x7A },
        .{ "F2", 0x78 },            .{ "F3", 0x63 },
        .{ "F4", 0x76 },            .{ "F5", 0x60 },
        .{ "F6", 0x61 },            .{ "F7", 0x62 },
        .{ "F8", 0x64 },            .{ "F9", 0x65 },
        .{ "F10", 0x6D },           .{ "F11", 0x67 },
        .{ "F12", 0x6F },
    };

    inline for (keys) |entry| {
        if (std.ascii.eqlIgnoreCase(name, entry[0])) {
            return entry[1];
        }
    }

    return null;
}

/// ASCII 文字 → macOS 仮想キーコード変換。
fn charToKeyCode(ch: u8) ?u16 {
    return switch (ch) {
        'a', 'A' => 0x00,
        's', 'S' => 0x01,
        'd', 'D' => 0x02,
        'f', 'F' => 0x03,
        'h', 'H' => 0x04,
        'g', 'G' => 0x05,
        'z', 'Z' => 0x06,
        'x', 'X' => 0x07,
        'c', 'C' => 0x08,
        'v', 'V' => 0x09,
        'b', 'B' => 0x0B,
        'q', 'Q' => 0x0C,
        'w', 'W' => 0x0D,
        'e', 'E' => 0x0E,
        'r', 'R' => 0x0F,
        'y', 'Y' => 0x10,
        't', 'T' => 0x11,
        'o', 'O' => 0x1F,
        'u', 'U' => 0x20,
        'i', 'I' => 0x22,
        'p', 'P' => 0x23,
        'l', 'L' => 0x25,
        'j', 'J' => 0x26,
        'k', 'K' => 0x28,
        'n', 'N' => 0x2D,
        'm', 'M' => 0x2E,
        '1' => 0x12,
        '2' => 0x13,
        '3' => 0x14,
        '4' => 0x15,
        '5' => 0x17,
        '6' => 0x16,
        '7' => 0x1A,
        '8' => 0x1C,
        '9' => 0x19,
        '0' => 0x1D,
        ' ' => 0x31,
        '-' => 0x1B,
        '=' => 0x18,
        '[' => 0x21,
        ']' => 0x1E,
        '\\' => 0x2A,
        ';' => 0x29,
        '\'' => 0x27,
        ',' => 0x2B,
        '.' => 0x2F,
        '/' => 0x2C,
        '`' => 0x32,
        else => null,
    };
}

// --- テスト ---

test "keyNameToCode: 特殊キー" {
    try std.testing.expectEqual(@as(?u16, 0x24), keyNameToCode("Return"));
    try std.testing.expectEqual(@as(?u16, 0x24), keyNameToCode("Enter"));
    try std.testing.expectEqual(@as(?u16, 0x30), keyNameToCode("Tab"));
    try std.testing.expectEqual(@as(?u16, 0x31), keyNameToCode("Space"));
    try std.testing.expectEqual(@as(?u16, 0x35), keyNameToCode("Escape"));
    try std.testing.expectEqual(@as(?u16, 0x7B), keyNameToCode("Left"));
}

test "keyNameToCode: アルファベット" {
    try std.testing.expectEqual(@as(?u16, 0x00), keyNameToCode("a"));
    try std.testing.expectEqual(@as(?u16, 0x06), keyNameToCode("z"));
}

test "keyNameToCode: 不明キー" {
    try std.testing.expect(keyNameToCode("Unknown") == null);
}

test "charToKeyCode: 数字" {
    try std.testing.expectEqual(@as(?u16, 0x1D), charToKeyCode('0'));
    try std.testing.expectEqual(@as(?u16, 0x12), charToKeyCode('1'));
}

test "hotkey: パース — Cmd+Shift+a" {
    // hotkey は CGEvent を使うので実際にはキーイベントが送信されるが、
    // ここではパースロジックのみ検証 (TokenIterator + applyModifier)。
    var modifiers = Modifiers{};
    var iter = TokenIterator{ .data = "Cmd+Shift+a" };
    var last: ?[]const u8 = null;
    while (iter.next()) |token| {
        if (last) |prev| {
            try std.testing.expect(applyModifier(&modifiers, prev));
        }
        last = token;
    }
    try std.testing.expect(modifiers.command);
    try std.testing.expect(modifiers.shift);
    try std.testing.expect(!modifiers.control);
    try std.testing.expect(!modifiers.alt);
    try std.testing.expectEqualStrings("a", last.?);
}

test "hotkey: パース — Ctrl+Alt+Delete" {
    var modifiers = Modifiers{};
    var iter = TokenIterator{ .data = "Ctrl+Alt+Delete" };
    var last: ?[]const u8 = null;
    while (iter.next()) |token| {
        if (last) |prev| {
            try std.testing.expect(applyModifier(&modifiers, prev));
        }
        last = token;
    }
    try std.testing.expect(modifiers.control);
    try std.testing.expect(modifiers.alt);
    try std.testing.expect(!modifiers.command);
    try std.testing.expect(!modifiers.shift);
    try std.testing.expectEqualStrings("Delete", last.?);
}

test "hotkey: 修飾キーなし — 単独キー名" {
    var modifiers = Modifiers{};
    var iter = TokenIterator{ .data = "Return" };
    var last: ?[]const u8 = null;
    while (iter.next()) |token| {
        if (last) |prev| {
            try std.testing.expect(applyModifier(&modifiers, prev));
        }
        last = token;
    }
    try std.testing.expect(!modifiers.command);
    try std.testing.expect(!modifiers.shift);
    try std.testing.expect(!modifiers.control);
    try std.testing.expect(!modifiers.alt);
    try std.testing.expectEqualStrings("Return", last.?);
}

test "Modifiers: フラグ変換" {
    const m = Modifiers{ .command = true, .shift = true };
    const flags = m.toFlags();
    try std.testing.expect(flags & c.kCGEventFlagMaskCommand != 0);
    try std.testing.expect(flags & c.kCGEventFlagMaskShift != 0);
    try std.testing.expect(flags & c.kCGEventFlagMaskControl == 0);
}

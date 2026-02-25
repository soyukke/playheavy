// Codegen ネイティブウィンドウ — macOS AppKit による リアルタイムコード表示
//
// NSApplication + NSWindow + NSTextView を ObjC ランタイム経由で制御し、
// CGEventTap コールバックから生成されたコードをリアルタイム表示する。
// NSApp.run() が CFRunLoop を内包するため、イベントタップと共存可能。

const objc = @import("ax/objc.zig");

const msgSend = objc.objc_msgSend;

// objc_msgSend の型キャスト用ヘルパー
fn send(comptime ReturnType: type, target: anytype, sel: *objc.Sel) ReturnType {
    const Fn = *const fn (@TypeOf(target), *objc.Sel) callconv(.c) ReturnType;
    const func: Fn = @ptrCast(&msgSend);
    return func(target, sel);
}

fn send1(comptime ReturnType: type, target: anytype, sel: *objc.Sel, arg1: anytype) ReturnType {
    const Fn = *const fn (@TypeOf(target), *objc.Sel, @TypeOf(arg1)) callconv(.c) ReturnType;
    const func: Fn = @ptrCast(&msgSend);
    return func(target, sel, arg1);
}

fn send2(comptime ReturnType: type, target: anytype, sel: *objc.Sel, arg1: anytype, arg2: anytype) ReturnType {
    const Fn = *const fn (@TypeOf(target), *objc.Sel, @TypeOf(arg1), @TypeOf(arg2)) callconv(.c) ReturnType;
    const func: Fn = @ptrCast(&msgSend);
    return func(target, sel, arg1, arg2);
}

fn send4(comptime ReturnType: type, target: anytype, sel: *objc.Sel, arg1: anytype, arg2: anytype, arg3: anytype, arg4: anytype) ReturnType {
    const Fn = *const fn (@TypeOf(target), *objc.Sel, @TypeOf(arg1), @TypeOf(arg2), @TypeOf(arg3), @TypeOf(arg4)) callconv(.c) ReturnType;
    const func: Fn = @ptrCast(&msgSend);
    return func(target, sel, arg1, arg2, arg3, arg4);
}

// NSPoint / NSRect (CGPoint / CGRect と同じレイアウト)
const NSPoint = extern struct { x: f64, y: f64 };
const NSRect = extern struct {
    origin: NSPoint,
    size: extern struct { width: f64, height: f64 },
};

pub const CodegenWindow = struct {
    app: objc.id,
    window: objc.id,
    text_view: objc.id,
    scroll_view: objc.id,

    pub fn init() ?CodegenWindow {
        // NSApplication sharedApplication
        const app_cls = objc.objc_getClass("NSApplication") orelse return null;
        const app = send(objc.id, app_cls, objc.sel_registerName("sharedApplication")) orelse return null;

        // setActivationPolicy: NSApplicationActivationPolicyAccessory (1)
        _ = send1(bool, app, objc.sel_registerName("setActivationPolicy:"), @as(i64, 1));

        // NSWindow alloc + initWithContentRect:styleMask:backing:defer:
        const win_cls = objc.objc_getClass("NSWindow") orelse return null;
        const win_raw = send(objc.id, win_cls, objc.sel_registerName("alloc")) orelse return null;

        const frame = NSRect{
            .origin = .{ .x = 100.0, .y = 100.0 },
            .size = .{ .width = 400.0, .height = 600.0 },
        };
        // styleMask: titled(1) | closable(2) | resizable(8) | miniaturizable(4) = 15
        // backing: NSBackingStoreBuffered = 2
        const sel_initWindow = objc.sel_registerName("initWithContentRect:styleMask:backing:defer:");
        const initWindowFn: *const fn (objc.id, *objc.Sel, NSRect, u64, u64, bool) callconv(.c) objc.id = @ptrCast(&msgSend);
        const window = initWindowFn(win_raw, sel_initWindow, frame, 15, 2, false) orelse return null;

        // setTitle: "playheavy codegen"
        const nsstring_cls = objc.objc_getClass("NSString") orelse return null;
        const title_str = send1(objc.id, nsstring_cls, objc.sel_registerName("stringWithUTF8String:"), @as([*:0]const u8, "playheavy codegen"));
        send1(void, window, objc.sel_registerName("setTitle:"), title_str);

        // setLevel: NSFloatingWindowLevel (3)
        send1(void, window, objc.sel_registerName("setLevel:"), @as(i64, 3));

        // NSScrollView alloc init
        const scrollview_cls = objc.objc_getClass("NSScrollView") orelse return null;
        const sv_raw = send(objc.id, scrollview_cls, objc.sel_registerName("alloc")) orelse return null;
        const scroll_view = send(objc.id, sv_raw, objc.sel_registerName("init")) orelse return null;

        // スクロールビュー設定
        send1(void, scroll_view, objc.sel_registerName("setHasVerticalScroller:"), true);
        send1(void, scroll_view, objc.sel_registerName("setHasHorizontalScroller:"), false);
        send1(void, scroll_view, objc.sel_registerName("setAutohidesScrollers:"), true);

        // NSTextView alloc initWithFrame:
        const textview_cls = objc.objc_getClass("NSTextView") orelse return null;
        const tv_raw = send(objc.id, textview_cls, objc.sel_registerName("alloc")) orelse return null;
        const tv_frame = NSRect{
            .origin = .{ .x = 0.0, .y = 0.0 },
            .size = .{ .width = 400.0, .height = 600.0 },
        };
        const sel_initWithFrame = objc.sel_registerName("initWithFrame:");
        const initFrameFn: *const fn (objc.id, *objc.Sel, NSRect) callconv(.c) objc.id = @ptrCast(&msgSend);
        const text_view = initFrameFn(tv_raw, sel_initWithFrame, tv_frame) orelse return null;

        // editable = NO
        send1(void, text_view, objc.sel_registerName("setEditable:"), false);

        // ダーク背景色: NSColor colorWithRed:green:blue:alpha:
        const color_cls = objc.objc_getClass("NSColor") orelse return null;
        const sel_colorRGBA = objc.sel_registerName("colorWithRed:green:blue:alpha:");
        const colorFn: *const fn (*objc.Class, *objc.Sel, f64, f64, f64, f64) callconv(.c) objc.id = @ptrCast(&msgSend);
        const bg_color = colorFn(color_cls, sel_colorRGBA, 0.12, 0.12, 0.14, 1.0);
        send1(void, text_view, objc.sel_registerName("setBackgroundColor:"), bg_color);

        // テキスト色 (明るいグレー)
        const text_color = colorFn(color_cls, sel_colorRGBA, 0.85, 0.85, 0.80, 1.0);
        send1(void, text_view, objc.sel_registerName("setTextColor:"), text_color);

        // フォント: Menlo 12pt
        const font_cls = objc.objc_getClass("NSFont") orelse return null;
        const font_name = send1(objc.id, nsstring_cls, objc.sel_registerName("stringWithUTF8String:"), @as([*:0]const u8, "Menlo"));
        const sel_fontWithName = objc.sel_registerName("fontWithName:size:");
        const fontFn: *const fn (*objc.Class, *objc.Sel, objc.id, f64) callconv(.c) objc.id = @ptrCast(&msgSend);
        const font = fontFn(font_cls, sel_fontWithName, font_name, 12.0);
        if (font) |f| {
            send1(void, text_view, objc.sel_registerName("setFont:"), @as(objc.id, f));
        }

        // 自動リサイズ
        const sel_setAutoresizingMask = objc.sel_registerName("setAutoresizingMask:");
        // NSViewWidthSizable = 2
        send1(void, text_view, sel_setAutoresizingMask, @as(u64, 2));

        // テキストコンテナの幅をスクロールビューに追従
        const text_container = send(objc.id, text_view, objc.sel_registerName("textContainer"));
        if (text_container) |tc| {
            const sel_setWidthTracksTextView = objc.sel_registerName("setWidthTracksTextView:");
            send1(void, tc, sel_setWidthTracksTextView, true);
        }

        // setDocumentView: → setContentView:
        send1(void, scroll_view, objc.sel_registerName("setDocumentView:"), text_view);
        send1(void, window, objc.sel_registerName("setContentView:"), scroll_view);

        // WindowDelegate を動的生成 (windowWillClose: でフラグ設定)
        setupWindowDelegate(window);

        return .{
            .app = app,
            .window = window,
            .text_view = text_view,
            .scroll_view = scroll_view,
        };
    }

    /// テキストを追加する (メインスレッド上で呼ばれることを前提)
    pub fn appendText(self: *CodegenWindow, text: []const u8) void {
        const tv = self.text_view orelse return;

        // NSString を作成
        const nsstring_cls = objc.objc_getClass("NSString") orelse return;
        const sel_stringWithUTF8 = objc.sel_registerName("stringWithUTF8String:");

        // text を null 終端にする (スタック上)
        var buf: [1024]u8 = undefined;
        if (text.len >= buf.len) return;
        @memcpy(buf[0..text.len], text);
        buf[text.len] = 0;
        const ns_string = send1(objc.id, nsstring_cls, sel_stringWithUTF8, @as([*:0]const u8, buf[0..text.len :0])) orelse return;

        // textStorage
        const text_storage = send(objc.id, tv, objc.sel_registerName("textStorage")) orelse return;

        // NSAttributedString alloc initWithString:
        const attr_str_cls = objc.objc_getClass("NSAttributedString") orelse return;
        const attr_raw = send(objc.id, attr_str_cls, objc.sel_registerName("alloc")) orelse return;

        // 属性辞書を作成 (フォント + テキスト色)
        const dict = createTextAttributes() orelse {
            // 属性なしで作成
            const attr_str = send1(objc.id, attr_raw, objc.sel_registerName("initWithString:"), ns_string) orelse return;
            send(void, text_storage, objc.sel_registerName("beginEditing"));
            send1(void, text_storage, objc.sel_registerName("appendAttributedString:"), attr_str);
            send(void, text_storage, objc.sel_registerName("endEditing"));
            scrollToEnd(tv);
            return;
        };

        const sel_initWithStringAttributes = objc.sel_registerName("initWithString:attributes:");
        const attr_str = send2(objc.id, attr_raw, sel_initWithStringAttributes, ns_string, dict) orelse return;

        // beginEditing → append → endEditing
        send(void, text_storage, objc.sel_registerName("beginEditing"));
        send1(void, text_storage, objc.sel_registerName("appendAttributedString:"), attr_str);
        send(void, text_storage, objc.sel_registerName("endEditing"));

        // オートスクロール
        scrollToEnd(tv);
    }

    /// [NSApp run] — メインイベントループ開始
    pub fn run(self: *CodegenWindow) void {
        const window = self.window orelse return;
        // makeKeyAndOrderFront:
        send1(void, window, objc.sel_registerName("makeKeyAndOrderFront:"), @as(objc.id, null));

        const app = self.app orelse return;
        // [NSApp run]
        send(void, app, objc.sel_registerName("run"));
    }

    /// [NSApp stop:] + ダミーイベント投入でループ脱出
    pub fn stop(self: *CodegenWindow) void {
        const app = self.app orelse return;

        // [NSApp stop:nil]
        send1(void, app, objc.sel_registerName("stop:"), @as(objc.id, null));

        // ダミーイベント投入 — NSApp.stop は次のイベント処理後に効くため
        const nsevent_cls = objc.objc_getClass("NSEvent") orelse return;
        const sel_otherEvent = objc.sel_registerName("otherEventWithType:location:modifierFlags:timestamp:windowNumber:context:subtype:data1:data2:");
        const otherEventFn: *const fn (
            *objc.Class,
            *objc.Sel,
            u64, // type: NSEventTypeApplicationDefined = 15
            NSPoint, // location
            u64, // modifierFlags
            f64, // timestamp
            i64, // windowNumber
            objc.id, // context (nil)
            i16, // subtype
            i64, // data1
            i64, // data2
        ) callconv(.c) objc.id = @ptrCast(&msgSend);

        const dummy_event = otherEventFn(
            nsevent_cls,
            sel_otherEvent,
            15, // NSEventTypeApplicationDefined
            .{ .x = 0, .y = 0 },
            0,
            0.0,
            0,
            null,
            0,
            0,
            0,
        );
        if (dummy_event) |ev| {
            send2(void, app, objc.sel_registerName("postEvent:atStart:"), @as(objc.id, ev), true);
        }
    }

    pub fn deinit(self: *CodegenWindow) void {
        if (self.window) |w| {
            send1(void, w, objc.sel_registerName("close"), @as(objc.id, null));
        }
        self.* = .{
            .app = null,
            .window = null,
            .text_view = null,
            .scroll_view = null,
        };
    }
};

/// テキスト属性辞書を作成 (Menlo 12pt, 明るいグレー)
fn createTextAttributes() objc.id {
    const nsstring_cls = objc.objc_getClass("NSString") orelse return null;
    const dict_cls = objc.objc_getClass("NSDictionary") orelse return null;
    const color_cls = objc.objc_getClass("NSColor") orelse return null;
    const font_cls = objc.objc_getClass("NSFont") orelse return null;

    // フォント
    const font_name = send1(objc.id, nsstring_cls, objc.sel_registerName("stringWithUTF8String:"), @as([*:0]const u8, "Menlo"));
    const fontFn: *const fn (*objc.Class, *objc.Sel, objc.id, f64) callconv(.c) objc.id = @ptrCast(&msgSend);
    const font = fontFn(font_cls, objc.sel_registerName("fontWithName:size:"), font_name, 12.0) orelse return null;

    // テキスト色
    const colorFn: *const fn (*objc.Class, *objc.Sel, f64, f64, f64, f64) callconv(.c) objc.id = @ptrCast(&msgSend);
    const text_color = colorFn(color_cls, objc.sel_registerName("colorWithRed:green:blue:alpha:"), 0.85, 0.85, 0.80, 1.0) orelse return null;

    // NSForegroundColorAttributeName, NSFontAttributeName のキー
    const fg_key = send1(objc.id, nsstring_cls, objc.sel_registerName("stringWithUTF8String:"), @as([*:0]const u8, "NSColor"));
    const font_key = send1(objc.id, nsstring_cls, objc.sel_registerName("stringWithUTF8String:"), @as([*:0]const u8, "NSFont"));

    // NSDictionary dictionaryWithObjects:forKeys:count:
    const keys = [_]objc.id{ fg_key, font_key };
    const vals = [_]objc.id{ text_color, @as(objc.id, font) };
    const sel_dictWithObjsKeys = objc.sel_registerName("dictionaryWithObjects:forKeys:count:");
    const dictFn: *const fn (*objc.Class, *objc.Sel, [*]const objc.id, [*]const objc.id, usize) callconv(.c) objc.id = @ptrCast(&msgSend);
    return dictFn(dict_cls, sel_dictWithObjsKeys, @constCast(&vals), @constCast(&keys), 2);
}

/// テキストビューを末尾にスクロール
fn scrollToEnd(text_view: objc.id) void {
    const tv = text_view orelse return;
    // NSRange { location = length, length = 0 }
    const text_storage = send(objc.id, tv, objc.sel_registerName("textStorage")) orelse return;
    const length = send(u64, text_storage, objc.sel_registerName("length"));
    const NSRange = extern struct { location: u64, length: u64 };
    const range = NSRange{ .location = length, .length = 0 };
    const sel_scrollRange = objc.sel_registerName("scrollRangeToVisible:");
    const scrollFn: *const fn (objc.id, *objc.Sel, NSRange) callconv(.c) void = @ptrCast(&msgSend);
    scrollFn(tv, sel_scrollRange, range);
}

/// NSWindowDelegate を動的生成して window に設定
fn setupWindowDelegate(window: objc.id) void {
    const nsobject_cls = objc.objc_getClass("NSObject") orelse return;
    const delegate_cls = objc.objc_allocateClassPair(nsobject_cls, "PHCodegenWindowDelegate", 0) orelse return;

    // windowWillClose: メソッドを追加
    const sel_windowWillClose = objc.sel_registerName("windowWillClose:");
    _ = objc.class_addMethod(
        delegate_cls,
        sel_windowWillClose,
        @ptrCast(&windowWillCloseCallback),
        "v@:@", // void (id self, SEL _cmd, NSNotification*)
    );

    // NSWindowDelegate プロトコルを追加
    if (objc.objc_getProtocol("NSWindowDelegate")) |proto| {
        _ = objc.class_addProtocol(delegate_cls, proto);
    }

    objc.objc_registerClassPair(delegate_cls);

    // delegate インスタンスを作成して設定
    const delegate_raw = send(objc.id, @as(*objc.Class, delegate_cls), objc.sel_registerName("alloc"));
    const delegate = send(objc.id, delegate_raw, objc.sel_registerName("init"));
    if (delegate) |d| {
        send1(void, window, objc.sel_registerName("setDelegate:"), @as(objc.id, d));
    }
}

/// windowWillClose: コールバック — NSApp.stop でループを抜ける
fn windowWillCloseCallback(_: objc.id, _: *objc.Sel, _: objc.id) callconv(.c) void {
    const app_cls = objc.objc_getClass("NSApplication") orelse return;
    const app = send(objc.id, app_cls, objc.sel_registerName("sharedApplication")) orelse return;
    send1(void, app, objc.sel_registerName("stop:"), @as(objc.id, null));

    // ダミーイベント投入
    const nsevent_cls = objc.objc_getClass("NSEvent") orelse return;
    const sel_otherEvent = objc.sel_registerName("otherEventWithType:location:modifierFlags:timestamp:windowNumber:context:subtype:data1:data2:");
    const otherEventFn: *const fn (
        *objc.Class,
        *objc.Sel,
        u64,
        NSPoint,
        u64,
        f64,
        i64,
        objc.id,
        i16,
        i64,
        i64,
    ) callconv(.c) objc.id = @ptrCast(&msgSend);

    const dummy_event = otherEventFn(
        nsevent_cls,
        sel_otherEvent,
        15,
        .{ .x = 0, .y = 0 },
        0,
        0.0,
        0,
        null,
        0,
        0,
        0,
    );
    if (dummy_event) |ev| {
        send2(void, app, objc.sel_registerName("postEvent:atStart:"), @as(objc.id, ev), true);
    }
}

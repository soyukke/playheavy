// 座標ベースマウスイベント
//
// CGEventCreateMouseEvent + CGEventPost でスクリーン座標に直接
// マウスイベントを送信する。Accessibility API で UI 要素が
// 公開されないアプリ (ゲームエンジン製等) に対応するための機能。

const c = @import("ax/bindings.zig");
const cf = @import("ax/cf.zig");

pub const MouseError = error{
    EventCreationFailed,
};

/// 指定座標で左クリック (mouseDown + mouseUp)。
pub fn clickAt(x: f64, y: f64) MouseError!void {
    const point = c.CGPoint{ .x = x, .y = y };

    const down = c.CGEventCreateMouseEvent(
        null,
        c.kCGEventLeftMouseDown,
        point,
        c.kCGMouseButtonLeft,
    ) orelse return error.EventCreationFailed;
    defer cf.release(down);

    const up = c.CGEventCreateMouseEvent(
        null,
        c.kCGEventLeftMouseUp,
        point,
        c.kCGMouseButtonLeft,
    ) orelse return error.EventCreationFailed;
    defer cf.release(up);

    c.CGEventPost(c.kCGHIDEventTap, down);
    c.CGEventPost(c.kCGHIDEventTap, up);
}

/// 指定座標でダブルクリック。
/// 2回目のクリックに clickState=2 を設定することで OS にダブルクリックとして認識させる。
pub fn doubleClickAt(x: f64, y: f64) MouseError!void {
    const point = c.CGPoint{ .x = x, .y = y };

    // 1回目
    const down1 = c.CGEventCreateMouseEvent(
        null,
        c.kCGEventLeftMouseDown,
        point,
        c.kCGMouseButtonLeft,
    ) orelse return error.EventCreationFailed;
    defer cf.release(down1);

    const up1 = c.CGEventCreateMouseEvent(
        null,
        c.kCGEventLeftMouseUp,
        point,
        c.kCGMouseButtonLeft,
    ) orelse return error.EventCreationFailed;
    defer cf.release(up1);

    // 2回目 (clickState=2)
    const down2 = c.CGEventCreateMouseEvent(
        null,
        c.kCGEventLeftMouseDown,
        point,
        c.kCGMouseButtonLeft,
    ) orelse return error.EventCreationFailed;
    defer cf.release(down2);
    c.CGEventSetIntegerValueField(down2, c.kCGMouseEventClickState, 2);

    const up2 = c.CGEventCreateMouseEvent(
        null,
        c.kCGEventLeftMouseUp,
        point,
        c.kCGMouseButtonLeft,
    ) orelse return error.EventCreationFailed;
    defer cf.release(up2);
    c.CGEventSetIntegerValueField(up2, c.kCGMouseEventClickState, 2);

    c.CGEventPost(c.kCGHIDEventTap, down1);
    c.CGEventPost(c.kCGHIDEventTap, up1);
    c.CGEventPost(c.kCGHIDEventTap, down2);
    c.CGEventPost(c.kCGHIDEventTap, up2);
}

/// 指定座標で右クリック。
pub fn rightClickAt(x: f64, y: f64) MouseError!void {
    const point = c.CGPoint{ .x = x, .y = y };

    const down = c.CGEventCreateMouseEvent(
        null,
        c.kCGEventRightMouseDown,
        point,
        c.kCGMouseButtonRight,
    ) orelse return error.EventCreationFailed;
    defer cf.release(down);

    const up = c.CGEventCreateMouseEvent(
        null,
        c.kCGEventRightMouseUp,
        point,
        c.kCGMouseButtonRight,
    ) orelse return error.EventCreationFailed;
    defer cf.release(up);

    c.CGEventPost(c.kCGHIDEventTap, down);
    c.CGEventPost(c.kCGHIDEventTap, up);
}

/// マウスカーソルを指定座標に移動する。
pub fn moveTo(x: f64, y: f64) MouseError!void {
    const point = c.CGPoint{ .x = x, .y = y };

    const event = c.CGEventCreateMouseEvent(
        null,
        c.kCGEventMouseMoved,
        point,
        c.kCGMouseButtonLeft,
    ) orelse return error.EventCreationFailed;
    defer cf.release(event);

    c.CGEventPost(c.kCGHIDEventTap, event);
}

/// スクロールイベントを送信する。
/// deltaY > 0 は上方向 (コンテンツが下へスクロール)、deltaY < 0 は下方向。
/// deltaX > 0 は左方向、deltaX < 0 は右方向。
pub fn scroll(deltaX: i32, deltaY: i32) MouseError!void {
    const event = c.CGEventCreateScrollWheelEvent2(
        null,
        c.kCGScrollEventUnitPixel,
        2, // wheel_count: 2軸 (vertical + horizontal)
        deltaY,
        deltaX,
        0,
    ) orelse return error.EventCreationFailed;
    defer cf.release(event);

    c.CGEventPost(c.kCGHIDEventTap, event);
}

/// 指定座標にカーソルを移動してからスクロールする。
pub fn scrollAt(x: f64, y: f64, deltaX: i32, deltaY: i32) MouseError!void {
    try moveTo(x, y);
    try scroll(deltaX, deltaY);
}

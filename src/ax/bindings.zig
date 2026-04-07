// Manual macOS Accessibility API & CoreFoundation bindings for Zig.
// Using manual extern declarations instead of @cImport to avoid
// translate-c overhead and compatibility issues with large framework headers.

// --- Opaque CF/AX types ---

pub const CFString = opaque {};
pub const CFArray = opaque {};
pub const AXUIElement = opaque {};
pub const CFAllocator = opaque {};

// --- Pointer type aliases ---

pub const CFTypeRef = *const anyopaque;
pub const CFStringRef = *const CFString;
pub const CFArrayRef = *const CFArray;
pub const AXUIElementRef = *const AXUIElement;
pub const CFAllocatorRef = ?*const CFAllocator;

// --- Scalar types ---

pub const CFIndex = isize;
pub const AXError = i32;
pub const Boolean = u8;
pub const CFStringEncoding = u32;

// --- Constants ---

pub const kCFStringEncodingUTF8: CFStringEncoding = 0x08000100;
pub const kCFAllocatorDefault: CFAllocatorRef = null;

// --- AXError codes ---

pub const kAXErrorSuccess: AXError = 0;
pub const kAXErrorFailure: AXError = -25200;
pub const kAXErrorIllegalArgument: AXError = -25201;
pub const kAXErrorInvalidUIElement: AXError = -25202;
pub const kAXErrorInvalidUIElementObserver: AXError = -25203;
pub const kAXErrorCannotComplete: AXError = -25204;
pub const kAXErrorAttributeUnsupported: AXError = -25205;
pub const kAXErrorActionUnsupported: AXError = -25206;
pub const kAXErrorNotificationUnsupported: AXError = -25207;
pub const kAXErrorNotImplemented: AXError = -25208;
pub const kAXErrorNotificationAlreadyRegistered: AXError = -25209;
pub const kAXErrorNotificationNotRegistered: AXError = -25210;
pub const kAXErrorAPIDisabled: AXError = -25211;
pub const kAXErrorNoValue: AXError = -25212;
pub const kAXErrorParameterizedAttributeUnsupported: AXError = -25213;
pub const kAXErrorNotEnoughPrecision: AXError = -25214;

// --- Accessibility functions ---

pub extern fn AXUIElementCreateApplication(pid: c_int) ?AXUIElementRef;
pub extern fn AXUIElementCopyAttributeValue(
    element: AXUIElementRef,
    attribute: CFStringRef,
    value: *?CFTypeRef,
) AXError;
pub extern fn AXIsProcessTrusted() Boolean;

// --- CoreFoundation functions ---

pub extern fn CFRelease(cf: CFTypeRef) void;
pub extern fn CFRetain(cf: CFTypeRef) CFTypeRef;
pub extern fn CFStringCreateWithCString(
    alloc: CFAllocatorRef,
    cStr: [*:0]const u8,
    encoding: CFStringEncoding,
) ?CFStringRef;
pub extern fn CFStringGetLength(theString: CFStringRef) CFIndex;
pub extern fn CFStringGetMaximumSizeForEncoding(
    length: CFIndex,
    encoding: CFStringEncoding,
) CFIndex;
pub extern fn CFStringGetCString(
    theString: CFStringRef,
    buffer: [*]u8,
    bufferSize: CFIndex,
    encoding: CFStringEncoding,
) Boolean;
pub extern fn CFArrayGetCount(theArray: CFArrayRef) CFIndex;
pub extern fn CFArrayGetValueAtIndex(theArray: CFArrayRef, idx: CFIndex) CFTypeRef;

// --- CoreGraphics 型 ---

pub const CGFloat = f64;
pub const CGPoint = extern struct { x: CGFloat, y: CGFloat };
pub const CGSize = extern struct { width: CGFloat, height: CGFloat };
pub const CGRect = extern struct { origin: CGPoint, size: CGSize };
pub const CGWindowID = u32;
pub const CGImage = opaque {};
pub const CGImageRef = *CGImage;

// --- CGWindowList ---

pub const kCGWindowListOptionIncludingWindow: u32 = (1 << 3);
pub const kCGWindowImageBoundsIgnoreFraming: u32 = (1 << 0);
pub const kCGWindowImageNominalResolution: u32 = (1 << 1);

pub extern fn CGWindowListCreateImage(
    screenBounds: CGRect,
    listOption: u32,
    windowID: CGWindowID,
    imageOption: u32,
) ?CGImageRef;
pub extern fn CGImageRelease(image: CGImageRef) void;

// --- CGWindowList (PID → WindowID 検索用) ---

pub const kCGWindowListOptionOnScreenOnly: u32 = (1 << 0);
pub const kCGWindowListExcludeDesktopElements: u32 = (1 << 4);
pub const kCGNullWindowID: CGWindowID = 0;

pub extern fn CGWindowListCopyWindowInfo(
    option: u32,
    relativeToWindow: CGWindowID,
) ?CFArrayRef;

// kCGWindowOwnerPID / kCGWindowNumber — CFString 定数
pub extern const kCGWindowOwnerPID: CFStringRef;
pub extern const kCGWindowNumber: CFStringRef;
pub extern const kCGWindowLayer: CFStringRef;

// --- AXValue (位置・サイズ取得用) ---

pub const AXValueType = c_int;
pub const kAXValueTypeCGPoint: AXValueType = 1;
pub const kAXValueTypeCGSize: AXValueType = 2;

pub extern fn AXValueGetValue(
    value: CFTypeRef,
    theType: AXValueType,
    valuePtr: *anyopaque,
) Boolean;

// --- Private API: Window ID 取得 ---

pub extern fn _AXUIElementGetWindow(
    element: AXUIElementRef,
    wid: *CGWindowID,
) AXError;

// --- Screen Recording 権限チェック (macOS 11.0+) ---

pub extern fn CGPreflightScreenCaptureAccess() bool;
pub extern fn CGRequestScreenCaptureAccess() bool;

// --- アクション・属性操作 ---

pub extern fn AXUIElementPerformAction(element: AXUIElementRef, action: CFStringRef) AXError;
pub extern fn AXUIElementSetAttributeValue(element: AXUIElementRef, attribute: CFStringRef, value: CFTypeRef) AXError;
pub extern fn AXUIElementCopyActionNames(element: AXUIElementRef, names: *?CFArrayRef) AXError;
pub extern fn AXUIElementCopyAttributeNames(element: AXUIElementRef, names: *?CFArrayRef) AXError;
pub extern fn AXUIElementIsAttributeSettable(element: AXUIElementRef, attribute: CFStringRef, settable: *Boolean) AXError;

// --- CFBoolean (AXFocused 等の設定用) ---

pub const CFBoolean = opaque {};
pub const CFBooleanRef = *const CFBoolean;
pub extern var kCFBooleanTrue: CFBooleanRef;
pub extern var kCFBooleanFalse: CFBooleanRef;

// --- ImageIO (CGImage → PNG) ---

pub const CGImageDestination = opaque {};
pub const CGImageDestinationRef = *CGImageDestination;
pub const CFData = opaque {};
pub const CFMutableDataRef = *CFData;

pub extern fn CFDataCreateMutable(
    allocator: CFAllocatorRef,
    capacity: CFIndex,
) ?CFMutableDataRef;
pub extern fn CFDataGetBytePtr(theData: *const CFData) [*]const u8;
pub extern fn CFDataGetLength(theData: *const CFData) CFIndex;

pub extern fn CGImageDestinationCreateWithData(
    data: CFMutableDataRef,
    type_str: CFStringRef,
    count: usize,
    options: ?CFTypeRef,
) ?CGImageDestinationRef;
pub extern fn CGImageDestinationAddImage(
    dest: CGImageDestinationRef,
    image: CGImageRef,
    properties: ?CFTypeRef,
) void;
pub extern fn CGImageDestinationFinalize(
    dest: CGImageDestinationRef,
) Boolean;

// --- CGEvent (マウスイベント生成) ---

pub const CGEvent = opaque {};
pub const CGEventRef = ?*CGEvent;
pub const CGEventType = u32;
pub const CGMouseButton = u32;
pub const CGEventTapLocation = u32;
pub const CGEventField = u32;

pub const kCGEventLeftMouseDown: CGEventType = 1;
pub const kCGEventLeftMouseUp: CGEventType = 2;
pub const kCGEventRightMouseDown: CGEventType = 3;
pub const kCGEventRightMouseUp: CGEventType = 4;
pub const kCGEventMouseMoved: CGEventType = 5;

pub const kCGMouseButtonLeft: CGMouseButton = 0;
pub const kCGMouseButtonRight: CGMouseButton = 1;

pub const kCGHIDEventTap: CGEventTapLocation = 0;
pub const kCGMouseEventClickState: CGEventField = 1;

pub extern fn CGEventCreateMouseEvent(
    source: ?*anyopaque,
    mouseType: CGEventType,
    mouseCursorPosition: CGPoint,
    mouseButton: CGMouseButton,
) CGEventRef;

pub extern fn CGEventPost(tap: CGEventTapLocation, event: *CGEvent) void;
pub extern fn CGEventSetIntegerValueField(event: *CGEvent, field: CGEventField, value: i64) void;

// --- CGImage サイズ取得 ---

pub extern fn CGImageGetWidth(image: CGImageRef) usize;
pub extern fn CGImageGetHeight(image: CGImageRef) usize;

// --- CGEventTap (イベント傍受) ---

pub const CFMachPort = opaque {};
pub const CFMachPortRef = *CFMachPort;
pub const CFRunLoop = opaque {};
pub const CFRunLoopRef = *CFRunLoop;
pub const CFRunLoopSource = opaque {};
pub const CFRunLoopSourceRef = *CFRunLoopSource;
pub const CFRunLoopMode = *const CFString;
pub const CGEventMask = u64;
pub const CGEventTapPlacement = u32;
pub const CGEventTapOptions = u32;

pub const kCGEventKeyDown: CGEventType = 10;
pub const kCGEventKeyUp: CGEventType = 11;
pub const kCGKeyboardEventKeycode: CGEventField = 9;
pub const kCGHeadInsertEventTap: CGEventTapPlacement = 0;
pub const kCGEventTapOptionListenOnly: CGEventTapOptions = 0x00000001;

pub const CGEventTapCallBack = *const fn (
    proxy: *anyopaque,
    event_type: CGEventType,
    event: *CGEvent,
    refcon: ?*anyopaque,
) callconv(.c) CGEventRef;

pub extern fn CGEventTapCreate(
    tap: CGEventTapLocation,
    place: CGEventTapPlacement,
    options: CGEventTapOptions,
    eventsOfInterest: CGEventMask,
    callback: CGEventTapCallBack,
    refcon: ?*anyopaque,
) ?CFMachPortRef;
pub extern fn CGEventTapEnable(tap: CFMachPortRef, enable: bool) void;
pub extern fn CGEventGetLocation(event: *CGEvent) CGPoint;
pub extern fn CGEventGetIntegerValueField(event: *CGEvent, field: CGEventField) i64;
pub extern fn CGEventKeyboardGetUnicodeString(
    event: *CGEvent,
    maxStringLength: c_ulong,
    actualStringLength: *c_ulong,
    unicodeString: [*]u16,
) void;

// --- CFMachPort → CFRunLoopSource ---

pub extern fn CFMachPortCreateRunLoopSource(
    allocator: CFAllocatorRef,
    port: CFMachPortRef,
    order: CFIndex,
) ?CFRunLoopSourceRef;

// --- CFRunLoop ---

pub extern fn CFRunLoopGetCurrent() CFRunLoopRef;
pub extern fn CFRunLoopAddSource(rl: CFRunLoopRef, source: CFRunLoopSourceRef, mode: CFRunLoopMode) void;
pub extern fn CFRunLoopRun() void;
pub extern fn CFRunLoopStop(rl: CFRunLoopRef) void;
pub extern var kCFRunLoopCommonModes: CFRunLoopMode;

// --- CGImage ピクセルデータアクセス ---

pub const CGDataProvider = opaque {};
pub const CGDataProviderRef = *CGDataProvider;
pub const CFDataRef = *const CFData;
pub extern fn CGImageGetDataProvider(image: CGImageRef) ?CGDataProviderRef;
pub extern fn CGDataProviderCopyData(provider: CGDataProviderRef) ?CFDataRef;
pub extern fn CGImageGetBytesPerRow(image: CGImageRef) usize;
pub extern fn CGImageGetBitsPerPixel(image: CGImageRef) usize;
pub extern fn CGImageGetBitsPerComponent(image: CGImageRef) usize;

// --- CGColorSpace ---

pub const CGColorSpace = opaque {};
pub const CGColorSpaceRef = *CGColorSpace;
pub extern fn CGColorSpaceCreateDeviceRGB() ?CGColorSpaceRef;
pub extern fn CGColorSpaceRelease(space: CGColorSpaceRef) void;

// --- CGBitmapContext (ピクセル正規化 + ヒートマップ描画) ---

pub const CGContext = opaque {};
pub const CGContextRef = *CGContext;
pub const CGBitmapInfo = u32;
pub const kCGImageAlphaPremultipliedLast: CGBitmapInfo = 1;
pub extern fn CGBitmapContextCreate(data: ?[*]u8, width: usize, height: usize, bitsPerComponent: usize, bytesPerRow: usize, space: CGColorSpaceRef, bitmapInfo: CGBitmapInfo) ?CGContextRef;
pub extern fn CGBitmapContextCreateImage(context: CGContextRef) ?CGImageRef;
pub extern fn CGBitmapContextGetData(context: CGContextRef) ?[*]u8;
pub extern fn CGContextRelease(context: CGContextRef) void;
pub extern fn CGContextDrawImage(context: CGContextRef, rect: CGRect, image: CGImageRef) void;

// --- CGImageSource (PNG 読み込み) ---

pub const CGImageSource = opaque {};
pub const CGImageSourceRef = *CGImageSource;
pub extern fn CGImageSourceCreateWithData(data: CFDataRef, options: ?CFTypeRef) ?CGImageSourceRef;
pub extern fn CGImageSourceCreateImageAtIndex(source: CGImageSourceRef, index: usize, options: ?CFTypeRef) ?CGImageRef;

// --- CFData (イミュータブル) ---

pub extern fn CFDataCreate(allocator: CFAllocatorRef, bytes: [*]const u8, length: CFIndex) ?CFDataRef;

// --- AX 座標ベース検索 ---

pub extern fn AXUIElementCopyElementAtPosition(
    application: AXUIElementRef,
    x: f32,
    y: f32,
    element: *?AXUIElementRef,
) AXError;

// --- CGEvent (キーボードイベント生成) ---

pub const CGEventFlags = u64;

pub const kCGEventFlagMaskShift: CGEventFlags = 0x00020000;
pub const kCGEventFlagMaskControl: CGEventFlags = 0x00040000;
pub const kCGEventFlagMaskAlternate: CGEventFlags = 0x00080000;
pub const kCGEventFlagMaskCommand: CGEventFlags = 0x00100000;

pub extern fn CGEventCreateKeyboardEvent(
    source: ?*anyopaque,
    virtualKey: u16,
    keyDown: bool,
) CGEventRef;

pub extern fn CGEventSetFlags(event: *CGEvent, flags: CGEventFlags) void;
pub extern fn CGEventKeyboardSetUnicodeString(
    event: *CGEvent,
    stringLength: c_ulong,
    unicodeString: [*]const u16,
) void;

// --- CGEvent (スクロールイベント生成) ---

pub const CGScrollEventUnit = u32;
pub const kCGScrollEventUnitPixel: CGScrollEventUnit = 0;
pub const kCGScrollEventUnitLine: CGScrollEventUnit = 1;

pub extern fn CGEventCreateScrollWheelEvent2(
    source: ?*anyopaque,
    units: CGScrollEventUnit,
    wheel_count: u32,
    wheel1: i32,
    wheel2: i32,
    wheel3: i32,
) CGEventRef;

// --- CFBoolean 値取得 ---

pub const CFTypeID = c_ulong;
pub extern fn CFBooleanGetValue(boolean: *const CFBoolean) bool;
pub extern fn CFGetTypeID(cf: CFTypeRef) CFTypeID;
pub extern fn CFBooleanGetTypeID() CFTypeID;

// --- CFDictionary ---

pub const CFDictionary = opaque {};
pub const CFDictionaryRef = *const CFDictionary;
pub extern fn CFDictionaryGetValue(theDict: CFDictionaryRef, key: CFTypeRef) ?CFTypeRef;

// --- CFNumber ---

pub const CFNumber = opaque {};
pub const CFNumberRef = *const CFNumber;
pub const CFNumberType = CFIndex;
pub const kCFNumberSInt32Type: CFNumberType = 3;
pub const kCFNumberIntType: CFNumberType = 9;
pub const kCFNumberSInt64Type: CFNumberType = 4;
pub extern fn CFNumberGetTypeID() CFTypeID;
pub extern fn CFNumberGetValue(number: *const CFNumber, theType: CFNumberType, valuePtr: *anyopaque) bool;

// --- CFString TypeID ---

pub extern fn CFStringGetTypeID() CFTypeID;

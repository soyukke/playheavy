// Objective-C ランタイムバインディング
//
// Vision Framework 等の ObjC-only API を Zig から呼び出すための
// 最小限のランタイム関数宣言。objc_msgSend は呼び出し時に
// 適切な関数ポインタ型に @ptrCast して使用する。

pub const Class = opaque {};
pub const Sel = opaque {};
pub const ObjcObject = opaque {};
pub const id = ?*ObjcObject;

pub extern "objc" fn objc_getClass(name: [*:0]const u8) ?*Class;
pub extern "objc" fn sel_registerName(name: [*:0]const u8) *Sel;
pub extern "objc" fn objc_msgSend() void;

// 動的クラス生成用ランタイム関数
pub extern "objc" fn objc_allocateClassPair(superclass: ?*Class, name: [*:0]const u8, extra_bytes: usize) ?*Class;
pub extern "objc" fn objc_registerClassPair(cls: *Class) void;
pub extern "objc" fn class_addMethod(cls: *Class, sel: *Sel, imp: *const anyopaque, types: [*:0]const u8) bool;
pub extern "objc" fn objc_getProtocol(name: [*:0]const u8) ?*anyopaque;
pub extern "objc" fn class_addProtocol(cls: *Class, protocol: *anyopaque) bool;

/// NSArray の count を取得する。
pub fn arrayCount(array: id) usize {
    const countSel = sel_registerName("count");
    const countFn: *const fn (id, *Sel) callconv(.c) usize = @ptrCast(&objc_msgSend);
    return countFn(array, countSel);
}

/// NSArray の objectAtIndex: で要素を取得する。
pub fn arrayObjectAtIndex(array: id, index: usize) id {
    const sel = sel_registerName("objectAtIndex:");
    const func: *const fn (id, *Sel, usize) callconv(.c) id = @ptrCast(&objc_msgSend);
    return func(array, sel, index);
}

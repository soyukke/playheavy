// playheavy - macOS ネイティブ E2E テストライブラリ
//
// macOS Accessibility API を使い、任意の GUI アプリの
// UI 要素を探索・操作・検証する。

pub const ax = struct {
    pub const bindings = @import("ax/bindings.zig");
    pub const errors = @import("ax/errors.zig");
    pub const cf = @import("ax/cf.zig");
    pub const Element = @import("ax/element.zig").Element;
};

pub const json = @import("json.zig");
pub const screenshot = @import("screenshot.zig");
pub const query = @import("query.zig");
pub const mouse = @import("mouse.zig");
pub const keyboard = @import("keyboard.zig");
pub const ocr = @import("ocr.zig");
pub const codegen = @import("codegen.zig");
pub const codegen_window = @import("codegen_window.zig");
pub const image_compare = @import("image_compare.zig");
pub const wait = @import("wait.zig");
pub const app = @import("app.zig");
pub const protocol = @import("protocol.zig");
pub const inspector = @import("inspector.zig");
pub const inspector_client = @import("inspector_client.zig");

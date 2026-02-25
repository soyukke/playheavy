const c = @import("bindings.zig");

pub const AccessibilityError = error{
    Failure,
    IllegalArgument,
    InvalidUIElement,
    InvalidUIElementObserver,
    CannotComplete,
    AttributeUnsupported,
    ActionUnsupported,
    NotificationUnsupported,
    NotImplemented,
    NotificationAlreadyRegistered,
    NotificationNotRegistered,
    APIDisabled,
    NoValue,
    ParameterizedAttributeUnsupported,
    NotEnoughPrecision,
};

/// AXError (i32) を Zig error に変換する。成功時は何も返さない。
pub fn check(err: c.AXError) AccessibilityError!void {
    return switch (err) {
        c.kAXErrorSuccess => {},
        c.kAXErrorFailure => error.Failure,
        c.kAXErrorIllegalArgument => error.IllegalArgument,
        c.kAXErrorInvalidUIElement => error.InvalidUIElement,
        c.kAXErrorInvalidUIElementObserver => error.InvalidUIElementObserver,
        c.kAXErrorCannotComplete => error.CannotComplete,
        c.kAXErrorAttributeUnsupported => error.AttributeUnsupported,
        c.kAXErrorActionUnsupported => error.ActionUnsupported,
        c.kAXErrorNotificationUnsupported => error.NotificationUnsupported,
        c.kAXErrorNotImplemented => error.NotImplemented,
        c.kAXErrorNotificationAlreadyRegistered => error.NotificationAlreadyRegistered,
        c.kAXErrorNotificationNotRegistered => error.NotificationNotRegistered,
        c.kAXErrorAPIDisabled => error.APIDisabled,
        c.kAXErrorNoValue => error.NoValue,
        c.kAXErrorParameterizedAttributeUnsupported => error.ParameterizedAttributeUnsupported,
        c.kAXErrorNotEnoughPrecision => error.NotEnoughPrecision,
        else => error.Failure,
    };
}

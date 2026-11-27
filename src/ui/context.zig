//! What every component gets: the colours to draw with and the pointer to react to.

const Pointer = @import("pointer.zig");
const Theme = @import("theme.zig").Theme;

pub const Context = struct {
    theme: *const Theme,
    pointer: *Pointer,
};

//! What every component gets: the colours to draw with, the pointer to react to, and how wide
//! the renderer draws text.

const cl = @import("zclay");

const Pointer = @import("pointer.zig");
const Color = @import("theme.zig").Color;
const Theme = @import("theme.zig").Theme;

pub const MeasureText = *const fn (text: []const u8, config: *cl.TextElementConfig, _: void) cl.Dimensions;

pub const Context = struct {
    theme: *const Theme,
    /// the Game Boy's shades in the palette's colours, lightest first, for what's drawn on its
    /// screen
    lcd: [4]Color,
    pointer: *Pointer,
    measure_text: MeasureText,
};

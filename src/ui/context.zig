//! What every component gets: the colours to draw with, the pointer to react to, and how wide
//! the renderer draws text.

const cl = @import("zclay");

const Pointer = @import("pointer.zig");
const Color = @import("theme.zig").Color;
const Text = @import("theme.zig").Text;
const default_font_size = @import("theme.zig").default_font_size;
const Theme = @import("theme.zig").Theme;

pub const MeasureText = *const fn (text: []const u8, config: *cl.TextElementConfig, _: void) cl.Dimensions;

pub const Context = struct {
    /// the window's size, that drop-downs stay inside
    window: cl.Dimensions,
    theme: *const Theme,
    /// the Game Boy's shades in the palette's colours, lightest first, for what's drawn on its
    /// screen
    lcd: [4]Color,
    pointer: *Pointer,
    /// the body text's, from the settings
    font_size: u16,
    measure_text: MeasureText,

    /// Text in the style, at its size for the settings' font size
    pub fn text(self: Context, style: Text, color: Color) cl.TextElementConfig {
        return style.config(color, self.font_size);
    }

    /// A width laid out for the default font size, as wide for the settings' font size
    pub fn scaled(self: Context, width: f32) f32 {
        return width * @as(f32, @floatFromInt(self.font_size)) / default_font_size;
    }
};

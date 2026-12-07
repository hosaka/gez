//! What every component gets: the colours to draw with, the pointer to react to, and how wide
//! the renderer draws text.

const cl = @import("zclay");

const Pointer = @import("pointer.zig");
const Color = @import("theme.zig").Color;
const Text = @import("theme.zig").Text;
const default_font_size = @import("theme.zig").default_font_size;
const Theme = @import("theme.zig").Theme;

pub const MeasureText = *const fn (text: []const u8, config: *cl.TextElementConfig, _: void) cl.Dimensions;

/// How much of each of the window's edges the system has, for its bars and the camera's cutout,
/// where only the background goes
pub const Insets = cl.Padding;

pub const Context = struct {
    window: cl.Dimensions,
    insets: Insets = .{},
    theme: *const Theme,
    /// the Game Boy's shades in the palette's colours, lightest first, for what's drawn on its
    /// screen
    lcd: [4]Color,
    pointer: *Pointer,
    /// the body text's, from the settings
    font_size: u16,
    measure_text: MeasureText,

    /// The window inside its `insets`, that drop-downs and the picker stay inside
    pub fn area(self: Context) cl.BoundingBox {
        const left: f32 = @floatFromInt(self.insets.left);
        const top: f32 = @floatFromInt(self.insets.top);
        return .{
            .x = left,
            .y = top,
            .width = self.window.w - left - @as(f32, @floatFromInt(self.insets.right)),
            .height = self.window.h - top - @as(f32, @floatFromInt(self.insets.bottom)),
        };
    }

    /// Text in the style, at its size for the settings' font size
    pub fn text(self: Context, style: Text, color: Color) cl.TextElementConfig {
        return style.config(color, self.font_size);
    }

    /// A width laid out for the default font size, as wide for the settings' font size
    pub fn scaled(self: Context, width: f32) f32 {
        return width * @as(f32, @floatFromInt(self.font_size)) / default_font_size;
    }
};

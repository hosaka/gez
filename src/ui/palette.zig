//! The colours the Game Boy's four shades are drawn in. The original has no colours to pick, its
//! LCD gives them, so the palettes are the screens of the different models. The values are
//! SameBoy's (Core/display.c, Expat licence).

const Color = @import("theme.zig").Color;

pub const Palette = enum {
    /// the original Game Boy's green
    dmg,
    /// the Game Boy Pocket's olive grey
    pocket,
    /// the Game Boy Light's teal backlight
    light,
    grey,

    /// By colour, the models' names are long and "Light" would read as the light theme
    pub fn label(self: Palette) []const u8 {
        return switch (self) {
            .dmg => "Lime",
            .pocket => "Olive",
            .light => "Teal",
            .grey => "Grey",
        };
    }

    /// Shade 0, the lightest, to shade 3, the darkest, the way the PPU numbers them
    pub fn shades(self: Palette) [4]Color {
        return switch (self) {
            .dmg => .{ rgb(0xC6DE8C), rgb(0x84A563), rgb(0x396139), rgb(0x081810) },
            .pocket => .{ rgb(0xC2CE93), rgb(0x818D66), rgb(0x3A4C3A), rgb(0x07100E) },
            .light => .{ rgb(0x7FE2C3), rgb(0x56B495), rgb(0x357862), rgb(0x0A1C15) },
            .grey => .{ rgb(0xFFFFFF), rgb(0xAAAAAA), rgb(0x555555), rgb(0x000000) },
        };
    }
};

fn rgb(value: u24) Color {
    return .{
        @floatFromInt(value >> 16 & 0xFF),
        @floatFromInt(value >> 8 & 0xFF),
        @floatFromInt(value & 0xFF),
        0xFF,
    };
}

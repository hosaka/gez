//! The UI's colours and type. The colours come from a raygui style, so any of raygui's styles
//! (raygui/styles) can become a colour scheme.

const std = @import("std");
const cl = @import("zclay");

pub const Color = cl.Color;

/// raygui's DEFAULT control colours, as `0xRRGGBBAA` the way its style files have them, and
/// the way a theme file has them for each of its variants
pub const Style = struct {
    border_normal: u32,
    base_normal: u32,
    text_normal: u32,
    border_focused: u32,
    base_focused: u32,
    text_focused: u32,
    border_pressed: u32,
    base_pressed: u32,
    text_pressed: u32,
    background: u32,

    // the rest aren't raygui's but gez's own, `dmg_red` when they're left out

    /// the power LED while the console's on
    led: ?u32 = null,
    /// Reset, that throws away what's been picked: its text and outline, and its fill under the
    /// pointer
    text_error: ?u32 = null,
};

/// raygui's own default style, from GuiLoadStyleDefault in raygui.h
pub const raygui_default: Style = .{
    .border_normal = 0x838383ff,
    .base_normal = 0xc9c9c9ff,
    .text_normal = 0x686868ff,
    .border_focused = 0x5bb2d9ff,
    .base_focused = 0xc9effeff,
    .text_focused = 0x6c9bbcff,
    .border_pressed = 0x0492c7ff,
    .base_pressed = 0x97e8ffff,
    .text_pressed = 0x368bafff,
    .background = 0xf5f5f5ff,
};

/// raygui's dark style, from raygui/styles/dark/style_dark.h
pub const raygui_dark: Style = .{
    .border_normal = 0x878787ff,
    .base_normal = 0x2c2c2cff,
    .text_normal = 0xc3c3c3ff,
    .border_focused = 0xe1e1e1ff,
    .base_focused = 0x848484ff,
    .text_focused = 0x181818ff,
    .border_pressed = 0x000000ff,
    .base_pressed = 0xefefefff,
    .text_pressed = 0x202020ff,
    .background = 0x3c3c3cff,
};

/// Which of the theme's variants to use, picked as the Variant in the settings
pub const Scheme = enum {
    system,
    light,
    dark,

    pub fn isDark(self: Scheme, prefers_dark: bool) bool {
        return switch (self) {
            .system => prefers_dark,
            .light => false,
            .dark => true,
        };
    }

    pub fn label(self: Scheme) []const u8 {
        return switch (self) {
            .system => "System",
            .light => "Light",
            .dark => "Dark",
        };
    }
};

/// What a control looks like in one of its states
pub const Look = struct {
    fill: Color,
    edge: Color,
    text: Color,
};

/// A button's looks at rest, under the pointer, and held down (or showing that it's open)
pub const ButtonLooks = struct {
    rest: Look,
    hovered: Look,
    pressed: Look,
};

pub const clear: Color = .{ 0, 0, 0, 0 };

/// A colour for something that can't be used, faded into what's behind it
pub fn faded(color: Color) Color {
    return .{ color[0], color[1], color[2], color[3] * 0.4 };
}

/// Over everything behind a dialog, dimming it
pub const scrim: Color = .{ 0, 0, 0, 90 };

/// The DMG's own power LED red (raylib's RED)
pub const dmg_red: Color = .{ 230, 41, 55, 255 };

/// The body text's size the settings start with, and that fixed widths are laid out for
pub const default_font_size = 18;

/// The text styles, each one font loaded at exactly its size in screen pixels so that it's drawn
/// pixel for pixel.
/// The value is clay's font id.
pub const Text = enum(u16) {
    body = 0,
    small = 1,
    title = 2,

    /// Its size when the body text is `body` big, the font size in the settings
    pub fn size(self: Text, body: u16) u16 {
        return switch (self) {
            .body => body,
            .small => body - 1,
            .title => body + 2,
        };
    }

    pub fn config(self: Text, color: Color, body: u16) cl.TextElementConfig {
        return .{
            .font_id = @backingInt(self),
            .font_size = self.size(body),
            .color = color,
            .wrap_mode = .none,
        };
    }
};

pub const Theme = struct {
    /// the window, and the rail and popovers on it
    background: Color,
    /// the bezel around the screen
    surface: Color,
    /// the 1px outlines of the bezel and popovers
    edge: Color,
    text: Color,
    /// the slider's fill and thumb
    accent: Color,
    /// the power LED, lit while the console's on
    led: Color,
    ghost: ButtonLooks,
    secondary: ButtonLooks,
    primary: ButtonLooks,
    /// for Reset, that throws away what's been picked
    caution: ButtonLooks,

    pub const light: Theme = .fromStyle(raygui_default);
    pub const dark: Theme = .fromStyle(raygui_dark);

    /// raygui's colours, with the text colours swapped out where they'd be hard to read.
    /// Some styles have a hover text colour that barely shows on the hover fill.
    pub fn fromStyle(style: Style) Theme {
        @setEvalBranchQuota(100_000);
        const background = rgba(style.background);
        const base = rgba(style.base_normal);
        const border = rgba(style.border_normal);
        const text = rgba(style.text_normal);
        const focused: Look = .{ .fill = rgba(style.base_focused), .edge = rgba(style.border_focused), .text = rgba(style.text_focused) };
        const pressed: Look = .{ .fill = rgba(style.base_pressed), .edge = rgba(style.border_pressed), .text = rgba(style.text_pressed) };

        const palette = [_]Color{ text, focused.text, pressed.text, base, background, border, focused.edge, pressed.edge };
        const hovered: Look = .{ .fill = focused.fill, .edge = focused.edge, .text = readable(focused.fill, &.{ focused.text, text }, &palette) };
        const held: Look = .{ .fill = pressed.fill, .edge = pressed.edge, .text = readable(pressed.fill, &.{ pressed.text, text }, &palette) };
        const body = readable(background, &.{text}, &palette);
        const led = if (style.led) |value| rgba(value) else dmg_red;
        const destructive = if (style.text_error) |value| rgba(value) else dmg_red;
        const warned: Look = .{ .fill = destructive, .edge = destructive, .text = readable(destructive, &.{}, &.{ background, body }) };

        return .{
            .background = background,
            .surface = base,
            .edge = border,
            .text = body,
            .accent = readable(background, &.{}, &.{ focused.edge, pressed.edge }),
            .led = led,
            .ghost = .{ .rest = .{ .fill = clear, .edge = clear, .text = body }, .hovered = hovered, .pressed = held },
            .secondary = .{ .rest = .{ .fill = clear, .edge = border, .text = body }, .hovered = hovered, .pressed = held },
            .primary = .{ .rest = hovered, .hovered = held, .pressed = held },
            .caution = .{ .rest = .{ .fill = clear, .edge = destructive, .text = destructive }, .hovered = warned, .pressed = warned },
        };
    }
};

/// A theme as it looks in light mode and in dark
pub const Variants = struct {
    light: Theme,
    dark: Theme,

    /// raygui's own styles, the Default theme
    pub const default: Variants = .{ .light = .light, .dark = .dark };

    /// From a theme file's styles. One with only one of them looks the same in both modes, and
    /// one with neither is null.
    pub fn fromStyles(light: ?Style, dark: ?Style) ?Variants {
        const either = light orelse dark orelse return null;
        return .{ .light = .fromStyle(light orelse either), .dark = .fromStyle(dark orelse either) };
    }

    pub fn get(self: *const Variants, dark: bool) *const Theme {
        return if (dark) &self.dark else &self.light;
    }
};

/// The themes there are to pick from besides the default, by name
pub const Themes = struct {
    names: []const []const u8 = &.{},
    variants: []const Variants = &.{},

    /// The one called `name`, null for the default and for one that isn't there
    pub fn find(self: Themes, name: ?[]const u8) ?*const Variants {
        const wanted = name orelse return null;
        for (self.names, self.variants) |found, *variants| {
            if (std.mem.eql(u8, found, wanted)) return variants;
        }
        return null;
    }
};

fn rgba(value: u32) Color {
    return .{
        @floatFromInt(value >> 24 & 0xFF),
        @floatFromInt(value >> 16 & 0xFF),
        @floatFromInt(value >> 8 & 0xFF),
        @floatFromInt(value & 0xFF),
    };
}

/// The first of `preferred` that reads on `fill` (WCAG AA, 4.5:1), else whichever of
/// `fallbacks` reads best
fn readable(fill: Color, preferred: []const Color, fallbacks: []const Color) Color {
    for (preferred) |color| {
        if (contrast(color, fill) >= 4.5) return color;
    }
    var best = fallbacks[0];
    for (fallbacks[1..]) |color| {
        if (contrast(color, fill) > contrast(best, fill)) best = color;
    }
    return best;
}

/// WCAG's contrast ratio, 1 to 21
fn contrast(a: Color, b: Color) f32 {
    const la = luminance(a);
    const lb = luminance(b);
    return (@max(la, lb) + 0.05) / (@min(la, lb) + 0.05);
}

fn luminance(color: Color) f32 {
    var linear: [3]f32 = undefined;
    for (&linear, color[0..3]) |*l, c| {
        const v = c / 255;
        l.* = if (v <= 0.03928) v / 12.92 else std.math.pow(f32, (v + 0.055) / 1.055, 2.4);
    }
    return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2];
}

test "the power LED and Reset are the DMG's red unless the style has colours for them, with the clearer of its own colours on Reset" {
    var themed = raygui_dark;
    themed.led = 0x7aa2f7ff;
    themed.text_error = 0xffb4abff;
    const themes = [_]Theme{ Theme.light, Theme.dark, .fromStyle(themed) };
    const leds = [_]Color{ dmg_red, dmg_red, rgba(0x7aa2f7ff) };
    const errors = [_]Color{ dmg_red, dmg_red, rgba(0xffb4abff) };
    for (themes, leds, errors) |theme, led, destructive| {
        try std.testing.expectEqual(led, theme.led);
        try std.testing.expectEqual(destructive, theme.caution.rest.text);
        try std.testing.expectEqual(destructive, theme.caution.hovered.fill);
        const on_red = theme.caution.hovered.text;
        try std.testing.expect(contrast(on_red, destructive) >= contrast(theme.background, destructive) and
            contrast(on_red, destructive) >= contrast(theme.text, destructive));
    }
}

test "the light theme keeps raygui's colours where they read" {
    const theme = Theme.light;
    try std.testing.expectEqual(rgba(0xf5f5f5ff), theme.background);
    try std.testing.expectEqual(rgba(0x686868ff), theme.text);
    // raygui's blue hover text is too faint on its hover fill, the normal grey reads
    try std.testing.expectEqual(rgba(0x686868ff), theme.ghost.hovered.text);
    try std.testing.expectEqual(rgba(0x0492c7ff), theme.accent);
}

test "the dark theme gets its own dark text on the light fills" {
    const theme = Theme.dark;
    try std.testing.expectEqual(rgba(0x3c3c3cff), theme.background);
    try std.testing.expectEqual(rgba(0xc3c3c3ff), theme.text);
    try std.testing.expectEqual(rgba(0x181818ff), theme.ghost.hovered.text);
    try std.testing.expectEqual(rgba(0x202020ff), theme.ghost.pressed.text);
    try std.testing.expectEqual(rgba(0xe1e1e1ff), theme.accent);
}

test "System is light or dark as the desktop prefers, and light when it doesn't say" {
    try std.testing.expect(Scheme.system.isDark(true));
    try std.testing.expect(!Scheme.system.isDark(false));
    try std.testing.expect(!Scheme.light.isDark(true));
    try std.testing.expect(Scheme.dark.isDark(false));
}

test "a theme with one variant looks the same in both modes, and one with neither isn't one" {
    const dark_only = Variants.fromStyles(null, raygui_dark).?;
    try std.testing.expectEqualDeep(Theme.dark, dark_only.light);
    try std.testing.expectEqualDeep(Theme.dark, dark_only.dark);
    const both = Variants.fromStyles(raygui_default, raygui_dark).?;
    try std.testing.expectEqualDeep(Theme.light, both.get(false).*);
    try std.testing.expectEqualDeep(Theme.dark, both.get(true).*);
    try std.testing.expectEqual(null, Variants.fromStyles(null, null));
}

test "a theme's found by its name, the default and one that isn't there aren't" {
    const themes: Themes = .{ .names = &.{ "mono", "noctalia" }, .variants = &.{ .default, Variants.fromStyles(raygui_dark, null).? } };
    try std.testing.expectEqual(&themes.variants[1], themes.find("noctalia").?);
    try std.testing.expectEqual(null, themes.find("missing"));
    try std.testing.expectEqual(null, themes.find(null));
}

//! The UI's colours and type. The colours come from a raygui style, so any of raygui's styles
//! (raygui/styles) can become a colour scheme.

const std = @import("std");
const cl = @import("zclay");

pub const Color = cl.Color;

/// raygui's DEFAULT control colours, as `0xRRGGBBAA` the way its style files have them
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

/// The colour schemes there are to pick from in the settings
pub const Scheme = enum {
    light,
    dark,

    pub fn theme(self: Scheme) *const Theme {
        return switch (self) {
            .light => &Theme.light,
            .dark => &Theme.dark,
        };
    }

    pub fn label(self: Scheme) []const u8 {
        return switch (self) {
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

/// The power LED, lit while the console's on. The one colour that isn't the style's, it's the
/// DMG's own red (raylib's RED).
pub const led_on: Color = .{ 230, 41, 55, 255 };

/// A button drawn on the screen itself, in its shades (lightest first)
pub fn lcdButton(lcd: [4]Color) ButtonLooks {
    return .{
        .rest = .{ .fill = clear, .edge = lcd[2], .text = lcd[2] },
        .hovered = .{ .fill = lcd[1], .edge = lcd[3], .text = lcd[3] },
        .pressed = .{ .fill = lcd[2], .edge = lcd[3], .text = lcd[0] },
    };
}

/// The body text's size the settings start with, and that fixed widths are laid out for
pub const default_font_size = 18;

/// The text styles, each one font loaded at exactly its size so that it's drawn pixel for pixel.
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
    ghost: ButtonLooks,
    secondary: ButtonLooks,
    primary: ButtonLooks,
    /// for Reset, that throws away what's been picked. The styles have no colour for it, so it's
    /// raylib's red, the power LED's, taken towards the text until it reads.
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
        const warning = readableMix(led_on, body, background);
        // the background reads on it as well as it reads on the background
        const warned: Look = .{ .fill = warning, .edge = warning, .text = background };

        return .{
            .background = background,
            .surface = base,
            .edge = border,
            .text = body,
            .accent = readable(background, &.{}, &.{ focused.edge, pressed.edge }),
            .ghost = .{ .rest = .{ .fill = clear, .edge = clear, .text = body }, .hovered = hovered, .pressed = held },
            .secondary = .{ .rest = .{ .fill = clear, .edge = border, .text = body }, .hovered = hovered, .pressed = held },
            .primary = .{ .rest = hovered, .hovered = held, .pressed = held },
            .caution = .{ .rest = .{ .fill = clear, .edge = warning, .text = warning }, .hovered = warned, .pressed = warned },
        };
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

/// `color` taken towards `toward`, as little as it takes to read on `fill`
fn readableMix(color: Color, toward: Color, fill: Color) Color {
    const steps = 20;
    for (0..steps + 1) |step| {
        const mixed = mix(color, toward, @as(f32, @floatFromInt(step)) / steps);
        if (contrast(mixed, fill) >= 4.5) return mixed;
    }
    return toward;
}

/// From `a` at 0 to `b` at 1, opaque
fn mix(a: Color, b: Color, amount: f32) Color {
    var mixed: Color = undefined;
    for (0..3) |i| mixed[i] = @round(a[i] + (b[i] - a[i]) * amount);
    mixed[3] = 255;
    return mixed;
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

test "Reset is red that reads, on both themes, and on its fill under the pointer" {
    for ([_]*const Theme{ &Theme.light, &Theme.dark }) |theme| {
        const rest = theme.caution.rest;
        try std.testing.expect(contrast(rest.text, theme.background) >= 4.5);
        try std.testing.expect(contrast(theme.caution.hovered.text, theme.caution.hovered.fill) >= 4.5);
        // redder than it's green or blue
        try std.testing.expect(rest.text[0] > rest.text[1] and rest.text[0] > rest.text[2]);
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

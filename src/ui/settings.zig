//! The settings, and the drop-down that edits them.

const std = @import("std");
const cl = @import("zclay");

const Context = @import("context.zig").Context;
const button = @import("button.zig").button;
const pickerButton = @import("button.zig").pickerButton;
const dropdown = @import("dropdown.zig");
const segmented = @import("segmented.zig").segmented;
const slider = @import("slider.zig").slider;
const Palette = @import("palette.zig").Palette;
const Scheme = @import("theme.zig").Scheme;
const Text = @import("theme.zig").Text;
const default_font_size = @import("theme.zig").default_font_size;

pub const Settings = struct {
    /// screen pixels for each Game Boy pixel, or `fit`
    scale: u8 = fit,
    /// percent, of the sound's full swing, 0 is muted
    volume: u8 = 50,
    scheme: Scheme = .system,
    palette: Palette = .dmg,
    /// a font file from the resources' fonts, null for the built-in one
    font: ?[]const u8 = null,
    /// the body text's, smaller and larger text goes with it
    font_size: u8 = default_font_size,

    pub const min_scale = 1;
    pub const max_scale = 5;
    /// the biggest one that fits in the window, following it as it's resized
    pub const fit = max_scale + 1;
    pub const max_volume = 100;
    pub const min_font_size = 10;
    pub const max_font_size = 24;

    pub fn fitsWindow(self: Settings) bool {
        return self.scale == fit;
    }

    const width = 280;
    /// the list of fonts is above the drop-down, and the sliders' ticks (one above it) and
    /// thumbs (two above)
    const list_z_index = dropdown.z_index + 3;

    pub fn popoverId() cl.ElementId {
        return .ID("SettingsPopover");
    }

    /// What the drop-down hangs from, round the rail's Settings button
    pub fn anchorId() cl.ElementId {
        return .ID("SettingsAnchor");
    }

    pub fn resetId() cl.ElementId {
        return .ID("SettingsReset");
    }

    /// The list of fonts, hanging over the drop-down below its button
    pub fn fontListId() cl.ElementId {
        return .ID("SettingsFontList");
    }

    fn fontButtonId() cl.ElementId {
        return .ID("SettingsFontButton");
    }

    /// The drop-down, editing these settings as its draft. `fonts` are the ones to pick from as
    /// well as the built-in one, and `list_open` whether their list is showing.
    pub fn popover(self: *Settings, ctx: Context, fonts: []const []const u8, list_open: *bool) dropdown.Choice {
        const theme = ctx.theme;
        var choice: dropdown.Choice = .none;
        // a click anywhere else closes the list of fonts
        if (list_open.* and ctx.pointer.state.pressed and
            !cl.pointerOver(fontListId()) and !cl.pointerOver(fontButtonId())) list_open.* = false;

        dropdown.open(ctx, popoverId(), anchorId(), "Settings", width, .right)({
            group()({
                labelRow(ctx, "Scaling", scale_labels[self.scale - min_scale]);
                slider(ctx, .ID("ScalingSlider"), &self.scale, min_scale, fit, .{ .z_index = dropdown.z_index + 1, .ticks = true });
            });

            group()({
                labelRow(ctx, "Volume", volume_labels[self.volume]);
                slider(ctx, .ID("VolumeSlider"), &self.volume, 0, max_volume, .{ .z_index = dropdown.z_index + 1 });
            });

            cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow }, .child_gap = 4, .child_alignment = .{ .y = .center } } })({
                cl.text("Theme", ctx.text(.body, theme.text));
                cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow } } })({});
                segmented(ctx, .ID("SchemePicker"), Scheme, &self.scheme);
            });

            cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow }, .child_gap = 4, .child_alignment = .{ .y = .center } } })({
                cl.text("Palette", ctx.text(.body, theme.text));
                cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow } } })({});
                segmented(ctx, .ID("PalettePicker"), Palette, &self.palette);
            });

            cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow }, .child_gap = 4, .child_alignment = .{ .y = .center } } })({
                cl.text("Font", ctx.text(.body, theme.text));
                cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow } } })({});
                // the list hangs off this
                cl.UI()(.{})({
                    if (pickerButton(ctx, fontButtonId(), fontName(self.font), .{ .looks = theme.secondary, .selected = list_open.* })) {
                        list_open.* = !list_open.*;
                    }
                    if (list_open.*) self.fontList(ctx, fonts, list_open);
                });
            });

            group()({
                labelRow(ctx, "Font size", font_size_labels[self.font_size - min_font_size]);
                slider(ctx, .ID("FontSizeSlider"), &self.font_size, min_font_size, max_font_size, .{ .z_index = dropdown.z_index + 1 });
            });

            choice = dropdown.footer(ctx, null, !std.meta.eql(self.*, Settings{}), .{
                .reset = resetId(),
                .cancel = .ID("SettingsCancel"),
                .save = .ID("SettingsSave"),
            });
            // back as they start, in the draft
            if (choice == .reset) {
                self.* = .{};
                list_open.* = false;
            }
        });
        return choice;
    }

    /// The built-in font and the ones in the resources, the one in use picked
    fn fontList(self: *Settings, ctx: Context, fonts: []const []const u8, list_open: *bool) void {
        const inner = width - 2 * 16;
        cl.UI()(.{
            .id = fontListId(),
            .layout = .{
                .direction = .top_to_bottom,
                .sizing = .{ .w = .fitMinMax(.{ .min = inner }), .h = .fitMinMax(.{ .max = 6 * 30 + 8 }) },
                .padding = .all(4),
                .child_gap = 2,
            },
            .background_color = ctx.theme.background,
            .corner_radius = .all(8),
            .border = .{ .color = ctx.theme.edge, .width = .outside(1) },
            // a long list scrolls, the options in it mustn't clip or the wheel scrolls them
            .clip = .{ .vertical = true, .child_offset = cl.getScrollOffset() },
            .floating = .{
                .attach_to = .to_parent,
                .attach_points = .{ .element = .right_top, .parent = .right_bottom },
                .offset = .{ .x = 0, .y = 4 },
                .z_index = list_z_index,
            },
        })({
            for (0..fonts.len + 1) |i| {
                const font: ?[]const u8 = if (i == 0) null else fonts[i - 1];
                const picked = if (font) |name| if (self.font) |current| std.mem.eql(u8, name, current) else false else self.font == null;
                if (button(ctx, .IDI("SettingsFontOption", @intCast(i)), fontName(font), .{
                    .looks = ctx.theme.ghost,
                    .selected = picked,
                    .width = inner - 8,
                })) {
                    self.font = font;
                    list_open.* = false;
                }
            }
        });
    }
};

/// The font's name, its file's without the extension
fn fontName(font: ?[]const u8) []const u8 {
    return if (font) |file| std.fs.path.stem(file) else "Roboto Mono";
}

const scale_labels = [_][]const u8{ "1×", "2×", "3×", "4×", "5×", "Fit" };

/// "10" to "24"
const font_size_labels = blk: {
    var labels: [Settings.max_font_size - Settings.min_font_size + 1][]const u8 = undefined;
    for (&labels, Settings.min_font_size..) |*label, size| label.* = std.fmt.comptimePrint("{d}", .{size});
    break :blk labels;
};

/// "Muted", then "1%" to "100%"
const volume_labels = blk: {
    @setEvalBranchQuota(100_000);
    var labels: [Settings.max_volume + 1][]const u8 = undefined;
    for (&labels, 0..) |*label, percent| label.* = std.fmt.comptimePrint("{d}%", .{percent});
    labels[0] = "Muted";
    break :blk labels;
};

/// A setting's label and its control, closer together than the settings are to each other
inline fn group() fn (void) void {
    return cl.UI()(.{ .layout = .{ .direction = .top_to_bottom, .sizing = .{ .w = .grow }, .child_gap = 10 } });
}

/// A setting's name, with what it's set to on the right
fn labelRow(ctx: Context, name: []const u8, value: []const u8) void {
    cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow }, .child_gap = 4 } })({
        cl.text(name, ctx.text(.body, ctx.theme.text));
        cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow } } })({});
        cl.text(value, ctx.text(.body, ctx.theme.text));
    });
}

comptime {
    if (scale_labels.len != Settings.fit - Settings.min_scale + 1) @compileError("a label for every scale, and fit");
}

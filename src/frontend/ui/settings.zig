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

pub const Settings = @This();

/// screen pixels for each Game Boy pixel, or `fit`
scale: u8 = fit,
/// percent, of the sound's full swing, 0 is muted
volume: u8 = 50,
/// one of the themes' names, null for the default
theme: ?[]const u8 = null,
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
/// the lists are above the drop-down, and the sliders' ticks (one above it) and thumbs (two
/// above)
const list_z_index = dropdown.z_index + 3;

/// The settings that are picked from a list hanging below their button, as well as the built-in
/// one
pub const List = enum {
    theme,
    font,

    /// What's shown for one of its items, null being the built-in one
    fn label(self: List, item: ?[]const u8) []const u8 {
        return switch (self) {
            .theme => item orelse "Default",
            .font => if (item) |file| std.fs.path.stem(file) else "Roboto Mono",
        };
    }

    fn buttonId(self: List) cl.ElementId {
        return switch (self) {
            .theme => .ID("SettingsThemeButton"),
            .font => .ID("SettingsFontButton"),
        };
    }
};

/// What the lists have to pick from
pub const ListItems = struct {
    themes: []const []const u8,
    fonts: []const []const u8,
};

pub fn popoverId() cl.ElementId {
    return .ID("SettingsPopover");
}

pub fn bodyId() cl.ElementId {
    return .ID("SettingsBody");
}

pub fn resetId() cl.ElementId {
    return .ID("SettingsReset");
}

/// The list that's open, hanging over the drop-down below its button
pub fn listId() cl.ElementId {
    return .ID("SettingsList");
}

/// The drop-down, editing these settings as its draft, with `open_list` showing. It hangs from
/// `anchor`, round the button that opened it.
pub fn popover(self: *Settings, ctx: Context, anchor: cl.ElementId, items: ListItems, open_list: *?List) dropdown.Choice {
    var choice: dropdown.Choice = .none;
    // a click anywhere else closes the list
    if (open_list.*) |which| if (ctx.pointer.state.pressed and
        !cl.pointerOver(listId()) and !cl.pointerOver(which.buttonId()))
    {
        open_list.* = null;
    };

    dropdown.open(ctx, popoverId(), anchor, "Settings", width, .right)({
        dropdown.body(bodyId(), .top_to_bottom, dropdown.spacing)({
            group()({
                labelRow(ctx, "Scaling", scale_labels[self.scale - min_scale]);
                slider(ctx, .ID("ScalingSlider"), &self.scale, min_scale, fit, .{ .z_index = dropdown.z_index + 1, .ticks = true });
            });

            group()({
                labelRow(ctx, "Volume", volume_labels[self.volume]);
                slider(ctx, .ID("VolumeSlider"), &self.volume, 0, max_volume, .{ .z_index = dropdown.z_index + 1 });
            });

            row(ctx, "Theme")({
                self.listPicker(ctx, .theme, items.themes, open_list);
            });

            row(ctx, "Variant")({
                segmented(ctx, .ID("SchemePicker"), Scheme, &self.scheme);
            });

            row(ctx, "Palette")({
                segmented(ctx, .ID("PalettePicker"), Palette, &self.palette);
            });

            row(ctx, "Font")({
                self.listPicker(ctx, .font, items.fonts, open_list);
            });

            group()({
                labelRow(ctx, "Font size", font_size_labels[self.font_size - min_font_size]);
                slider(ctx, .ID("FontSizeSlider"), &self.font_size, min_font_size, max_font_size, .{ .z_index = dropdown.z_index + 1 });
            });
        });

        choice = dropdown.footer(ctx, null, !std.meta.eql(self.*, Settings{}), .{
            .reset = resetId(),
            .cancel = .ID("SettingsCancel"),
            .save = .ID("SettingsSave"),
        });
        // back as they start, in the draft
        if (choice == .reset) {
            self.* = .{};
            open_list.* = null;
        }
    });
    return choice;
}

/// The button showing what's picked in `which`, with its list hanging from it while it's open
fn listPicker(self: *Settings, ctx: Context, which: List, names: []const []const u8, open_list: *?List) void {
    const value = switch (which) {
        .theme => &self.theme,
        .font => &self.font,
    };
    // the list hangs off this
    cl.UI()(.{})({
        if (pickerButton(ctx, which.buttonId(), which.label(value.*), .{ .looks = ctx.theme.secondary, .selected = open_list.* == which })) {
            open_list.* = if (open_list.* == which) null else which;
        }
        if (open_list.* == which and list(ctx, which, names, value)) open_list.* = null;
    });
}

/// The built-in one and `names`, the one in `value` picked. True once one's clicked, it's in
/// `value` then.
fn list(ctx: Context, which: List, names: []const []const u8, value: *?[]const u8) bool {
    const inner = width - 2 * 16;
    var clicked = false;
    cl.UI()(.{
        .id = listId(),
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
        for (0..names.len + 1) |i| {
            const item: ?[]const u8 = if (i == 0) null else names[i - 1];
            const picked = if (item) |name| if (value.*) |current| std.mem.eql(u8, name, current) else false else value.* == null;
            if (button(ctx, .IDI("SettingsListOption", @intCast(i)), which.label(item), .{
                .looks = ctx.theme.ghost,
                .selected = picked,
                .width = inner - 8,
            })) {
                value.* = item;
                clicked = true;
            }
        }
    });
    return clicked;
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

/// A setting's name with its control on the right, which goes in the block after:
/// `row(ctx, "Name")({ ... })`
inline fn row(ctx: Context, name: []const u8) fn (void) void {
    const close = cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow }, .child_gap = 4, .child_alignment = .{ .y = .center } } });
    cl.text(name, ctx.text(.body, ctx.theme.text));
    cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow } } })({});
    return close;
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

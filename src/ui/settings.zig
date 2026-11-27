//! The settings, and the popover that edits them. The popover works on a draft that Save keeps
//! and Cancel throws away, so a new scale, volume or theme shows (or plays) while it's picked.

const std = @import("std");
const cl = @import("zclay");

const Context = @import("context.zig").Context;
const button = @import("button.zig").button;
const segmented = @import("segmented.zig").segmented;
const slider = @import("slider.zig").slider;
const Scheme = @import("theme.zig").Scheme;
const Text = @import("theme.zig").Text;

pub const Settings = struct {
    /// screen pixels for each Game Boy pixel
    scale: u8 = 2,
    /// percent, of the sound's full swing
    volume: u8 = 50,
    scheme: Scheme = .light,

    pub const min_scale = 1;
    pub const max_scale = 6;
    pub const max_volume = 100;
};

pub const Choice = enum { none, cancel, save };

const width = 280;
/// above the rail it hangs from
const z_index = 100;

const scale_labels = [_][]const u8{ "1×", "2×", "3×", "4×", "5×", "6×" };

/// "0%" to "100%"
const volume_labels = blk: {
    @setEvalBranchQuota(100_000);
    var labels: [Settings.max_volume + 1][]const u8 = undefined;
    for (&labels, 0..) |*label, percent| label.* = std.fmt.comptimePrint("{d}%", .{percent});
    break :blk labels;
};

pub fn popoverId() cl.ElementId {
    return .ID("SettingsPopover");
}

/// The popover, hanging below the element it's declared in with their right edges lined up
pub fn popover(ctx: Context, draft: *Settings) Choice {
    const theme = ctx.theme;
    var choice: Choice = .none;
    cl.UI()(.{
        .id = popoverId(),
        .layout = .{
            .direction = .top_to_bottom,
            .sizing = .{ .w = .fixed(width) },
            .padding = .all(16),
            .child_gap = 18,
        },
        .background_color = theme.background,
        .corner_radius = .all(12),
        .border = .{ .color = theme.edge, .width = .outside(1) },
        .floating = .{
            .attach_to = .to_parent,
            .attach_points = .{ .element = .right_top, .parent = .right_bottom },
            .offset = .{ .x = 0, .y = 10 },
            .z_index = z_index,
        },
    })({
        cl.text("Settings", Text.title.config(theme.text));

        group()({
            labelRow(ctx, "Scaling", scale_labels[draft.scale - Settings.min_scale]);
            slider(ctx, .ID("ScalingSlider"), &draft.scale, Settings.min_scale, Settings.max_scale, .{ .z_index = z_index + 1, .ticks = true });
        });

        group()({
            labelRow(ctx, "Volume", volume_labels[draft.volume]);
            slider(ctx, .ID("VolumeSlider"), &draft.volume, 0, Settings.max_volume, .{ .z_index = z_index + 1 });
        });

        cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow }, .child_alignment = .{ .y = .center } } })({
            cl.text("Theme", Text.body.config(theme.text));
            cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow } } })({});
            segmented(ctx, .ID("SchemePicker"), Scheme, &draft.scheme);
        });

        cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow }, .child_gap = 8, .child_alignment = .{ .x = .right } } })({
            if (button(ctx, .ID("SettingsCancel"), "Cancel", .{ .looks = theme.secondary })) choice = .cancel;
            if (button(ctx, .ID("SettingsSave"), "Save", .{ .looks = theme.primary })) choice = .save;
        });
    });
    return choice;
}

/// A setting's label and its control, closer together than the settings are to each other
inline fn group() fn (void) void {
    return cl.UI()(.{ .layout = .{ .direction = .top_to_bottom, .sizing = .{ .w = .grow }, .child_gap = 10 } });
}

/// A setting's name, with what it's set to on the right
fn labelRow(ctx: Context, name: []const u8, value: []const u8) void {
    cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow } } })({
        cl.text(name, Text.body.config(ctx.theme.text));
        cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow } } })({});
        cl.text(value, Text.body.config(ctx.theme.text));
    });
}

comptime {
    if (scale_labels.len != Settings.max_scale - Settings.min_scale + 1) @compileError("a label for every scale");
}

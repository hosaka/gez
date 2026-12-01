//! The settings, and the drop-down that edits them. A new scale, volume or theme shows (or
//! plays) while it's picked, before it's saved.

const std = @import("std");
const cl = @import("zclay");

const Context = @import("context.zig").Context;
const dropdown = @import("dropdown.zig");
const segmented = @import("segmented.zig").segmented;
const slider = @import("slider.zig").slider;
const Palette = @import("palette.zig").Palette;
const Scheme = @import("theme.zig").Scheme;
const Text = @import("theme.zig").Text;

pub const Settings = struct {
    /// screen pixels for each Game Boy pixel
    scale: u8 = 2,
    /// percent, of the sound's full swing
    volume: u8 = 50,
    scheme: Scheme = .light,
    palette: Palette = .dmg,

    pub const min_scale = 1;
    pub const max_scale = 6;
    pub const max_volume = 100;

    pub fn popoverId() cl.ElementId {
        return .ID("SettingsPopover");
    }

    /// The drop-down, editing these settings as its draft
    pub fn popover(self: *Settings, ctx: Context) dropdown.Choice {
        const theme = ctx.theme;
        var choice: dropdown.Choice = .none;
        dropdown.open(ctx, popoverId(), "Settings", 280)({
            group()({
                labelRow(ctx, "Scaling", scale_labels[self.scale - min_scale]);
                slider(ctx, .ID("ScalingSlider"), &self.scale, min_scale, max_scale, .{ .z_index = dropdown.z_index + 1, .ticks = true });
            });

            group()({
                labelRow(ctx, "Volume", volume_labels[self.volume]);
                slider(ctx, .ID("VolumeSlider"), &self.volume, 0, max_volume, .{ .z_index = dropdown.z_index + 1 });
            });

            cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow }, .child_alignment = .{ .y = .center } } })({
                cl.text("Theme", Text.body.config(theme.text));
                cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow } } })({});
                segmented(ctx, .ID("SchemePicker"), Scheme, &self.scheme);
            });

            cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow }, .child_alignment = .{ .y = .center } } })({
                cl.text("Palette", Text.body.config(theme.text));
                cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow } } })({});
                segmented(ctx, .ID("PalettePicker"), Palette, &self.palette);
            });

            choice = dropdown.footer(ctx, null, .ID("SettingsCancel"), .ID("SettingsSave"));
        });
        return choice;
    }
};

const scale_labels = [_][]const u8{ "1×", "2×", "3×", "4×", "5×", "6×" };

/// "0%" to "100%"
const volume_labels = blk: {
    @setEvalBranchQuota(100_000);
    var labels: [Settings.max_volume + 1][]const u8 = undefined;
    for (&labels, 0..) |*label, percent| label.* = std.fmt.comptimePrint("{d}%", .{percent});
    break :blk labels;
};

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

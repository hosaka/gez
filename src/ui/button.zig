//! A pill-shaped button with a text label, like the DMG's Start and Select.

const cl = @import("zclay");

const Context = @import("context.zig").Context;
const theme = @import("theme.zig");

pub const Size = enum {
    regular,
    small,

    pub fn height(self: Size) u16 {
        return switch (self) {
            .regular => 28,
            .small => 26,
        };
    }

    fn text(self: Size) theme.Text {
        return switch (self) {
            .regular => .body,
            .small => .small,
        };
    }
};

pub const Options = struct {
    looks: theme.ButtonLooks,
    size: Size = .regular,
    /// drawn held down, for a button whose popover is open
    selected: bool = false,
    /// at least this wide, for buttons lined up in a column, the label's centred in it
    width: ?f32 = null,
};

/// Returns true when it's clicked
pub fn button(ctx: Context, id: cl.ElementId, label: []const u8, options: Options) bool {
    const interaction = ctx.pointer.interact(id);
    const look = if (interaction.held or options.selected)
        options.looks.pressed
    else if (interaction.hovered)
        options.looks.hovered
    else
        options.looks.rest;

    const height = options.size.height();
    cl.UI()(.{
        .id = id,
        .layout = .{
            .sizing = .{ .w = if (options.width) |width| .fitMinMax(.{ .min = width }) else .fit, .h = .fixed(@floatFromInt(height)) },
            .padding = .axes(0, 12),
            .child_alignment = .{ .x = .center, .y = .center },
        },
        .background_color = look.fill,
        .corner_radius = .all(@floatFromInt(height / 2)),
        .border = .{ .color = look.edge, .width = .outside(1) },
    })({
        cl.text(label, ctx.text(options.size.text(), look.text));
    });
    return interaction.clicked;
}

//! A pill-shaped button with a text label, like the DMG's Start and Select, or with an icon, like
//! a music player's.

const cl = @import("zclay");

const Context = @import("context.zig").Context;
const Interaction = @import("pointer.zig").Interaction;
const theme = @import("theme.zig");
const Icon = @import("icon.zig").Icon;
const icon = @import("icon.zig");

pub const Size = enum {
    regular,
    small,
    /// for the one thing to do on a screen
    large,

    pub fn height(self: Size) u16 {
        return switch (self) {
            .regular => 28,
            .small => 26,
            .large => 33,
        };
    }

    /// The width of a button with an icon, so it's a pill like the others. It's the same width
    /// whatever the icon, so it doesn't change size when its icon does.
    fn iconWidth(self: Size) u16 {
        return switch (self) {
            .regular => 42,
            .small => 40,
            .large => 51,
        };
    }

    fn text(self: Size) theme.Text {
        return switch (self) {
            .regular => .body,
            .small => .small,
            .large => .title,
        };
    }
};

/// between a label and the ends of its button
pub const padding = 12;

pub const Options = struct {
    looks: theme.ButtonLooks,
    size: Size = .regular,
    /// drawn held down, for a button whose popover is open or that's switched on
    selected: bool = false,
    /// at least this wide, for buttons lined up in a column, the label's centred in it
    width: ?f32 = null,
    /// faded, and it can't be clicked
    disabled: bool = false,
};

/// Returns true when it's clicked
pub fn button(ctx: Context, id: cl.ElementId, label: []const u8, options: Options) bool {
    return frame(ctx, id, .{ .text = label }, options);
}

/// A pill with the icon in the middle. Returns true when it's clicked.
pub fn iconButton(ctx: Context, id: cl.ElementId, which: Icon, options: Options) bool {
    return frame(ctx, id, .{ .icon = which }, options);
}

const Content = union(enum) {
    text: []const u8,
    icon: Icon,
};

fn frame(ctx: Context, id: cl.ElementId, content: Content, options: Options) bool {
    const interaction: Interaction = if (options.disabled)
        .{ .hovered = false, .held = false, .clicked = false }
    else
        ctx.pointer.interact(id);
    var look = if (interaction.held or options.selected)
        options.looks.pressed
    else if (interaction.hovered)
        options.looks.hovered
    else
        options.looks.rest;
    if (options.disabled) look = .{ .fill = look.fill, .edge = theme.faded(look.edge), .text = theme.faded(look.text) };

    const height: f32 = @floatFromInt(options.size.height());
    cl.UI()(.{
        .id = id,
        .layout = switch (content) {
            .text => .{
                .sizing = .{ .w = if (options.width) |width| .fitMinMax(.{ .min = width }) else .fit, .h = .fixed(height) },
                .padding = .axes(0, padding),
                .child_alignment = .center,
            },
            .icon => .{ .sizing = .{ .w = .fixed(@floatFromInt(options.size.iconWidth())), .h = .fixed(height) }, .child_alignment = .center },
        },
        .background_color = look.fill,
        .corner_radius = .all(height / 2),
        .border = .{ .color = look.edge, .width = .outside(1) },
    })({
        const style = options.size.text();
        switch (content) {
            .text => |label| cl.text(label, ctx.text(style, look.text)),
            .icon => |which| icon.icon(which, icon.scaleFor(style.size(ctx.font_size)), look.text),
        }
    });
    return interaction.clicked;
}

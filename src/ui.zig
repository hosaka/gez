//! The window's UI: the Game Boy's screen in the middle, with a quiet rail along the top for
//! the cart's title and the emulator's controls. Its components are in ui/.

const cl = @import("zclay");

const Context = @import("ui/context.zig").Context;
const Pointer = @import("ui/pointer.zig");
const button = @import("ui/button.zig").button;
const screen = @import("ui/screen.zig").screen;
const Settings = @import("ui/settings.zig").Settings;
const popover = @import("ui/settings.zig").popover;
const popoverId = @import("ui/settings.zig").popoverId;

pub const Ui = @This();

/// The text styles, each a font to load at its size with its id
pub const Text = @import("ui/theme.zig").Text;

test {
    _ = @import("ui/theme.zig");
}

const rail_height = 44;

pub const Action = enum { load_rom, quit };

/// What the UI is showing this frame
pub const Frame = struct {
    width: f32,
    /// what the renderer draws the screen from, the PPU
    picture: *anyopaque,
    screen_width: u16,
    screen_height: u16,
    /// the inserted cart's, null for an empty slot
    cart_title: ?[]const u8,
    powered: bool,
    pointer: Pointer.State,
    /// Esc, it closes the popover
    cancel: bool,
};

pub const Output = struct {
    commands: []cl.RenderCommand,
    action: ?Action,
    /// the pointer's over a control, show it with the cursor
    pointing: bool,
};

settings: Settings = .{},
/// the settings being edited in the popover, null while it's closed
draft: ?Settings = null,
pointer: Pointer = .{},

/// Whether the UI has a use for Esc right now
pub fn wantsCancel(self: *const Ui) bool {
    return self.draft != null;
}

/// How loud to play, from 0 for silent to 1 for full. While the settings are open it's the one
/// being picked, so it's heard straight away.
pub fn volume(self: *const Ui) f32 {
    const percent: f32 = @floatFromInt(self.shown().volume);
    return percent / Settings.max_volume;
}

/// The settings to go by. While the popover's open that's its draft, so what's being picked
/// shows straight away.
fn shown(self: *const Ui) Settings {
    return self.draft orelse self.settings;
}

pub fn layout(self: *Ui, frame: Frame) Output {
    self.pointer.begin(frame.pointer);
    defer self.pointer.end();

    // the popover closes like Cancel with Esc or a click anywhere else
    if (self.draft != null) {
        const outside = frame.pointer.pressed and
            !cl.pointerOver(popoverId()) and !cl.pointerOver(settingsButtonId());
        if (frame.cancel or outside) self.draft = null;
    }

    const current = self.shown();
    const ctx: Context = .{ .theme = current.scheme.theme(), .pointer = &self.pointer };

    var action: ?Action = null;
    cl.beginLayout();
    cl.UI()(.{
        .id = .ID("Root"),
        .layout = .{ .sizing = .grow, .padding = .{ .top = rail_height }, .child_alignment = .center },
        .background_color = ctx.theme.background,
    })({
        if (screen(ctx, .{
            .picture = frame.picture,
            .width = frame.screen_width,
            .height = frame.screen_height,
            .scale = current.scale,
            .has_cart = frame.cart_title != null,
            .powered = frame.powered,
        })) action = .load_rom;

        if (self.rail(ctx, frame)) |rail_action| action = rail_action;
    });

    return .{
        .commands = cl.endLayout(),
        .action = action,
        .pointing = self.pointer.over_control,
    };
}

/// Floats over the top of the window, so that a screen too big for it goes under the rail
fn rail(self: *Ui, ctx: Context, frame: Frame) ?Action {
    var action: ?Action = null;
    cl.UI()(.{
        .id = .ID("Rail"),
        .layout = .{
            .sizing = .{ .w = .fixed(frame.width), .h = .fixed(rail_height) },
            .padding = .{ .left = 16, .right = 8 },
            .child_gap = 2,
            .child_alignment = .{ .y = .center },
        },
        .background_color = ctx.theme.background,
        .floating = .{ .attach_to = .to_parent, .z_index = 10 },
    })({
        cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow } } })({
            cl.text(frame.cart_title orelse "No ROM", Text.small.config(ctx.theme.text));
        });

        if (button(ctx, .ID("LoadRom"), "Load ROM", .{ .looks = ctx.theme.ghost })) action = .load_rom;

        // the popover hangs off this
        cl.UI()(.{ .id = .ID("SettingsAnchor") })({
            if (button(ctx, settingsButtonId(), "Settings", .{ .looks = ctx.theme.ghost, .selected = self.draft != null })) {
                self.draft = if (self.draft == null) self.settings else null;
            }
            if (self.draft) |*draft| switch (popover(ctx, draft)) {
                .none => {},
                .cancel => self.draft = null,
                .save => {
                    self.settings = draft.*;
                    self.draft = null;
                },
            };
        });

        if (button(ctx, .ID("Quit"), "Quit", .{ .looks = ctx.theme.ghost })) action = .quit;
    });
    return action;
}

fn settingsButtonId() cl.ElementId {
    return .ID("SettingsButton");
}

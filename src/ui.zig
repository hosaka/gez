//! The window's UI: the Game Boy's screen in the middle, with a quiet rail along the top for
//! the cart's title and the emulator's controls. Its components are in ui/.

const std = @import("std");
const cl = @import("zclay");

const Context = @import("ui/context.zig").Context;
const MeasureText = @import("ui/context.zig").MeasureText;
const Keys = @import("ui/keys.zig").Keys;
const Picker = @import("ui/picker.zig");
const Pointer = @import("ui/pointer.zig");
const button = @import("ui/button.zig").button;
const isRomName = @import("ui/listing.zig").isRomName;
const screen = @import("ui/screen.zig").screen;
const Settings = @import("ui/settings.zig").Settings;
const popover = @import("ui/settings.zig").popover;
const popoverId = @import("ui/settings.zig").popoverId;

pub const Ui = @This();

/// The text styles, each a font to load at its size with its id
pub const Text = @import("ui/theme.zig").Text;

test {
    _ = @import("ui/theme.zig");
    _ = @import("ui/listing.zig");
}

const rail_height = 44;
/// how long a notice stays in place of the cart's title
const notice_seconds = 5;

pub const Action = union(enum) {
    /// Load ROM was clicked, `openPicker` opens the picker
    open_picker,
    /// a ROM that was picked, or dropped on the window
    load: []const u8,
    quit,
};

/// What the UI is showing this frame
pub const Frame = struct {
    width: f32,
    height: f32,
    /// seconds, from any start
    now: f64,
    /// what the renderer draws the screen from, the PPU
    picture: *anyopaque,
    screen_width: u16,
    screen_height: u16,
    /// the inserted cart's, null for an empty slot
    cart_title: ?[]const u8,
    powered: bool,
    /// a file's being dragged over the window
    dropping: bool,
    pointer: Pointer.State,
    keys: Keys,
    measure_text: MeasureText,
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
picker: ?Picker = null,
/// where the picker was when it was closed, it opens there again
picker_directory: ?[]u8 = null,
/// the ROM to load, picked or dropped, for `Action.load`
rom_path: [std.fs.max_path_bytes]u8 = undefined,
/// a ROM that was dropped since the last frame, in `rom_path`
dropped: ?[]const u8 = null,
notice: [160]u8 = undefined,
notice_len: usize = 0,
notice_until: f64 = 0,
pointer: Pointer = .{},

pub fn deinit(self: *Ui, gpa: std.mem.Allocator) void {
    self.closePicker();
    if (self.picker_directory) |directory| gpa.free(directory);
}

/// Whether the UI has a use for Esc right now
pub fn wantsCancel(self: *const Ui) bool {
    return self.draft != null or self.picker != null;
}

/// Whether the keyboard's the UI's, and not the Game Boy's
pub fn capturesKeys(self: *const Ui) bool {
    return self.picker != null;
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

/// Opens the ROM picker where it was last closed, or at `directory` the first time
pub fn openPicker(self: *Ui, gpa: std.mem.Allocator, io: std.Io, directory: []const u8) !void {
    if (self.picker != null) return;
    self.draft = null;
    self.picker = try .open(gpa, io, self.picker_directory orelse directory);
}

/// Only between frames, the last one's render commands point into the picker's listing
fn closePicker(self: *Ui) void {
    const picker = &(self.picker orelse return);
    if (picker.gpa.dupe(u8, picker.directory())) |directory| {
        if (self.picker_directory) |old| picker.gpa.free(old);
        self.picker_directory = directory;
    } else |_| {}
    picker.deinit();
    self.picker = null;
}

/// A file dropped on the window, between frames. A ROM comes back from the next `layout` as
/// `Action.load`, anything else gets a notice saying why not.
pub fn drop(self: *Ui, now: f64, path: []const u8) void {
    if (!isRomName(path)) {
        return self.notify(now, "Can't load {s}, it isn't a .gb or .gbc file", .{std.fs.path.basename(path)});
    }
    if (path.len > self.rom_path.len) {
        return self.notify(now, "Can't load {s}, its path is too long", .{std.fs.path.basename(path)});
    }
    @memcpy(self.rom_path[0..path.len], path);
    self.dropped = self.rom_path[0..path.len];
    self.closePicker();
}

/// Shows a message in place of the cart's title for a few seconds
pub fn notify(self: *Ui, now: f64, comptime format: []const u8, args: anytype) void {
    const message = std.fmt.bufPrint(&self.notice, format, args) catch blk: {
        const cut = "…";
        @memcpy(self.notice[self.notice.len - cut.len ..], cut);
        break :blk &self.notice;
    };
    self.notice_len = message.len;
    self.notice_until = now + notice_seconds;
}

pub fn layout(self: *Ui, frame: Frame) Output {
    self.pointer.begin(frame.pointer);
    defer self.pointer.end();
    var action: ?Action = null;

    if (self.dropped) |path| {
        action = .{ .load = path };
        self.dropped = null;
    }

    // the picker acts on what happened since the last frame before anything's declared
    if (self.picker) |*picker| switch (picker.update(frame.keys, &self.rom_path)) {
        .none => {},
        .close => self.closePicker(),
        .pick => |path| {
            action = .{ .load = path };
            self.closePicker();
        },
    };

    // the popover closes like Cancel with Esc or a click anywhere else
    if (self.draft != null) {
        const outside = frame.pointer.pressed and
            !cl.pointerOver(popoverId()) and !cl.pointerOver(settingsButtonId());
        if (frame.keys.escape or outside) self.draft = null;
    }

    const current = self.shown();
    const ctx: Context = .{
        .theme = current.scheme.theme(),
        .pointer = &self.pointer,
        .measure_text = frame.measure_text,
    };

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
            .dropping = frame.dropping,
        })) action = .open_picker;

        if (self.rail(ctx, frame)) |rail_action| action = rail_action;

        if (self.picker) |*picker| picker.panel(ctx, .{ .w = frame.width, .h = frame.height });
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
        cl.UI()(.{ .layout = .{ .sizing = .{ .w = .grow } }, .clip = .{ .horizontal = true } })({
            const title = if (frame.now < self.notice_until)
                self.notice[0..self.notice_len]
            else
                frame.cart_title orelse "No ROM";
            cl.text(title, Text.small.config(ctx.theme.text));
        });

        if (button(ctx, .ID("LoadRom"), "Load ROM", .{ .looks = ctx.theme.ghost, .selected = self.picker != null })) {
            action = .open_picker;
        }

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

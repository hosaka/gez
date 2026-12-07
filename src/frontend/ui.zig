//! The window's UI: the Game Boy's screen in the middle, with a quiet rail along the top. On its
//! left the cart's title and the buttons that play it, like a music player's, and on its right
//! the emulator's own controls. Its components are in ui/.

const std = @import("std");
const builtin = @import("builtin");
const cl = @import("zclay");

const Context = @import("ui/context.zig").Context;
const MeasureText = @import("ui/context.zig").MeasureText;
pub const Keys = @import("ui/keys.zig").Keys;
const Picker = @import("ui/picker.zig");
const Pointer = @import("ui/pointer.zig");
const button = @import("ui/button.zig").button;
const button_padding = @import("ui/button.zig").padding;
const ButtonSize = @import("ui/button.zig").Size;
const iconButton = @import("ui/button.zig").iconButton;
const menuItem = @import("ui/button.zig").menuItem;
const buttonWidth = @import("ui/button.zig").buttonWidth;
const dropdown = @import("ui/dropdown.zig");
const Icon = @import("ui/icon.zig").Icon;
const ellipsis = @import("ui/ellipsis.zig");
const isRomName = @import("ui/listing.zig").isRomName;
const joypad = @import("ui/joypad.zig");
const mascot = @import("ui/mascot.zig");
const screen = @import("ui/screen.zig");
pub const Settings = @import("ui/settings.zig");
const Controls = @import("ui/controls.zig");
const CartDetails = @import("ui/cart.zig").CartDetails;
const Button = @import("gez").Button;
const Cart = @import("gez").Cart;
const Bindings = @import("input/bindings.zig").Bindings;
const Key = @import("input/bindings.zig").Key;
const Command = @import("input/bindings.zig").Command;
const InputMap = @import("input/bindings.zig").InputMap;
const KeyName = @import("input/bindings.zig").KeyName;
const PadBindings = @import("input/bindings.zig").PadBindings;
const PadButton = @import("input/bindings.zig").PadButton;
const PadButtonName = @import("input/bindings.zig").PadButtonName;
const Shortcuts = @import("input/bindings.zig").Shortcuts;
const Color = @import("ui/theme.zig").Color;
const Themes = @import("ui/theme.zig").Themes;
const Variants = @import("ui/theme.zig").Variants;

pub const Ui = @This();

/// The text styles, each a font to load at its size with its id
pub const Text = @import("ui/theme.zig").Text;

test {
    _ = @import("ui/theme.zig");
    _ = @import("ui/listing.zig");
    _ = @import("ui/controls.zig");
    _ = @import("ui/licensees.zig");
    _ = @import("ui/screen.zig");
    _ = @import("ui/dropdown.zig");
    _ = @import("ui/icon.zig");
    _ = @import("ui/ellipsis.zig");
    _ = @import("ui/mascot.zig");
}

const rail_height = 44;
const rail_padding = 8;
const rail_gap = 2;
const player_gap = 4;
/// the cart's title's, wide enough for all 16 of a title's characters at the default font size
const title_width = 190;
/// how long a notice stays in place of the cart's title
const notice_seconds = 5;

pub const Action = union(enum) {
    /// Open ROM was clicked, on the rail or the empty screen, `openPicker` opens the picker
    open_picker,
    /// a ROM that was picked, or dropped on the window
    load: []const u8,
    /// Add ROM was clicked in the picker, for the platform's file dialog
    open_file_dialog,
    /// Reset was clicked, the console's switched off and on again
    reset,
    /// Play/Pause was clicked, the emulator stops or carries on
    pause,
    /// Fast Forward was clicked, the emulator runs as fast as it can or goes back to normal speed
    fast_forward,
    /// the settings or the controls were saved, they're written to the config
    save_config,
    quit,
};

/// What the UI is showing this frame
pub const Insets = @import("ui/context.zig").Insets;

pub const Frame = struct {
    width: f32,
    height: f32,
    insets: Insets = .{},
    /// seconds, from any start
    now: f64,
    /// what the renderer draws the screen from, its screen texture
    picture: *anyopaque,
    screen_width: u16,
    screen_height: u16,
    /// null for an empty slot
    cart: ?*const Cart,
    powered: bool,
    /// the emulator's stopped on the frame it's showing
    paused: bool,
    /// the emulator's running as fast as it can
    fast_forward: bool,
    /// a file's being dragged over the window
    dropping: bool,
    pointer: Pointer.State,
    keys: Keys,
    /// one of the keys pressed since the last frame, for a control waiting for its key
    key_pressed: ?Key,
    /// the same but not Ctrl, for a shortcut waiting for its key, as it goes down with Ctrl
    shortcut_key: ?Key,
    key_name: KeyName,
    /// one of the gamepads' buttons pressed since the last frame, for a control waiting for one
    pad_pressed: ?PadButton,
    /// the connected gamepads' names, they all play with the same buttons. The controls open on
    /// the gamepad's while there's one.
    pads: []const []const u8,
    pad_button_name: PadButtonName,
    measure_text: MeasureText,
    /// the desktop prefers dark, the System theme follows it
    prefers_dark: bool = false,
    pixel_ratio: f32 = 1,
    /// the Game Boy's buttons that are down, for the joypad to show
    held: std.EnumSet(Button) = .empty,
};

/// What the platform gez runs on has
pub const Platform = struct {
    /// Quit's on the rail
    can_quit: bool = true,
    /// the picker's, with Add ROM if it has a file dialog
    picker: Picker.Options = .{},
    joypad: bool = false,

    /// Quit's only there with something to quit, and the debug view only in debug builds
    pub fn commands(self: Platform) std.EnumSet(Command) {
        var all: std.EnumSet(Command) = .full;
        all.setPresent(.quit, self.can_quit);
        all.setPresent(.debug, builtin.mode == .debug);
        return all;
    }
};

pub const Output = struct {
    commands: []cl.RenderCommand,
    action: ?Action,
    /// the pointer's over a control, show it with the cursor
    pointing: bool,
};

platform: Platform = .{},
settings: Settings = .{},
/// the settings being edited in the popover, null while it's closed
draft: ?Settings = null,
/// what unmuting goes back to, the volume from before it was muted
unmuted_volume: u8 = (Settings{}).volume,
/// the themes next to the config, to pick from as well as the default one
themes: Themes = .{},
/// the font files in the resources, to pick from as well as the built-in one
fonts: []const []const u8 = &.{},
/// the settings' list that's showing, of themes or fonts
open_list: ?Settings.List = null,
/// which key plays each of the Game Boy's buttons
bindings: Bindings,
/// which of the gamepad's buttons plays each of the Game Boy's
pad_bindings: PadBindings,
/// which key, with Ctrl, does each of gez's own commands
shortcuts: Shortcuts,
/// what Reset in the controls puts back
defaults: InputMap,
/// the controls being edited in their drop-down, null while it's closed
controls: ?Controls = null,
/// the cart's header in the drop-down from its title, null while it's closed
cart_details: ?CartDetails = null,
/// the menu with what's at the end of the rail, when there isn't room for it, is open
rail_menu_open: bool = false,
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
/// the cart's title, cut short to fit if it has to be
title_label: [32]u8 = undefined,
pointer: Pointer = .{},
/// what the screen was drawn at in the last frame, rounded up to a whole scale of the layout's,
/// where a screen that fits the window rescales from
screen_scale: u16 = Settings.min_scale,

pub fn deinit(self: *Ui, gpa: std.mem.Allocator) void {
    self.closePicker();
    if (self.picker_directory) |directory| gpa.free(directory);
}

/// Whether the UI is capturing the keys and the Gameboy itself.
pub fn closable(self: *const Ui) bool {
    return self.picker != null or self.cart_details != null or self.rail_menu_open or self.draft != null or self.controls != null;
}

pub fn capturesKeys(self: *const Ui) bool {
    return self.picker != null or self.controls != null;
}

/// Whether one of the controls is waiting to take the next key that's pressed, whatever it is
pub fn waitingForKey(self: *const Ui) bool {
    const controls = self.controls orelse return false;
    return controls.waiting != null;
}

/// Whether gez takes `key` pressed with Ctrl, for a platform with shortcuts of its own on the
/// others
pub fn takesShortcut(self: *const Ui, key: Key) bool {
    if (self.waitingForKey()) return true;
    var commands = self.platform.commands().iterator();
    while (commands.next()) |which| if (self.shortcuts.get(which) == key) return true;
    return false;
}

test "gez takes the shortcuts the platform has commands for, and any while a key's waiting for one" {
    var ui = testUi();
    const quit = 'Q';
    const pause = 'P';
    ui.shortcuts.set(.quit, quit);
    ui.shortcuts.set(.pause, pause);
    try std.testing.expect(ui.takesShortcut(quit));
    try std.testing.expect(!ui.takesShortcut('K'));

    ui.platform.can_quit = false;
    try std.testing.expect(!ui.takesShortcut(quit));
    try std.testing.expect(ui.takesShortcut(pause));

    ui.controls = .{ .bindings = ui.bindings, .pad_bindings = ui.pad_bindings, .shortcuts = ui.shortcuts, .waiting = .{ .command = .pause } };
    try std.testing.expect(ui.takesShortcut(quit));
}

/// How loud to play, from 0 for silent to 1 for full. While the settings are open it's the one
/// being picked, so it's heard straight away.
pub fn volume(self: *const Ui) f32 {
    const percent: f32 = @floatFromInt(self.shown().volume);
    return percent / Settings.max_volume;
}

/// Whether the volume's at 0, in the settings or while it's being picked
pub fn muted(self: *const Ui) bool {
    return self.shown().volume == 0;
}

/// Mutes, or unmutes back to the volume from before. While the settings are open it's the volume
/// being picked, so the slider shows it.
pub fn toggleMute(self: *Ui) void {
    const settings = if (self.draft) |*draft| draft else &self.settings;
    if (settings.volume == 0) {
        settings.volume = self.unmuted_volume;
    } else {
        self.unmuted_volume = settings.volume;
        settings.volume = 0;
    }
}

pub fn touched(self: *const Ui, fingers: []const [2]f32) std.EnumSet(Button) {
    return if (self.platform.joypad) joypad.touched(fingers) else .empty;
}

/// Makes the screen a scale bigger or smaller.
pub fn rescale(self: *Ui, direction: enum { up, down }) void {
    const settings = if (self.draft) |*draft| draft else &self.settings;
    switch (direction) {
        .up => if (settings.scale < Settings.fit) {
            settings.scale += 1;
        },
        .down => {
            // in a big window it's past the biggest scale there is
            const from = if (settings.fitsWindow()) @min(self.screen_scale, Settings.fit) else settings.scale;
            if (from > Settings.min_scale) settings.scale = @intCast(from - 1);
        },
    }
}

test "rescaling steps the scale, and past the biggest it fits the window" {
    var ui = testUi();
    ui.settings.scale = Settings.max_scale - 1;
    ui.rescale(.up);
    try std.testing.expectEqual(Settings.max_scale, ui.settings.scale);
    ui.rescale(.up);
    try std.testing.expect(ui.settings.fitsWindow());
    ui.rescale(.up);
    try std.testing.expect(ui.settings.fitsWindow());

    ui.settings.scale = Settings.min_scale + 1;
    ui.rescale(.down);
    try std.testing.expectEqual(Settings.min_scale, ui.settings.scale);
    ui.rescale(.down);
    try std.testing.expectEqual(Settings.min_scale, ui.settings.scale);
}

test "rescaling down from fitting the window picks the next scale smaller than the one it's at" {
    var ui = testUi();
    ui.screen_scale = 3;
    ui.rescale(.down);
    try std.testing.expectEqual(2, ui.settings.scale);

    // a big window fits more than the biggest scale there is
    ui.settings.scale = Settings.fit;
    ui.screen_scale = Settings.max_scale + 3;
    ui.rescale(.down);
    try std.testing.expectEqual(Settings.max_scale, ui.settings.scale);

    // there's none smaller, it stays fitting the window
    ui.settings.scale = Settings.fit;
    ui.screen_scale = Settings.min_scale;
    ui.rescale(.down);
    try std.testing.expect(ui.settings.fitsWindow());
}

test "rescaling while the settings are open changes the draft" {
    var ui = testUi();
    ui.draft = ui.settings;
    ui.screen_scale = 3;
    ui.rescale(.down);
    try std.testing.expect(ui.settings.fitsWindow());
    try std.testing.expectEqual(2, ui.draft.?.scale);
}

/// The Game Boy's shades in the palette's colours, lightest first, for the renderer. While the
/// settings are open it's the one being picked.
/// The font to draw text in, and the body text's size. While the settings are open it's the one
/// being picked.
pub const Font = struct {
    /// one of `fonts`, null for the built-in one
    file: ?[]const u8,
    size: u16,

    pub fn eql(a: Font, b: Font) bool {
        if (a.size != b.size) return false;
        const a_file = a.file orelse return b.file == null;
        const b_file = b.file orelse return false;
        return std.mem.eql(u8, a_file, b_file);
    }
};

pub fn font(self: *const Ui) Font {
    const shown_settings = self.shown();
    return .{ .file = shown_settings.font, .size = shown_settings.font_size };
}

pub fn shades(self: *const Ui) [4]Color {
    return self.shown().palette.shades();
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
    self.controls = null;
    self.cart_details = null;
    self.rail_menu_open = false;
    self.picker = try .open(gpa, io, self.picker_directory orelse directory, self.platform.picker);
}

/// Where the picker is, or was last
pub fn pickerDirectory(self: *const Ui) ?[]const u8 {
    if (self.picker) |*picker| return picker.directory();
    return self.picker_directory;
}

test "the picker's directory is where it is while it's open, and where it was once it's closed" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "roms", .default_dir);
    const path = try std.fs.path.join(allocator, &.{ ".zig-cache", "tmp", &tmp.sub_path });
    defer allocator.free(path);

    var ui = testUi();
    defer ui.deinit(allocator);
    try std.testing.expectEqual(null, ui.pickerDirectory());

    // into the folder, the first thing in it
    try ui.openPicker(allocator, io, path);
    try std.testing.expectEqual(.none, ui.picker.?.update(.{ .enter = true }, &ui.rom_path));
    const there = try allocator.dupe(u8, ui.picker.?.directory());
    defer allocator.free(there);
    try std.testing.expectEqualStrings("roms", std.fs.path.basename(there));
    try std.testing.expectEqualStrings(there, ui.pickerDirectory().?);

    ui.closePicker();
    try std.testing.expectEqualStrings(there, ui.pickerDirectory().?);
}

test "the picker doesn't go up out of the platform's top directory" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "roms", .default_dir);
    const path = try std.fs.path.join(allocator, &.{ ".zig-cache", "tmp", &tmp.sub_path });
    defer allocator.free(path);

    var ui = testUi();
    defer ui.deinit(allocator);
    ui.platform.picker.top = path;
    try ui.openPicker(allocator, io, path);

    // it's showing the top, without a way up, so it starts on the folder in it
    _ = ui.picker.?.update(.{ .enter = true }, &ui.rom_path);
    try std.testing.expectEqualStrings("roms", std.fs.path.basename(ui.pickerDirectory().?));
    _ = ui.picker.?.update(.{ .left = true }, &ui.rom_path);
    try std.testing.expectEqualStrings(path, ui.pickerDirectory().?);
    _ = ui.picker.?.update(.{ .left = true }, &ui.rom_path);
    try std.testing.expectEqualStrings(path, ui.pickerDirectory().?);
}

test "Add ROM in the picker with a file dialog, and asks for it with the picker still open" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    var ui = testUi();
    defer ui.deinit(allocator);

    try ui.openPicker(allocator, io, ".");
    try std.testing.expect(!drawsText(ui.layout(testFrame(null)).commands, "Add ROM"));
    ui.closePicker();

    ui.platform.picker.file_dialog = true;
    try ui.openPicker(allocator, io, ".");
    try std.testing.expect(drawsText(ui.layout(testFrame(null)).commands, "Add ROM"));
    // the click's acted on at the start of the next frame, like the picker's others
    _ = click(&ui, testFrame(null), Picker.fileDialogButtonId());
    const action = ui.layout(testFrame(null)).action;
    try std.testing.expect(action != null and action.? == .open_file_dialog);
    try std.testing.expect(ui.picker != null);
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

/// Shows a message on the rail for a few seconds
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
        // it stays open for a ROM that's already there, should the file dialog be cancelled
        .file_dialog => action = .open_file_dialog,
    };

    // the drop-downs close like Cancel with Esc or a click anywhere else, the cart's when it's
    // ejected too
    if (self.cart_details != null) {
        const outside = clickedOutside(frame, CartDetails.popoverId(), cartButtonId());
        if (frame.keys.escape or outside or frame.cart == null) self.cart_details = null;
    }
    if (self.rail_menu_open) {
        if (frame.keys.escape or clickedOutside(frame, railMenuId(), moreButtonId())) self.rail_menu_open = false;
    }
    if (self.draft != null) {
        // its lists hang out of it, and the volume button mutes what's being picked
        const outside = clickedOutside(frame, Settings.popoverId(), settingsButtonId()) and
            !cl.pointerOver(moreButtonId()) and
            !cl.pointerOver(Settings.listId()) and !cl.pointerOver(volumeButtonId());
        if (frame.keys.escape or outside) self.draft = null;
    }
    if (self.controls) |*controls| {
        // the list of devices can hang out of it
        const outside = clickedOutside(frame, Controls.popoverId(), controlsButtonId()) and
            !cl.pointerOver(moreButtonId()) and !cl.pointerOver(Controls.deviceListId());
        if (controls.waiting != null and !outside) {
            // what's waiting for its key gets the next one, Esc stops it waiting
            if (frame.keys.escape) {
                controls.waiting = null;
            } else switch (controls.waiting.?) {
                .button => if (frame.key_pressed) |key| controls.bind(key),
                .command => if (frame.shortcut_key) |key| controls.bind(key),
                .pad_button => if (frame.pad_pressed) |pad_button| controls.bindPad(pad_button),
            }
        } else if (frame.keys.escape or outside) {
            self.controls = null;
        }
    }

    const current = self.shown();
    const variants = self.themes.find(current.theme) orelse &Variants.default;
    const ctx: Context = .{
        .window = .{ .w = frame.width, .h = frame.height },
        .insets = frame.insets,
        .theme = variants.get(current.scheme.isDark(frame.prefers_dark)),
        .lcd = current.palette.shades(),
        .font_size = current.font_size,
        .pointer = &self.pointer,
        .measure_text = frame.measure_text,
    };
    const area = ctx.area();
    const pad: ?joypad.Place = if (self.platform.joypad) joypad.place(.{ .w = area.width, .h = area.height }) else null;
    const screen_area: cl.Dimensions = .{
        .w = area.width - @as(f32, if (pad == .beside) 2 * joypad.width_beside else 0),
        .h = area.height - rail_height - @as(f32, if (pad == .below) joypad.height_below else 0),
    };
    const screen_pixels = if (current.fitsWindow())
        screen.fit(screen_area, frame.screen_width, frame.screen_height, frame.pixel_ratio)
    else
        screen.atScale(current.scale, frame.pixel_ratio);
    self.screen_scale = @intFromFloat(@ceil(@as(f32, @floatFromInt(screen_pixels)) / frame.pixel_ratio));

    cl.beginLayout();
    cl.UI()(.{
        .id = .ID("Root"),
        .layout = .{
            .sizing = .grow,
            .padding = .{
                .left = frame.insets.left,
                .right = frame.insets.right,
                .top = frame.insets.top + rail_height + @as(u16, if (pad == .below) screen.margin else 0),
                .bottom = frame.insets.bottom,
            },
            .child_alignment = .center,
            .direction = if (pad == .below) .top_to_bottom else .left_to_right,
        },
        .background_color = ctx.theme.background,
    })({
        if (pad == .beside) joypad.beside(ctx, .left, frame.held);
        cl.UI()(.{ .layout = .{ .sizing = if (pad == .beside) .grow else .{}, .child_alignment = .center } })({
            if (screen.screen(ctx, .{
                .picture = frame.picture,
                .width = frame.screen_width,
                .height = frame.screen_height,
                .scale = screen_pixels,
                .pixel_ratio = frame.pixel_ratio,
                .has_cart = frame.cart != null,
                .powered = frame.powered,
                .dropping = frame.dropping,
            })) action = .open_picker;
        });
        if (pad) |at| switch (at) {
            .below => joypad.below(ctx, frame.held),
            .beside => joypad.beside(ctx, .right, frame.held),
        };

        if (self.rail(ctx, frame)) |rail_action| action = rail_action;

        if (self.picker) |*picker| picker.panel(ctx);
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
    const fit = self.railFit(ctx);
    const area = ctx.area();
    cl.UI()(.{
        .id = railId(),
        .layout = .{
            .sizing = .{ .w = .fixed(area.width), .h = .fixed(rail_height) },
            .padding = .{ .left = rail_padding, .right = rail_padding },
            .child_gap = rail_gap,
            .child_alignment = .{ .y = .center },
        },
        .background_color = ctx.theme.background,
        .floating = .{ .attach_to = .to_parent, .offset = .{ .x = area.x, .y = area.y }, .z_index = 10 },
    })({
        if (self.player(ctx, frame, fit.title_width)) |player_action| action = player_action;

        // a notice in the room that's left, or below the rail when there isn't enough
        const notice: ?[]const u8 = if (frame.now < self.notice_until) self.notice[0..self.notice_len] else null;
        const notice_fits = if (notice) |text| fitsOnRail(ctx, text) else true;
        cl.UI()(.{
            .id = noticeRoomId(),
            .layout = .{ .sizing = .{ .w = .grow }, .child_alignment = .{ .y = .center } },
            .clip = .{ .horizontal = true },
        })({
            if (notice) |text| if (notice_fits) railText(ctx, text) else noticeBelowRail(ctx, text);
        });

        if (fit.menu) {
            if (self.railMenu(ctx, frame)) |menu_action| action = menu_action;
        } else {
            self.rail_menu_open = false;
            if (self.railEnd(ctx, frame)) |end_action| action = end_action;
        }
    });
    return action;
}

/// What's at the end of the rail, as buttons or in the menu when there isn't room for them
const EndItem = enum {
    controls,
    settings,
    quit,

    fn label(self: EndItem) []const u8 {
        return switch (self) {
            .controls => "Controls",
            .settings => "Settings",
            .quit => "Quit",
        };
    }

    fn menuItemId(self: EndItem) cl.ElementId {
        return .IDI("RailMenuItem", @backingInt(self));
    }
};

fn endItems(self: *const Ui) []const EndItem {
    return if (self.platform.can_quit) &.{ .controls, .settings, .quit } else &.{ .controls, .settings };
}

const RailFit = struct {
    title_width: f32,
    /// what's at the end of the rail is in a menu, there isn't room for it
    menu: bool,
};

/// The player's buttons stay on the rail, as they're what's used most. What's at its end goes in
/// the menu before the title's cut short, and the title's as wide as it can be, up to
/// `title_width`.
fn railFit(self: *const Ui, ctx: Context) RailFit {
    // the notice can be left without any
    const room = ctx.area().width - 2 * rail_padding - 2 * rail_gap;
    const icon: f32 = @floatFromInt(ButtonSize.small.iconWidth());
    // Open ROM, and the four buttons after the title
    const player_buttons = 5 * (icon + player_gap);
    const title = ctx.scaled(title_width);
    var end: f32 = 0;
    for (self.endItems()) |item| end += buttonWidth(ctx, item.label(), .regular) + rail_gap;
    if (room >= player_buttons + title + end - rail_gap) return .{ .title_width = title, .menu = false };
    const menu_button: f32 = @floatFromInt(ButtonSize.regular.iconWidth());
    return .{ .title_width = std.math.clamp(room - player_buttons - menu_button, icon, title), .menu = true };
}

/// gez's own buttons, at the end of the rail. The drop-downs hang off them.
fn railEnd(self: *Ui, ctx: Context, frame: Frame) ?Action {
    var action: ?Action = null;
    cl.UI()(.{ .id = controlsAnchorId() })({
        if (button(ctx, controlsButtonId(), EndItem.controls.label(), .{ .looks = ctx.theme.ghost, .selected = self.controls != null })) {
            self.toggleControls(frame);
        }
        if (self.controlsPopover(ctx, frame, controlsAnchorId())) |popover_action| action = popover_action;
    });

    cl.UI()(.{ .id = settingsAnchorId() })({
        if (button(ctx, settingsButtonId(), EndItem.settings.label(), .{ .looks = ctx.theme.ghost, .selected = self.draft != null })) {
            self.toggleSettings();
        }
        if (self.settingsPopover(ctx, settingsAnchorId())) |popover_action| action = popover_action;
    });

    if (self.platform.can_quit) if (button(ctx, .ID("Quit"), EndItem.quit.label(), .{ .looks = ctx.theme.ghost })) {
        action = .quit;
    };
    return action;
}

/// In place of the end of the rail when there isn't room for it, with the drop-downs hanging off
/// the menu's button. The menu closes once something's picked.
fn railMenu(self: *Ui, ctx: Context, frame: Frame) ?Action {
    var action: ?Action = null;
    cl.UI()(.{ .id = railMenuAnchorId() })({
        const dropped = self.controls != null or self.draft != null;
        if (iconButton(ctx, moreButtonId(), .more, .{ .looks = ctx.theme.ghost, .selected = self.rail_menu_open or dropped })) {
            // like the button it's in place of, it closes the drop-down that's open
            if (dropped) {
                self.controls = null;
                self.draft = null;
            } else self.rail_menu_open = !self.rail_menu_open;
        }

        if (self.rail_menu_open) dropdown.menu(ctx, railMenuId(), railMenuAnchorId())({
            for (self.endItems()) |item| if (menuItem(ctx, item.menuItemId(), item.label(), .{ .looks = ctx.theme.ghost })) {
                self.rail_menu_open = false;
                switch (item) {
                    .controls => self.toggleControls(frame),
                    .settings => self.toggleSettings(),
                    .quit => action = .quit,
                }
            };
        });

        if (self.controlsPopover(ctx, frame, railMenuAnchorId())) |popover_action| action = popover_action;
        if (self.settingsPopover(ctx, railMenuAnchorId())) |popover_action| action = popover_action;
    });
    return action;
}

fn toggleControls(self: *Ui, frame: Frame) void {
    self.controls = if (self.controls == null) .{
        .bindings = self.bindings,
        .pad_bindings = self.pad_bindings,
        .shortcuts = self.shortcuts,
        // whichever's being played with
        .device = if (frame.pads.len > 0) .gamepad else .keyboard,
        .has = self.platform.commands(),
    } else null;
}

fn toggleSettings(self: *Ui) void {
    self.draft = if (self.draft == null) self.settings else null;
    self.open_list = null;
}

fn controlsPopover(self: *Ui, ctx: Context, frame: Frame, anchor: cl.ElementId) ?Action {
    const controls = if (self.controls) |*controls| controls else return null;
    switch (controls.popover(ctx, anchor, .{ .key = frame.key_name, .pad_button = frame.pad_button_name }, frame.pads, self.defaults)) {
        // Reset's put them back in the draft
        .none, .reset => {},
        .cancel => self.controls = null,
        .save => {
            self.bindings = controls.bindings;
            self.pad_bindings = controls.pad_bindings;
            self.shortcuts = controls.shortcuts;
            self.controls = null;
            return .save_config;
        },
    }
    return null;
}

fn settingsPopover(self: *Ui, ctx: Context, anchor: cl.ElementId) ?Action {
    const draft = if (self.draft) |*draft| draft else return null;
    switch (draft.popover(ctx, anchor, .{ .themes = self.themes.names, .fonts = self.fonts }, &self.open_list)) {
        // Reset's put them back in the draft
        .none, .reset => {},
        .cancel => self.draft = null,
        .save => {
            // muted with the slider, unmuting goes back to the volume that was saved
            if (draft.volume != 0) self.unmuted_volume = draft.volume;
            self.settings = draft.*;
            self.draft = null;
            return .save_config;
        },
    }
    return null;
}

/// Open ROM, then the cart's title like a music player's track, with Reset, the volume,
/// Play/Pause and Fast Forward after it. The title opens the cart's details. With the slot empty
/// there's nothing to play, but a ROM can be opened, and it can be muted before it is.
fn player(self: *Ui, ctx: Context, frame: Frame, width: f32) ?Action {
    var action: ?Action = null;
    const empty = frame.cart == null;
    cl.UI()(.{ .layout = .{ .child_gap = player_gap, .child_alignment = .{ .y = .center } } })({
        // like on a Game Boy, the cart that's in comes out before another goes in
        if (iconButton(ctx, .ID("OpenRom"), if (empty) .insert else .eject, .{
            .looks = ctx.theme.ghost,
            .size = .small,
            .selected = self.picker != null,
        })) action = .open_picker;
        // the cart's drop-down hangs off its title, homebrew sometimes leaves it empty
        cl.UI()(.{ .id = CartDetails.anchorId() })({
            const title = if (frame.cart) |cart| if (cart.title().len == 0) "Untitled" else cart.title() else "No ROM";
            var config = ctx.text(.small, ctx.theme.text);
            const label = ellipsis.fit(ctx.measure_text, &config, title, width - 2 * button_padding, &self.title_label);
            if (button(ctx, cartButtonId(), label, .{
                .looks = ctx.theme.secondary,
                .size = .small,
                .width = width,
                .selected = self.cart_details != null,
                .disabled = empty,
            })) {
                self.cart_details = if (self.cart_details == null) .{} else null;
            }
            if (frame.cart) |cart| if (self.cart_details) |*details| details.popover(ctx, cart);
        });

        // back to the start, like a music player's
        if (iconButton(ctx, .ID("Reset"), .reset, .{
            .looks = ctx.theme.ghost,
            .size = .small,
            .disabled = empty,
        })) action = .reset;
        // what it is, unlike Play/Pause, as a volume button goes
        if (iconButton(ctx, volumeButtonId(), if (self.muted()) .muted else .volume, .{
            .looks = ctx.theme.ghost,
            .size = .small,
        })) self.toggleMute();
        // what it'd do, Play while it's paused
        if (iconButton(ctx, .ID("PlayPause"), if (frame.paused) .play else .pause, .{
            .looks = ctx.theme.ghost,
            .size = .small,
            .disabled = empty,
        })) action = .pause;
        if (iconButton(ctx, .ID("FastForward"), .fast_forward, .{
            .looks = ctx.theme.ghost,
            .size = .small,
            .selected = frame.fast_forward,
            .disabled = empty,
        })) action = .fast_forward;
    });
    return action;
}

/// Text on the rail where a button might be, lined up with the button's label
fn railText(ctx: Context, text: []const u8) void {
    cl.UI()(.{ .layout = .{ .padding = .{ .left = button_padding } } })({
        cl.text(text, ctx.text(.small, ctx.theme.text));
    });
}

/// Whether there's room for the text on the rail, as there was in the last frame, so before the
/// room's declared in this one
fn fitsOnRail(ctx: Context, text: []const u8) bool {
    const room = cl.getElementData(noticeRoomId());
    if (!room.found) return true;
    var config = ctx.text(.small, ctx.theme.text);
    return ctx.measure_text(text, &config, {}).w + button_padding <= room.bounding_box.width;
}

fn noticeBelowRail(ctx: Context, text: []const u8) void {
    cl.UI()(.{
        .id = .ID("NoticeBelowRail"),
        .layout = .{ .padding = .axes(6, button_padding) },
        .background_color = ctx.theme.background,
        .corner_radius = .all(8),
        .border = .{ .color = ctx.theme.edge, .width = .outside(1) },
        .floating = .{
            .attach_to = .to_element_with_id,
            .parentId = railId().id,
            .attach_points = .{ .element = .left_top, .parent = .left_bottom },
            .offset = .{ .x = rail_padding, .y = 0 },
            // under the drop-downs
            .z_index = dropdown.z_index - 1,
        },
    })({
        cl.text(text, ctx.text(.small, ctx.theme.text));
    });
}

fn cartButtonId() cl.ElementId {
    return .ID("CartButton");
}

fn railId() cl.ElementId {
    return .ID("Rail");
}

fn noticeRoomId() cl.ElementId {
    return .ID("NoticeRoom");
}

/// The menu's button, which Controls and Settings hang from when it's in place of theirs
fn moreButtonId() cl.ElementId {
    return .ID("More");
}

fn railMenuAnchorId() cl.ElementId {
    return .ID("RailMenuAnchor");
}

fn railMenuId() cl.ElementId {
    return .ID("RailMenu");
}

fn controlsAnchorId() cl.ElementId {
    return .ID("ControlsAnchor");
}

fn settingsAnchorId() cl.ElementId {
    return .ID("SettingsAnchor");
}

fn settingsButtonId() cl.ElementId {
    return .ID("SettingsButton");
}

fn controlsButtonId() cl.ElementId {
    return .ID("ControlsButton");
}

/// A click that isn't in the drop-down or on the button that opened it
fn volumeButtonId() cl.ElementId {
    return .ID("Volume");
}

fn clickedOutside(frame: Frame, popover_id: cl.ElementId, button_id: cl.ElementId) bool {
    return frame.pointer.pressed and !cl.pointerOver(popover_id) and !cl.pointerOver(button_id);
}

test "the drop-downs hang as far below the rail, whichever size their button is" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    const rom: [0x8000]u8 = @splat(0);
    var cart = try Cart.init(allocator, &rom);
    defer cart.deinit();

    // the cart's title is a small button, Controls a regular one
    var ui = testUi();
    ui.cart_details = .{};
    ui.controls = .{ .bindings = ui.bindings, .pad_bindings = ui.pad_bindings, .shortcuts = ui.shortcuts };
    _ = ui.layout(testFrame(&cart));

    const cart_top = cl.getElementData(CartDetails.popoverId()).bounding_box.y;
    const controls_top = cl.getElementData(Controls.popoverId()).bounding_box.y;
    try std.testing.expect(cart_top > rail_height);
    try std.testing.expectEqual(controls_top, cart_top);
}

test "the Controls columns are side by side, or one above the other in a window too narrow for that" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    var ui = testUi();
    ui.controls = .{ .bindings = ui.bindings, .pad_bindings = ui.pad_bindings, .shortcuts = ui.shortcuts };

    _ = ui.layout(testFrame(null));
    const button_key = cl.getElementData(.IDI("ControlsButtonKey", 0)).bounding_box;
    try std.testing.expect(cl.getElementData(.IDI("ControlsCommandKey", 0)).bounding_box.x > button_key.x + button_key.width);

    const narrow = sizedFrame(&ui, null, 390);
    _ = ui.layout(narrow);
    const start_key = cl.getElementData(.IDI("ControlsButtonKey", 7)).bounding_box;
    try std.testing.expect(cl.getElementData(.IDI("ControlsCommandKey", 0)).bounding_box.y > start_key.y);
    const popover = cl.getElementData(Controls.popoverId()).bounding_box;
    try std.testing.expect(popover.x >= 0 and popover.x + popover.width <= narrow.width);
}

test "in a window too short for Controls or Settings, they stay inside it and their bodies scroll" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    const open = struct {
        fn controls(ui: *Ui) void {
            ui.controls = .{ .bindings = ui.bindings, .pad_bindings = ui.pad_bindings, .shortcuts = ui.shortcuts };
        }
        fn settings(ui: *Ui) void {
            ui.draft = ui.settings;
        }
    };
    const drop_downs = [_]struct { open: *const fn (*Ui) void, popover: cl.ElementId, body: cl.ElementId, save: cl.ElementId }{
        .{ .open = open.controls, .popover = Controls.popoverId(), .body = Controls.bodyId(), .save = .ID("ControlsSave") },
        .{ .open = open.settings, .popover = Settings.popoverId(), .body = Settings.bodyId(), .save = .ID("SettingsSave") },
    };
    for (drop_downs) |drop_down| {
        var ui = testUi();
        drop_down.open(&ui);
        const frame = shortFrame(&ui);

        _ = ui.layout(frame);
        const popover = cl.getElementData(drop_down.popover).bounding_box;
        try std.testing.expect(popover.y + popover.height <= frame.height);
        const save = cl.getElementData(drop_down.save).bounding_box;
        try std.testing.expect(save.y + save.height <= popover.y + popover.height);
        const body = cl.getScrollContainerData(drop_down.body);
        try std.testing.expect(body.content_dimensions.h > body.scroll_container_dimensions.h);
    }
}

test "a key that's dragged along by scrolling its rows isn't clicked" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    var ui = testUi();
    ui.controls = .{ .bindings = ui.bindings, .pad_bindings = ui.pad_bindings, .shortcuts = ui.shortcuts };
    const frame = shortFrame(&ui);
    const key: cl.ElementId = .IDI("ControlsCommandKey", 1);

    // held and let go where it is, it's clicked, and waits for a key
    _ = click(&ui, frame, key);
    try std.testing.expect(ui.controls.?.waiting != null);
    _ = click(&ui, frame, key);
    try std.testing.expect(ui.controls.?.waiting == null);

    const box = cl.getElementData(key).bounding_box;
    const x = box.x + box.width / 2;
    cl.setPointerState(.{ .x = x, .y = box.y + box.height / 2 }, true);
    var down = frame;
    down.pointer = .{ .x = x, .y = box.y + box.height / 2, .down = true, .pressed = true };
    _ = ui.layout(down);

    cl.updateScrollContainers(false, .{ .x = 0, .y = -2 }, 0.016);
    var held = down;
    held.pointer.pressed = false;
    _ = ui.layout(held);
    const moved = cl.getElementData(key).bounding_box;
    try std.testing.expect(moved.y < box.y);

    // the pointer's gone with it, as a finger does
    const y = moved.y + moved.height / 2;
    cl.setPointerState(.{ .x = x, .y = y }, false);
    var up = frame;
    up.pointer = .{ .x = x, .y = y, .released = true };
    _ = ui.layout(up);
    try std.testing.expect(ui.controls.?.waiting == null);
}

test "Reset, Play/Pause and Fast Forward ask for what they do, but not with the slot empty" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    const rom: [0x8000]u8 = @splat(0);
    var cart = try Cart.init(allocator, &rom);
    defer cart.deinit();
    var ui = testUi();

    const reset = click(&ui, testFrame(&cart), .ID("Reset"));
    try std.testing.expect(reset != null and reset.? == .reset);
    const pause = click(&ui, testFrame(&cart), .ID("PlayPause"));
    try std.testing.expect(pause != null and pause.? == .pause);
    const fast_forward = click(&ui, testFrame(&cart), .ID("FastForward"));
    try std.testing.expect(fast_forward != null and fast_forward.? == .fast_forward);

    try std.testing.expectEqual(null, click(&ui, testFrame(null), .ID("Reset")));
    try std.testing.expectEqual(null, click(&ui, testFrame(null), .ID("PlayPause")));
    try std.testing.expectEqual(null, click(&ui, testFrame(null), .ID("FastForward")));
    _ = click(&ui, testFrame(null), cartButtonId());
    try std.testing.expectEqual(null, ui.cart_details);
}

test "Open ROM opens the picker, from the rail with a ROM or without, and so does gezuana on the empty screen" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    const rom: [0x8000]u8 = @splat(0);
    var cart = try Cart.init(allocator, &rom);
    defer cart.deinit();
    var ui = testUi();

    for ([_]?*const Cart{ &cart, null }) |in_slot| {
        const open = click(&ui, testFrame(in_slot), .ID("OpenRom"));
        try std.testing.expect(open != null and open.? == .open_picker);
    }
    const open = click(&ui, testFrame(null), .ID("Gezuana"));
    try std.testing.expect(open != null and open.? == .open_picker);
}

test "Open ROM ejects the cart that's in, or inserts one into the empty slot" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    const rom: [0x8000]u8 = @splat(0);
    var cart = try Cart.init(allocator, &rom);
    defer cart.deinit();
    var ui = testUi();

    const loaded = ui.layout(testFrame(&cart)).commands;
    try std.testing.expect(drawsIcon(loaded, .eject));
    try std.testing.expect(!drawsIcon(loaded, .insert));

    const empty = ui.layout(testFrame(null)).commands;
    try std.testing.expect(drawsIcon(empty, .insert));
    try std.testing.expect(!drawsIcon(empty, .eject));
}

test "a rail too narrow for everything has a menu in place of its end, and keeps the player's buttons" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    const rom: [0x8000]u8 = @splat(0);
    var cart = try Cart.init(allocator, &rom);
    defer cart.deinit();
    var ui = testUi();

    const wide = ui.layout(testFrame(&cart)).commands;
    try std.testing.expect(drawsText(wide, "Controls"));
    try std.testing.expect(!drawsIcon(wide, .more));
    const full_title = cl.getElementData(cartButtonId()).bounding_box.width;

    // the menu leaves the title room enough
    const roomy = ui.layout(sizedFrame(&ui, &cart, 600)).commands;
    try std.testing.expect(!drawsText(roomy, "Controls"));
    try std.testing.expect(drawsIcon(roomy, .more));
    try std.testing.expectEqual(full_title, cl.getElementData(cartButtonId()).bounding_box.width);

    const narrow = ui.layout(narrowFrame(&ui, &cart)).commands;
    try std.testing.expect(drawsIcon(narrow, .more));
    try std.testing.expect(drawsIcon(narrow, .fast_forward));
    try std.testing.expect(cl.getElementData(cartButtonId()).bounding_box.width < full_title);
}

test "Controls and Settings open from the menu, and its button closes them like theirs" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    var ui = testUi();
    const frame = narrowFrame(&ui, null);

    _ = click(&ui, frame, moreButtonId());
    try std.testing.expect(ui.rail_menu_open);
    _ = click(&ui, frame, EndItem.controls.menuItemId());
    try std.testing.expect(!ui.rail_menu_open);
    try std.testing.expect(ui.controls != null);
    try std.testing.expect(drawsElement(ui.layout(frame).commands, Controls.popoverId()));
    _ = click(&ui, frame, moreButtonId());
    try std.testing.expect(ui.controls == null);
    try std.testing.expect(!ui.rail_menu_open);

    _ = click(&ui, frame, moreButtonId());
    _ = click(&ui, frame, EndItem.settings.menuItemId());
    try std.testing.expect(ui.draft != null);
    try std.testing.expect(drawsElement(ui.layout(frame).commands, Settings.popoverId()));
    _ = click(&ui, frame, moreButtonId());
    try std.testing.expect(ui.draft == null);
}

test "the menu closes with Esc, a click anywhere else, or room on the rail for what's in it" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    var ui = testUi();
    const frame = narrowFrame(&ui, null);

    _ = click(&ui, frame, moreButtonId());
    try std.testing.expect(ui.rail_menu_open);
    var escape = frame;
    escape.keys.escape = true;
    _ = ui.layout(escape);
    try std.testing.expect(!ui.rail_menu_open);

    _ = click(&ui, frame, moreButtonId());
    _ = click(&ui, frame, .ID("Root"));
    try std.testing.expect(!ui.rail_menu_open);

    _ = click(&ui, frame, moreButtonId());
    _ = ui.layout(testFrame(null));
    try std.testing.expect(!ui.rail_menu_open);
}

test "a notice that doesn't fit on the rail is shown below it" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    var ui = testUi();

    ui.notify(0, "Saved", .{});
    _ = ui.layout(testFrame(null));
    try std.testing.expect(!drawsElement(ui.layout(testFrame(null)).commands, .ID("NoticeBelowRail")));

    const frame = narrowFrame(&ui, null);
    try std.testing.expect(drawsElement(ui.layout(frame).commands, .ID("NoticeBelowRail")));
}

test "Quit's on the rail, or in its menu, only when there's something to quit" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    var ui = testUi();

    try std.testing.expect(drawsText(ui.layout(testFrame(null)).commands, "Quit"));
    const frame = narrowFrame(&ui, null);
    _ = click(&ui, frame, moreButtonId());
    const action = click(&ui, frame, EndItem.quit.menuItemId());
    try std.testing.expect(action != null and action.? == .quit);

    ui.platform.can_quit = false;
    try std.testing.expect(!drawsText(ui.layout(testFrame(null)).commands, "Quit"));
    _ = click(&ui, frame, moreButtonId());
    try std.testing.expect(ui.rail_menu_open);
    try std.testing.expect(!drawsText(ui.layout(frame).commands, "Quit"));
}

test "Quit's shortcut is only in the Controls drop-down when there's something to quit" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    var ui = testUi();
    // narrow, so that Quit isn't on the rail, and tall enough for its shortcut
    var frame = tallFrame();
    frame.width = 420;
    cl.setLayoutDimensions(.{ .w = frame.width, .h = frame.height });

    _ = click(&ui, frame, moreButtonId());
    _ = click(&ui, frame, EndItem.controls.menuItemId());
    try std.testing.expect(drawsText(ui.layout(frame).commands, "Quit"));
    _ = click(&ui, frame, moreButtonId());

    ui.platform.can_quit = false;
    _ = click(&ui, frame, moreButtonId());
    _ = click(&ui, frame, EndItem.controls.menuItemId());
    try std.testing.expect(ui.controls != null);
    try std.testing.expect(!drawsText(ui.layout(frame).commands, "Quit"));
}

test "gezuana's on the empty screen, and not over a game" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    const rom: [0x8000]u8 = @splat(0);
    var cart = try Cart.init(allocator, &rom);
    defer cart.deinit();
    var ui = testUi();

    for (mascot.layers) |layer| {
        try std.testing.expect(drawsPicture(ui.layout(testFrame(null)).commands, layer));
        try std.testing.expect(!drawsPicture(ui.layout(testFrame(&cart)).commands, layer));
    }
}

test "the joypad's buttons are the ones fingers are on" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    var ui = testUi();
    ui.platform.joypad = true;
    var frame = testFrame(null);
    frame.width = 411;
    frame.height = 914;
    _ = ui.layout(frame);

    const a = middleOf(.ID("JoypadA"));
    const start = middleOf(.ID("JoypadStart"));
    try std.testing.expectEqual(std.EnumSet(Button).initMany(&.{ .a, .start }), ui.touched(&.{ a, start }));

    const dpad = cl.getElementData(.ID("JoypadDpad")).bounding_box;
    const x = dpad.x + dpad.width / 2;
    const y = dpad.y + dpad.height / 2;
    try std.testing.expectEqual(std.EnumSet(Button).initOne(.up), ui.touched(&.{.{ x, dpad.y + 10 }}));
    try std.testing.expectEqual(std.EnumSet(Button).initMany(&.{ .down, .right }), ui.touched(&.{.{ dpad.x + dpad.width - 10, dpad.y + dpad.height - 10 }}));
    try std.testing.expectEqual(std.EnumSet(Button).empty, ui.touched(&.{.{ x, y }}));

    ui.platform.joypad = false;
    try std.testing.expectEqual(std.EnumSet(Button).empty, ui.touched(&.{a}));
}

test "the joypad's either side of the screen in a wide window" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    var ui = testUi();
    ui.platform.joypad = true;
    _ = ui.layout(testFrame(null));

    const bezel = cl.getElementData(.ID("Bezel")).bounding_box;
    try std.testing.expect(middleOf(.ID("JoypadDpad"))[0] < bezel.x);
    try std.testing.expect(middleOf(.ID("JoypadA"))[0] > bezel.x + bezel.width);
}

test "what the system has over the window's edges is kept clear" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    var ui = testUi();
    ui.platform.joypad = true;

    // a camera's cutout at the top of a phone held upright, and the bar for its gestures below
    var upright = testFrame(null);
    upright.width = 411;
    upright.height = 914;
    upright.insets = .{ .top = 45, .bottom = 24 };
    _ = ui.layout(upright);
    try std.testing.expect(cl.getElementData(railId()).bounding_box.y >= 45);
    const select = cl.getElementData(.ID("JoypadSelect")).bounding_box;
    try std.testing.expect(select.y + select.height <= 914 - 24);

    // and turned on its side, the cutout's on the left
    var sideways = testFrame(null);
    sideways.width = 914;
    sideways.height = 411;
    sideways.insets = .{ .left = 45, .bottom = 24 };
    _ = ui.layout(sideways);
    try std.testing.expect(cl.getElementData(railId()).bounding_box.x >= 45);
    try std.testing.expect(cl.getElementData(.ID("JoypadDpad")).bounding_box.x >= 45);
}

test "there's something to close while the rail's menu is open, until Esc closes it" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    var ui = testUi();
    try std.testing.expect(!ui.closable());

    ui.rail_menu_open = true;
    try std.testing.expect(ui.closable());
    var escape = testFrame(null);
    escape.keys.escape = true;
    _ = ui.layout(escape);
    try std.testing.expect(!ui.closable());
}

fn middleOf(id: cl.ElementId) [2]f32 {
    const box = cl.getElementData(id).bounding_box;
    return .{ box.x + box.width / 2, box.y + box.height / 2 };
}

test "gezuana's in her own colours only while the pointer's over her" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    var ui = testUi();

    try std.testing.expect(!drawsPicture(ui.layout(testFrame(null)).commands, mascot.picture));
    const box = cl.getElementData(.ID("Gezuana")).bounding_box;
    const x = box.x + box.width / 2;
    const y = box.y + box.height / 2;
    cl.setPointerState(.{ .x = x, .y = y }, false);
    var over = testFrame(null);
    over.pointer = .{ .x = x, .y = y };
    const commands = ui.layout(over).commands;
    try std.testing.expect(drawsPicture(commands, mascot.picture));
    for (mascot.layers) |layer| try std.testing.expect(!drawsPicture(commands, layer));
}

fn drawsIcon(commands: []const cl.RenderCommand, which: Icon) bool {
    return drawsPicture(commands, which.source());
}

/// Whether the SVG `source` is drawn anywhere in a layout
fn drawsPicture(commands: []const cl.RenderCommand, source: [:0]const u8) bool {
    for (commands) |command| {
        if (command.command_type != .image) continue;
        const data = command.render_data.image.image_data orelse continue;
        if (@intFromPtr(data) == @intFromPtr(source.ptr)) return true;
    }
    return false;
}

test "the volume button mutes, with a ROM or without, and unmutes back to the volume from before" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    const rom: [0x8000]u8 = @splat(0);
    var cart = try Cart.init(allocator, &rom);
    defer cart.deinit();
    var ui = testUi();
    ui.settings.volume = 70;

    for ([_]?*const Cart{ &cart, null }) |in_slot| {
        _ = click(&ui, testFrame(in_slot), volumeButtonId());
        try std.testing.expect(ui.muted());
        try std.testing.expect(drawsIcon(ui.layout(testFrame(in_slot)).commands, .muted));
        _ = click(&ui, testFrame(in_slot), volumeButtonId());
        try std.testing.expectEqual(70, ui.settings.volume);
        try std.testing.expect(drawsIcon(ui.layout(testFrame(in_slot)).commands, .volume));
    }
}

test "a volume slid to 0 is muted, and unmutes back to the volume that was saved" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    var ui = testUi();

    // a drop-down's where it hangs from its button from its second frame
    ui.draft = ui.settings;
    ui.draft.?.volume = 70;
    _ = ui.layout(testFrame(null));
    // and it's written to the config
    try std.testing.expectEqual(Action.save_config, click(&ui, testFrame(null), .ID("SettingsSave")));
    try std.testing.expectEqual(70, ui.settings.volume);

    // the rail shows it muted as soon as it's slid to 0, before it's saved
    ui.draft = ui.settings;
    ui.draft.?.volume = 0;
    try std.testing.expect(drawsIcon(ui.layout(testFrame(null)).commands, .muted));
    _ = ui.layout(testFrame(null));
    _ = click(&ui, testFrame(null), .ID("SettingsSave"));
    try std.testing.expect(ui.muted());

    ui.toggleMute();
    try std.testing.expectEqual(70, ui.settings.volume);
}

test "with the settings open, the volume button mutes the volume being picked and leaves them open" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    var ui = testUi();

    ui.draft = ui.settings;
    ui.draft.?.volume = 30;
    _ = click(&ui, testFrame(null), volumeButtonId());
    try std.testing.expect(ui.draft != null);
    try std.testing.expectEqual(0, ui.draft.?.volume);
    try std.testing.expectEqual((Settings{}).volume, ui.settings.volume);
    _ = click(&ui, testFrame(null), volumeButtonId());
    try std.testing.expectEqual(30, ui.draft.?.volume);
}

test "the controls open on the gamepad while one's connected, and on the keyboard without" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    var ui = testUi();

    for ([_]bool{ true, false }) |connected| {
        var frame = testFrame(null);
        if (connected) frame.pads = &.{"Test pad"};
        _ = click(&ui, frame, controlsButtonId());
        try std.testing.expectEqual(if (connected) Controls.Device.gamepad else .keyboard, ui.controls.?.device);
        _ = click(&ui, frame, controlsButtonId());
        try std.testing.expectEqual(null, ui.controls);
    }
}

test "a gamepad button goes to the Game Boy button waiting for it, and Save keeps it" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    var ui = testUi();
    ui.controls = .{ .bindings = ui.bindings, .pad_bindings = ui.pad_bindings, .shortcuts = ui.shortcuts, .device = .gamepad };
    ui.controls.?.waiting = .{ .pad_button = .a };

    // a key's no good to it
    var frame = testFrame(null);
    frame.key_pressed = 20;
    _ = ui.layout(frame);
    try std.testing.expect(ui.controls.?.waiting != null);

    frame = testFrame(null);
    frame.pad_pressed = 9;
    _ = ui.layout(frame);
    try std.testing.expectEqual(null, ui.controls.?.waiting);
    try std.testing.expectEqual(9, ui.controls.?.pad_bindings.get(.a));
    try std.testing.expectEqual(0, ui.controls.?.bindings.get(.a));

    // and it's written to the config
    try std.testing.expectEqual(Action.save_config, click(&ui, testFrame(null), .ID("ControlsSave")));
    try std.testing.expectEqual(null, ui.controls);
    try std.testing.expectEqual(9, ui.pad_bindings.get(.a));
}

test "picking another device stops a button waiting, its row's the other device's" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    var ui = testUi();
    ui.controls = .{ .bindings = ui.bindings, .pad_bindings = ui.pad_bindings, .shortcuts = ui.shortcuts };
    ui.controls.?.waiting = .{ .button = .a };
    var frame = testFrame(null);
    frame.pads = &.{"Test pad"};

    // a drop-down's where it hangs from its button from its second frame
    _ = ui.layout(frame);
    _ = click(&ui, frame, Controls.deviceButtonId());
    try std.testing.expect(ui.controls.?.device_list_open);
    _ = ui.layout(frame);
    _ = click(&ui, frame, Controls.deviceOptionId(.gamepad));
    try std.testing.expectEqual(.gamepad, ui.controls.?.device);
    try std.testing.expect(!ui.controls.?.device_list_open);
    try std.testing.expectEqual(null, ui.controls.?.waiting);
    // still open, the list was in it
    try std.testing.expect(ui.controls != null);
}

test "the gamepad's called by the names of the ones that are connected, or Gamepad without one" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    var ui = testUi();
    ui.controls = .{ .bindings = ui.bindings, .pad_bindings = ui.pad_bindings, .shortcuts = ui.shortcuts, .device = .gamepad };
    ui.controls.?.device_list_open = true;

    var frame = testFrame(null);
    frame.pads = &.{ "Pad one", "Pad two" };
    try std.testing.expect(drawsText(ui.layout(frame).commands, "Pad one, Pad two"));
    try std.testing.expect(drawsText(ui.layout(testFrame(null)).commands, "Gamepad"));

    try std.testing.expect(drawsText(ui.layout(tallFrame()).commands, "No gamepad connected"));
}

test "Reset in the controls puts every binding back in the draft, and Save keeps them" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    const frame = tallFrame();
    var ui = testUi();
    ui.defaults.bindings.set(.a, 30);
    ui.defaults.pad_bindings.set(.a, 6);
    ui.defaults.shortcuts.set(.pause, 40);
    ui.controls = .{ .bindings = ui.bindings, .pad_bindings = ui.pad_bindings, .shortcuts = ui.shortcuts };
    ui.controls.?.waiting = .{ .button = .b };

    // a drop-down's where it hangs from its button from its second frame
    _ = ui.layout(frame);
    _ = click(&ui, frame, Controls.resetId());
    const draft = ui.controls.?;
    try std.testing.expectEqual(30, draft.bindings.get(.a));
    try std.testing.expectEqual(6, draft.pad_bindings.get(.a));
    try std.testing.expectEqual(40, draft.shortcuts.get(.pause));
    try std.testing.expectEqual(null, draft.waiting);
    try std.testing.expectEqual(0, ui.bindings.get(.a));

    _ = click(&ui, frame, .ID("ControlsSave"));
    try std.testing.expectEqual(30, ui.bindings.get(.a));
    try std.testing.expectEqual(40, ui.shortcuts.get(.pause));
}

test "Reset in the settings puts them back as they start in the draft" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    const frame = tallFrame();
    var ui = testUi();
    ui.draft = .{ .scale = 2, .volume = 70, .scheme = .dark };

    _ = ui.layout(frame);
    _ = click(&ui, frame, Settings.resetId());
    try std.testing.expect(std.meta.eql(Settings{}, ui.draft.?));
}

test "a theme picked from its list shows straight away, and Variant picks which of its own" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    const frame = tallFrame();
    const theme = @import("ui/theme.zig");
    var ui = testUi();
    ui.themes = .{ .names = &.{ "day", "night" }, .variants = &.{
        Variants.fromStyles(theme.raygui_default, null).?,
        Variants.fromStyles(null, theme.raygui_dark).?,
    } };
    ui.draft = .{ .scheme = .light };

    _ = ui.layout(frame);
    _ = click(&ui, frame, .ID("SettingsThemeButton"));
    try std.testing.expectEqual(.theme, ui.open_list);
    _ = click(&ui, frame, .IDI("SettingsListOption", 2));
    try std.testing.expectEqualStrings("night", ui.draft.?.theme.?);
    try std.testing.expectEqual(null, ui.open_list);
    // night has only its dark variant, for light mode too
    try std.testing.expectEqual(theme.Theme.dark.background, backgroundOf(ui.layout(frame).commands, .ID("Root")));

    ui.draft.?.theme = "day";
    ui.draft.?.scheme = .dark;
    try std.testing.expectEqual(theme.Theme.light.background, backgroundOf(ui.layout(frame).commands, .ID("Root")));
}

test "the power LED and Reset are in the theme's colours for them" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    const rom: [0x8000]u8 = @splat(0);
    var cart = try Cart.init(allocator, &rom);
    defer cart.deinit();
    const theme = @import("ui/theme.zig");
    var style = theme.raygui_dark;
    style.led = 0x7aa2f7ff;
    style.text_error = 0xffb4abff;
    const themed = theme.Theme.fromStyle(style);
    var ui = testUi();
    ui.themes = .{ .names = &.{"pink"}, .variants = &.{Variants.fromStyles(null, style).?} };
    ui.settings = .{ .theme = "pink" };
    ui.draft = ui.settings;

    const frame = testFrame(&cart);
    _ = ui.layout(frame);
    const commands = ui.layout(frame).commands;
    try std.testing.expectEqual(themed.led, backgroundOf(commands, .ID("PowerLed")));
    try std.testing.expectEqual(themed.caution.rest.text, textColorOf(commands, "Reset"));
    try std.testing.expect(!std.meta.eql(themed.led, themed.caution.rest.text));
}

test "a theme that isn't there looks like the default, and keeps its name to be saved" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    var ui = testUi();
    ui.settings = .{ .theme = "gone", .scheme = .dark };
    const commands = ui.layout(testFrame(null)).commands;
    try std.testing.expectEqual(Variants.default.dark.background, backgroundOf(commands, .ID("Root")));
    try std.testing.expectEqualStrings("gone", ui.settings.theme.?);
}

test "the device and font pickers have a triangle, to tell them from buttons" {
    const allocator = std.testing.allocator;
    var clay: TestClay = try .init(allocator);
    defer clay.deinit(allocator);
    var ui = testUi();
    try std.testing.expect(!drawsIcon(ui.layout(testFrame(null)).commands, .caret));

    ui.controls = .{ .bindings = ui.bindings, .pad_bindings = ui.pad_bindings, .shortcuts = ui.shortcuts };
    try std.testing.expect(drawsIcon(ui.layout(testFrame(null)).commands, .caret));

    ui.controls = null;
    ui.draft = ui.settings;
    try std.testing.expect(drawsIcon(ui.layout(testFrame(null)).commands, .caret));
}

/// A window `width` wide, laid out once for what goes by the last frame's layout
fn sizedFrame(ui: *Ui, cart: ?*const Cart, width: f32) Frame {
    var frame = testFrame(cart);
    frame.width = width;
    cl.setLayoutDimensions(.{ .w = frame.width, .h = frame.height });
    _ = ui.layout(frame);
    return frame;
}

/// One too narrow for everything on the rail, the title's cut short
fn narrowFrame(ui: *Ui, cart: ?*const Cart) Frame {
    return sizedFrame(ui, cart, 420);
}

/// A window tall enough for the drop-downs' feet, which hang past the bottom of the default one
fn tallFrame() Frame {
    var frame = testFrame(null);
    frame.height = 800;
    cl.setLayoutDimensions(.{ .w = frame.width, .h = frame.height });
    return frame;
}

/// A window too short for Controls and Settings, laid out once for them to know how much room
/// there is below their buttons
fn shortFrame(ui: *Ui) Frame {
    var frame = testFrame(null);
    frame.height = 360;
    cl.setLayoutDimensions(.{ .w = frame.width, .h = frame.height });
    _ = ui.layout(frame);
    return frame;
}

fn drawsElement(commands: []const cl.RenderCommand, id: cl.ElementId) bool {
    for (commands) |command| if (command.id == id.id) return true;
    return false;
}

fn backgroundOf(commands: []const cl.RenderCommand, id: cl.ElementId) ?Color {
    for (commands) |command| {
        if (command.id == id.id and command.command_type == .rectangle) return command.render_data.rectangle.background_color;
    }
    return null;
}

/// The colour of the first `text` in a layout
fn textColorOf(commands: []const cl.RenderCommand, text: []const u8) ?Color {
    for (commands) |command| {
        if (command.command_type != .text) continue;
        const drawn = command.render_data.text.string_contents;
        if (std.mem.eql(u8, drawn.chars[0..@intCast(drawn.length)], text)) return command.render_data.text.text_color;
    }
    return null;
}

/// Whether `text` is drawn anywhere in a layout
fn drawsText(commands: []const cl.RenderCommand, text: []const u8) bool {
    for (commands) |command| {
        if (command.command_type != .text) continue;
        const drawn = command.render_data.text.string_contents;
        if (std.mem.eql(u8, drawn.chars[0..@intCast(drawn.length)], text)) return true;
    }
    return false;
}

/// Nothing on any key or gamepad button, defaults and all
fn testUi() Ui {
    return .{ .bindings = .initFill(0), .pad_bindings = .initFill(0), .shortcuts = .initFill(0), .defaults = .{
        .bindings = .initFill(0),
        .pad_bindings = .initFill(0),
        .shortcuts = .initFill(0),
    } };
}

/// clay set up for a test's layouts, in memory of its own
const TestClay = struct {
    memory: []u8,

    fn init(allocator: std.mem.Allocator) !TestClay {
        const memory = try allocator.alloc(u8, cl.minMemorySize());
        _ = cl.initialize(.init(memory), .{ .w = 800, .h = 450 }, .{});
        cl.setMeasureTextFunction(void, {}, testMeasureText);
        return .{ .memory = memory };
    }

    /// clay's context is in the memory, the next test mustn't find it there
    fn deinit(self: TestClay, allocator: std.mem.Allocator) void {
        cl.setCurrentContext(null);
        allocator.free(self.memory);
    }
};

/// The default window with `cart` in the slot, switched on, and nothing pressed
fn testFrame(cart: ?*const Cart) Frame {
    const screen_picture = struct {
        var byte: u8 = 0;
    };
    return .{
        .width = 800,
        .height = 450,
        .now = 0,
        .picture = &screen_picture.byte,
        .screen_width = 160,
        .screen_height = 144,
        .cart = cart,
        .powered = cart != null,
        .paused = false,
        .fast_forward = false,
        .dropping = false,
        .pointer = .{},
        .keys = .{},
        .key_pressed = null,
        .shortcut_key = null,
        .key_name = testKeyName,
        .pad_pressed = null,
        .pads = &.{},
        .pad_button_name = testPadButtonName,
        .measure_text = testMeasureText,
    };
}

/// Clicks the middle of the element where `frame` lays it out: the button goes down in one frame
/// and comes up in the next. What the UI asked for as it came up.
fn click(ui: *Ui, frame: Frame, id: cl.ElementId) ?Action {
    _ = ui.layout(frame);
    const box = cl.getElementData(id).bounding_box;
    const x = box.x + box.width / 2;
    const y = box.y + box.height / 2;

    cl.setPointerState(.{ .x = x, .y = y }, true);
    var down = frame;
    down.pointer = .{ .x = x, .y = y, .down = true, .pressed = true };
    _ = ui.layout(down);

    cl.setPointerState(.{ .x = x, .y = y }, false);
    var up = frame;
    up.pointer = .{ .x = x, .y = y, .released = true };
    return ui.layout(up).action;
}

fn testMeasureText(text: []const u8, config: *cl.TextElementConfig, _: void) cl.Dimensions {
    return .{ .w = @floatFromInt(text.len * config.font_size / 2), .h = @floatFromInt(config.font_size + 4) };
}

fn testKeyName(_: Key) []const u8 {
    return "Key";
}

fn testPadButtonName(_: PadButton) []const u8 {
    return "Pad button";
}

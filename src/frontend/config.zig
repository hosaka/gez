//! gez's config, in config.zon

const std = @import("std");

const Button = @import("gez").Button;
const AudioBackend = @import("audio.zig").Backend;
const InputBackend = @import("input.zig").Backend;
const RenderBackend = @import("render.zig").Backend;
const Command = @import("input/bindings.zig").Command;
const InputMap = @import("input/bindings.zig").InputMap;
const keys = @import("input/raylib.zig");
const UiSettings = @import("ui/settings.zig");
const Palette = @import("ui/palette.zig").Palette;
const Scheme = @import("ui/theme.zig").Scheme;
const zog = @import("zog.zig");

const log = std.log.scoped(.config);

pub const Config = @This();

renderer: RenderBackend = .raylib,
input: InputBackend = .raylib,
audio: AudioBackend = .miniaudio,
/// null for the one built into gez
bootrom: ?[]const u8 = null,
skip_bootrom: bool = false,
log_level: std.log.Level = .warn,
settings: Settings = .{},
bindings: Named(Button, keys.NamedKey) = names(Button, keys.NamedKey, keys.defaults.bindings),
pad_bindings: Named(Button, keys.NamedPadButton) = names(Button, keys.NamedPadButton, keys.defaults.pad_bindings),
shortcuts: Named(Command, keys.NamedKey) = names(Command, keys.NamedKey, keys.defaults.shortcuts),

/// The UI's settings as they're written, with the scale spelled out
pub const Settings = struct {
    scale: Scale = .fromUi(ui_defaults.scale),
    volume: u8 = ui_defaults.volume,
    theme: ?[]const u8 = ui_defaults.theme,
    scheme: Scheme = ui_defaults.scheme,
    palette: Palette = ui_defaults.palette,
    font: ?[]const u8 = ui_defaults.font,
    font_size: u8 = ui_defaults.font_size,

    const ui_defaults: UiSettings = .{};

    pub const Scale = union(enum) {
        fit,
        times: u8,

        fn fromUi(scale: u8) Scale {
            return if (scale == UiSettings.fit) .fit else .{ .times = scale };
        }

        fn toUi(self: Scale) u8 {
            return switch (self) {
                .fit => UiSettings.fit,
                .times => |times| times,
            };
        }
    };

    pub fn fromUi(settings: UiSettings) Settings {
        var written: Settings = undefined;
        inline for (comptime std.meta.fieldNames(UiSettings)) |field| {
            @field(written, field) = if (comptime std.mem.eql(u8, field, "scale")) .fromUi(settings.scale) else @field(settings, field);
        }
        return written;
    }

    pub fn toUi(self: Settings) UiSettings {
        var settings: UiSettings = undefined;
        inline for (comptime std.meta.fieldNames(UiSettings)) |field| {
            @field(settings, field) = if (comptime std.mem.eql(u8, field, "scale")) self.scale.toUi() else @field(self, field);
        }
        return settings;
    }

    comptime {
        const ui_fields = std.meta.fieldNames(UiSettings);
        const fields = std.meta.fieldNames(Settings);
        if (ui_fields.len != fields.len) @compileError("a setting in the UI's settings that isn't in the config's, or the other way round");
        for (ui_fields) |field| {
            if (!@hasField(Settings, field)) @compileError("the config's settings don't have the UI's " ++ field);
        }
    }
};

/// A name for each of `E`'s, like `.{ .a = .x, .b = .z }`
fn Named(comptime E: type, comptime Name: type) type {
    return std.enums.EnumFieldStruct(E, Name, null);
}

/// The backend's code for the name, a key's or a gamepad button's
fn Code(comptime Name: type) type {
    return @typeInfo(Name).@"enum".tag_type;
}

/// The codes' names, for the defaults
fn names(comptime E: type, comptime Name: type, comptime defaults: std.EnumArray(E, Code(Name))) Named(E, Name) {
    comptime {
        @setEvalBranchQuota(100_000);
        var named: Named(E, Name) = undefined;
        for (std.meta.fieldNames(E)) |field| {
            @field(named, field) = std.enums.fromInt(Name, defaults.get(@field(E, field))) orelse
                @compileError("the default for " ++ field ++ " has no name");
        }
        return named;
    }
}

/// The names' codes, for the backend
fn codes(comptime E: type, comptime Name: type, named: Named(E, Name)) std.EnumArray(E, Code(Name)) {
    var array: std.EnumArray(E, Code(Name)) = undefined;
    inline for (comptime std.meta.fieldNames(E)) |field| array.set(@field(E, field), @backingInt(@field(named, field)));
    return array;
}

/// The codes' names in place of the ones in `named`. One without a name keeps the one it had, as
/// it can't be written.
fn rename(comptime E: type, comptime Name: type, named: *Named(E, Name), array: std.EnumArray(E, Code(Name))) void {
    inline for (comptime std.meta.fieldNames(E)) |field| {
        const code = array.get(@field(E, field));
        if (std.enums.fromInt(Name, code)) |name| {
            @field(named, field) = name;
        } else {
            log.warn("{s} is on a key or button with no name ({d}), it's saved as {t}", .{ field, code, @field(named, field) });
        }
    }
}

/// By the input backend's codes
pub fn inputMap(self: Config) InputMap {
    return .{
        .bindings = codes(Button, keys.NamedKey, self.bindings),
        .pad_bindings = codes(Button, keys.NamedPadButton, self.pad_bindings),
        .shortcuts = codes(Command, keys.NamedKey, self.shortcuts),
    };
}

pub fn setInputMap(self: *Config, map: InputMap) void {
    rename(Button, keys.NamedKey, &self.bindings, map.bindings);
    rename(Button, keys.NamedPadButton, &self.pad_bindings, map.pad_bindings);
    rename(Command, keys.NamedKey, &self.shortcuts, map.shortcuts);
}

/// Over the defaults, null when there's no file
pub fn read(gpa: std.mem.Allocator, arena: std.mem.Allocator, io: std.Io, path: []const u8) zog.ReadError!?Config {
    var config: Config = .{};
    if (!try zog.read(Config, &config, gpa, arena, io, path, log)) return null;
    config.check(path);
    return config;
}

pub fn write(self: Config, io: std.Io, path: []const u8) !void {
    try zog.write(io, path, self);
}

/// A relative one is from the config's directory, the config being at `path`
pub fn bootromPath(self: Config, arena: std.mem.Allocator, path: []const u8) error{OutOfMemory}!?[]const u8 {
    const bootrom = self.bootrom orelse return null;
    if (std.fs.path.isAbsolute(bootrom)) return bootrom;
    const dir = std.fs.path.dirname(path) orelse return bootrom;
    return try std.fs.path.join(arena, &.{ dir, bootrom });
}

/// Puts a setting that's out of range back in it, and a backend this gez doesn't have back to
/// its default, saying so
fn check(self: *Config, path: []const u8) void {
    const settings = &self.settings;
    switch (settings.scale) {
        .fit => {},
        .times => |*times| clamp(path, "scale", times, UiSettings.min_scale, UiSettings.max_scale),
    }
    clamp(path, "volume", &settings.volume, 0, UiSettings.max_volume);
    clamp(path, "font_size", &settings.font_size, UiSettings.min_font_size, UiSettings.max_font_size);

    const defaults: Config = .{};
    inline for (.{ "renderer", "input", "audio" }) |field| {
        if (!@field(self, field).builtIn()) {
            log.warn("{s}: this gez was built without the {s} {t}, it uses {t}", .{ path, field, @field(self, field), @field(defaults, field) });
            @field(self, field) = @field(defaults, field);
        }
    }
}

fn clamp(path: []const u8, comptime name: []const u8, value: *u8, min: u8, max: u8) void {
    const clamped = std.math.clamp(value.*, min, max);
    if (clamped == value.*) return;
    log.warn("{s}: the {s} goes from {d} to {d}, {d} is {s}", .{ path, name, min, max, value.*, if (value.* < min) "too low" else "too high" });
    value.* = clamped;
}

const testing = std.testing;

/// What's wrong with a config is logged as an error, which fails a test
const quiet = struct {
    pub fn err(comptime _: []const u8, _: anytype) void {}
};

test "the defaults are gez's own, the UI's settings and the input backend's keys" {
    const config: Config = .{};
    try testing.expectEqualDeep(UiSettings{}, config.settings.toUi());
    const map = config.inputMap();
    try testing.expect(std.meta.eql(keys.defaults.bindings, map.bindings));
    try testing.expect(std.meta.eql(keys.defaults.pad_bindings, map.pad_bindings));
    try testing.expect(std.meta.eql(keys.defaults.shortcuts, map.shortcuts));
}

test "the settings go back and forth with the UI's, fitting the window spelled out" {
    var ui: UiSettings = .{ .scale = 3, .volume = 0, .theme = "noctalia", .scheme = .dark, .palette = .grey, .font = "Mono.ttf", .font_size = 18 };
    const settings: Settings = .fromUi(ui);
    try testing.expectEqual(Settings.Scale{ .times = 3 }, settings.scale);
    try testing.expectEqualDeep(ui, settings.toUi());

    ui.scale = UiSettings.fit;
    try testing.expectEqual(.fit, Settings.fromUi(ui).scale);
    try testing.expectEqual(UiSettings.fit, Settings.fromUi(ui).toUi().scale);
}

test "the keys go by their names, and one with no name keeps the one it had" {
    var config: Config = .{};
    var map = config.inputMap();
    map.bindings.set(.a, @backingInt(keys.NamedKey.left_shift));
    map.pad_bindings.set(.b, @backingInt(keys.NamedPadButton.left_trigger_1));
    map.shortcuts.set(.quit, @backingInt(keys.NamedKey.wheel_down));
    map.bindings.set(.b, 302); // F13, raylib has no name for it
    testing.log_level = .err; // it says so
    defer testing.log_level = .warn;
    config.setInputMap(map);
    try testing.expectEqual(.left_shift, config.bindings.a);
    try testing.expectEqual(.left_trigger_1, config.pad_bindings.b);
    try testing.expectEqual(.wheel_down, config.shortcuts.quit);
    try testing.expectEqual(.z, config.bindings.b);
}

test "a config's read over the defaults, and what's out of range is put back in it" {
    const allocator = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    const path = try std.fs.path.join(allocator, &.{ ".zig-cache", "tmp", &tmp.sub_path, "config.zon" });
    defer allocator.free(path);

    try tmp.dir.writeFile(io, .{ .sub_path = "config.zon", .data =
        \\// a comment
        \\.{
        \\    .log_level = .debug,
        \\    .bootrom = "dmg_boot.bin",
        \\    .settings = .{ .scale = .{ .times = 9 }, .volume = 150, .theme = "noctalia", .palette = .pocket },
        \\    .bindings = .{ .a = .s, .b = .a },
        \\    .shortcuts = .{ .scale_up = .equal },
        \\}
    });
    var config: Config = .{};
    try testing.expect(try zog.read(Config, &config, allocator, arena.allocator(), io, path, quiet));
    testing.log_level = .err; // it says what's out of range
    defer testing.log_level = .warn;
    config.check(path);

    try testing.expectEqual(.debug, config.log_level);
    try testing.expectEqual(Settings.Scale{ .times = UiSettings.max_scale }, config.settings.scale);
    try testing.expectEqual(UiSettings.max_volume, config.settings.volume);
    try testing.expectEqual(.pocket, config.settings.palette);
    try testing.expectEqualStrings("noctalia", config.settings.theme.?);
    try testing.expectEqual((UiSettings{}).font_size, config.settings.font_size);
    try testing.expectEqual(.s, config.bindings.a);
    try testing.expectEqual(.enter, config.bindings.start);
    try testing.expectEqual(.equal, config.shortcuts.scale_up);
    try testing.expectEqual(.right_face_right, config.pad_bindings.a);

    // the bootrom's next to the config
    const next_to = try std.fs.path.join(arena.allocator(), &.{ std.fs.path.dirname(path).?, "dmg_boot.bin" });
    try testing.expectEqualStrings(next_to, (try config.bootromPath(arena.allocator(), path)).?);
    config.bootrom = "/boot/dmg.bin";
    try testing.expectEqualStrings("/boot/dmg.bin", (try config.bootromPath(arena.allocator(), path)).?);
}

test "what's written is read back the same" {
    const allocator = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    const path = try std.fs.path.join(allocator, &.{ ".zig-cache", "tmp", &tmp.sub_path, "gez", "config.zon" });
    defer allocator.free(path);

    var config: Config = .{ .skip_bootrom = true, .bootrom = "dmg_boot.bin" };
    config.settings.font = "Mono.ttf";
    config.settings.scale = .{ .times = 2 };
    config.bindings.select = .right_shift;
    try config.write(io, path);

    const back = (try read(allocator, arena.allocator(), io, path)).?;
    try testing.expectEqualDeep(config, back);

    const written = try tmp.dir.readFileAlloc(io, "gez/config.zon", allocator, .unlimited);
    defer allocator.free(written);
    try testing.expect(std.mem.indexOf(u8, written, ".select = .right_shift,") != null);
}

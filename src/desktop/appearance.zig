//! Whether the desktop prefers dark, for the System theme to follow.
//!
//! On Linux and the BSDs the preferences are fetched over D-Bus.

const std = @import("std");
const builtin = @import("builtin");

const dbus = @import("dbus.zig");

const log = std.log.scoped(.desktop);

pub const Appearance = switch (builtin.os.tag) {
    .linux, .freebsd, .netbsd, .openbsd, .dragonfly => Portal,
    .windows => Registry,
    .macos => Cocoa,
    else => Unasked,
};

/// For the desktops that aren't asked, as if they've no preference
const Unasked = struct {
    pub fn open(_: std.Io, _: *const std.process.Environ.Map) Unasked {
        log.debug("{t}'s light or dark isn't asked for yet, the System theme is light", .{builtin.os.tag});
        return .{};
    }

    pub fn close(_: *Unasked) void {}

    pub fn prefersDark(_: *Unasked) bool {
        return false;
    }
};

/// Windows tells its own windows when the setting changes, but GLFW's window keeps the message to
/// itself, so it's read again every so often
const Registry = struct {
    dark: bool = false,
    /// frames until it's read again
    countdown: u8 = 0,

    const windows = std.os.windows;
    const personalize = std.unicode.utf8ToUtf16LeStringLiteral("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize");
    const apps_use_light_theme = std.unicode.utf8ToUtf16LeStringLiteral("AppsUseLightTheme");
    const rrf_rt_reg_dword = 0x10;

    extern "advapi32" fn RegGetValueW(key: windows.HKEY, sub_key: [*:0]const u16, value: [*:0]const u16, flags: u32, value_type: ?*u32, data: ?*anyopaque, data_size: ?*u32) callconv(.winapi) i32;

    pub fn open(_: std.Io, _: *const std.process.Environ.Map) Registry {
        return .{};
    }

    pub fn close(_: *Registry) void {}

    pub fn prefersDark(self: *Registry) bool {
        if (self.countdown == 0) {
            const dark = appsUseDarkTheme();
            if (dark != self.dark) log.debug("Windows now prefers {s}", .{if (dark) "dark" else "light"});
            self.dark = dark;
            self.countdown = 60;
        }
        self.countdown -= 1;
        return self.dark;
    }

    /// Light without the setting, as Windows was before it had one
    fn appsUseDarkTheme() bool {
        var light: u32 = 1;
        var size: u32 = @sizeOf(u32);
        if (RegGetValueW(windows.HKEY_CURRENT_USER, personalize, apps_use_light_theme, rrf_rt_reg_dword, null, &light, &size) != 0) return false;
        return light == 0;
    }
};

/// NSApp's appearance, which AppKit keeps up with the system's as GLFW handles the window's events
const Cocoa = struct {
    extern fn objc_getClass(name: [*:0]const u8) ?*anyopaque;
    extern fn sel_registerName(name: [*:0]const u8) ?*anyopaque;
    extern fn objc_msgSend() void;
    extern fn objc_autoreleasePoolPush() ?*anyopaque;
    extern fn objc_autoreleasePoolPop(pool: ?*anyopaque) void;

    pub fn open(_: std.Io, _: *const std.process.Environ.Map) Cocoa {
        return .{};
    }

    pub fn close(_: *Cocoa) void {}

    pub fn prefersDark(_: *Cocoa) bool {
        const pool = objc_autoreleasePoolPush();
        defer objc_autoreleasePoolPop(pool);
        const app = send(objc_getClass("NSApplication"), "sharedApplication");
        const name = send(send(send(app, "effectiveAppearance"), "name"), "UTF8String") orelse return false;
        // high contrast's dark ones too
        return std.mem.indexOf(u8, std.mem.span(@as([*:0]const u8, @ptrCast(name))), "Dark") != null;
    }

    /// A message with no arguments, which nil answers with nil
    fn send(receiver: ?*anyopaque, selector: [*:0]const u8) ?*anyopaque {
        const msgSend: *const fn (?*anyopaque, ?*anyopaque) callconv(.c) ?*anyopaque = @ptrCast(&objc_msgSend);
        return msgSend(receiver, sel_registerName(selector));
    }
};

const portal = "org.freedesktop.portal.Desktop";
const portal_path = "/org/freedesktop/portal/desktop";
const settings = "org.freedesktop.portal.Settings";
const namespace = "org.freedesktop.appearance";
const key = "color-scheme";
/// only the setting's own changes, not every one of the desktop's settings
const match = "type='signal',sender='" ++ portal ++ "',path='" ++ portal_path ++ "',interface='" ++ settings ++
    "',member='SettingChanged',arg0='" ++ namespace ++ "',arg1='" ++ key ++ "'";

/// The XDG desktop portal's color-scheme setting, asked for once and then followed as it changes.
/// https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.portal.Settings.html
const Portal = struct {
    /// null with no session bus, or once it's gone, it stays as it was last
    connection: ?dbus.Connection = null,
    /// the call for the setting, until its answer's in
    asked: ?u32 = null,
    /// the call was the old Read, for a portal that hasn't got ReadOne
    asked_old: bool = false,
    scheme: ColorScheme = .no_preference,

    const ColorScheme = enum(u32) { no_preference = 0, dark = 1, light = 2, _ };

    /// Never waits for the portal, it starts if it isn't running and answers in its own time. A
    /// desktop without a session bus has no preference.
    pub fn open(io: std.Io, environ: *const std.process.Environ.Map) Portal {
        var connection = dbus.Connection.open(io, environ) catch |err| {
            log.debug("can't reach the session bus for the desktop's light or dark: {t}", .{err});
            return .{};
        };
        const asked = ask(&connection) catch |err| {
            log.debug("can't ask the portal for the desktop's light or dark: {t}", .{err});
            connection.close();
            return .{};
        };
        return .{ .connection = connection, .asked = asked };
    }

    fn ask(connection: *dbus.Connection) !u32 {
        _ = try connection.call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "AddMatch", &.{match});
        return connection.call(portal, portal_path, settings, "ReadOne", &.{ namespace, key });
    }

    pub fn close(self: *Portal) void {
        if (self.connection) |*connection| connection.close();
        self.connection = null;
    }

    /// Reads what's come in, so it follows the desktop as it changes
    pub fn prefersDark(self: *Portal) bool {
        if (self.connection) |*connection| {
            while (true) {
                const message = connection.next() catch |err| {
                    self.lost(err);
                    break;
                } orelse break;
                self.take(message) catch |err| {
                    self.lost(err);
                    break;
                };
            }
        }
        return self.scheme == .dark;
    }

    fn lost(self: *Portal, err: anyerror) void {
        log.debug("lost the session bus, the desktop {s} from now on: {t}", .{ describe(self.scheme), err });
        self.close();
    }

    fn take(self: *Portal, message: dbus.Message) !void {
        switch (message.type) {
            .method_return => if (self.asked != null and message.reply_serial == self.asked) {
                self.asked = null;
                var body = message.reader();
                const scheme = body.variantUint32() catch |err| {
                    log.debug("the portal's color-scheme doesn't read as a number ({s}): {t}", .{ message.signature, err });
                    return;
                };
                self.scheme = @fromBackingInt(@intCast(scheme));
                log.debug("the desktop {s}", .{describe(self.scheme)});
            },
            .@"error" => if (self.asked != null and message.reply_serial == self.asked) {
                // an old portal, without ReadOne, or no portal at all
                const name = message.error_name orelse "an error";
                var body = message.reader();
                const why = if (std.mem.startsWith(u8, message.signature, "s")) body.string() catch "" else "";
                if (!self.asked_old and std.mem.eql(u8, name, "org.freedesktop.DBus.Error.UnknownMethod")) {
                    log.debug("asking the portal with the old Read, it hasn't got ReadOne: {s}", .{why});
                    self.asked = try self.connection.?.call(portal, portal_path, settings, "Read", &.{ namespace, key });
                    self.asked_old = true;
                } else {
                    log.debug("the portal can't say whether the desktop prefers dark: {s}: {s}", .{ name, why });
                    self.asked = null;
                }
            },
            .signal => if (isChange(message)) {
                var body = message.reader();
                const changed_namespace = body.string() catch return;
                const changed_key = body.string() catch return;
                if (!std.mem.eql(u8, changed_namespace, namespace) or !std.mem.eql(u8, changed_key, key)) return;
                const scheme = body.variantUint32() catch return;
                self.scheme = @fromBackingInt(@intCast(scheme));
                log.debug("the desktop now {s}", .{describe(self.scheme)});
            },
            else => {},
        }
    }

    fn describe(scheme: ColorScheme) []const u8 {
        return switch (scheme) {
            .no_preference => "has no preference",
            .dark => "prefers dark",
            .light => "prefers light",
            _ => "says something new, light",
        };
    }

    fn isChange(message: dbus.Message) bool {
        const interface = message.interface orelse return false;
        const member = message.member orelse return false;
        return std.mem.eql(u8, interface, settings) and std.mem.eql(u8, member, "SettingChanged");
    }
};

test "the setting's answer, and then its changes, say whether it prefers dark" {
    var appearance: Portal = .{ .asked = 4 };
    const dark = [_]u8{ 1, 'u', 0, 0, 1, 0, 0, 0 };
    try appearance.take(.{ .type = .method_return, .reply_serial = 4, .signature = "v", .body = &dark });
    try std.testing.expectEqual(Portal.ColorScheme.dark, appearance.scheme);
    try std.testing.expectEqual(null, appearance.asked);

    // "org.freedesktop.appearance", "color-scheme", light
    var body: [128]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&body);
    try writer.writeInt(u32, namespace.len, .little);
    try writer.writeAll(namespace ++ "\x00");
    try writer.splatByteAll(0, std.mem.alignForward(usize, writer.end, 4) - writer.end);
    try writer.writeInt(u32, key.len, .little);
    try writer.writeAll(key ++ "\x00");
    try writer.writeAll(&.{ 1, 'u', 0 });
    try writer.splatByteAll(0, std.mem.alignForward(usize, writer.end, 4) - writer.end);
    try writer.writeInt(u32, 2, .little);
    const changed: dbus.Message = .{ .type = .signal, .interface = settings, .member = "SettingChanged", .signature = "ssv", .body = writer.buffered() };
    try appearance.take(changed);
    try std.testing.expectEqual(Portal.ColorScheme.light, appearance.scheme);
}

test "someone else's answer, or another setting's change, is let be" {
    var appearance: Portal = .{ .asked = 4, .scheme = .dark };
    const light = [_]u8{ 1, 'u', 0, 0, 2, 0, 0, 0 };
    try appearance.take(.{ .type = .method_return, .reply_serial = 3, .signature = "v", .body = &light });
    try std.testing.expectEqual(Portal.ColorScheme.dark, appearance.scheme);
    try appearance.take(.{ .type = .signal, .interface = "org.example", .member = "SettingChanged", .body = &light });
    try std.testing.expectEqual(Portal.ColorScheme.dark, appearance.scheme);
}

test "without a session bus there's no preference" {
    if (Appearance != Portal) return error.SkipZigTest;
    var environ: std.process.Environ.Map = .init(std.testing.allocator);
    defer environ.deinit();
    var appearance: Appearance = .open(std.testing.io, &environ);
    defer appearance.close();
    try std.testing.expect(!appearance.prefersDark());
}

//! Whether the desktop prefers dark, for the System theme to follow.
//!
//! On Linux and the BSDs the preferences are fetched over D-Bus.
//! TODO: Windows has it in the registry (AppsUseLightTheme).
//! TODO: macOS in NSApp's effectiveAppearance
//! TODO: Android in its configuration's night mode.

const std = @import("std");
const builtin = @import("builtin");

const dbus = @import("dbus.zig");

const log = std.log.scoped(.desktop);

pub const Appearance = switch (builtin.os.tag) {
    .linux, .freebsd, .netbsd, .openbsd, .dragonfly => Portal,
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
    var environ: std.process.Environ.Map = .init(std.testing.allocator);
    defer environ.deinit();
    var appearance: Appearance = .open(std.testing.io, &environ);
    defer appearance.close();
    try std.testing.expect(!appearance.prefersDark());
}

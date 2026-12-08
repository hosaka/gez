//! Where gez keeps its files on each desktop, the XDG Base Directory way where there's no other
//! https://specifications.freedesktop.org/basedir-spec/latest/

const std = @import("std");
const builtin = @import("builtin");

const Os = std.Target.Os.Tag;

pub const Kind = enum { config, state };

/// gez's file `name` in its directory for `kind`. Null when there's no home to put it in.
pub fn file(allocator: std.mem.Allocator, environ: *const std.process.Environ.Map, kind: Kind, name: []const u8) error{OutOfMemory}!?[]u8 {
    return fileOn(builtin.os.tag, allocator, environ, kind, name);
}

fn fileOn(os: Os, allocator: std.mem.Allocator, environ: *const std.process.Environ.Map, kind: Kind, name: []const u8) error{OutOfMemory}!?[]u8 {
    switch (os) {
        .windows => {
            const base = environ.get(switch (kind) {
                .config => "APPDATA",
                .state => "LOCALAPPDATA",
            }) orelse return null;
            if (!std.fs.path.isAbsoluteWindows(base)) return null;
            return try join(os, allocator, &.{ base, "gez", name });
        },
        .macos => {
            const home = environ.get("HOME") orelse return null;
            if (!std.fs.path.isAbsolutePosix(home)) return null;
            return try join(os, allocator, &.{ home, "Library", "Application Support", "gez", name });
        },
        else => {
            // the spec says to leave out a variable that's empty or relative
            if (environ.get(switch (kind) {
                .config => "XDG_CONFIG_HOME",
                .state => "XDG_STATE_HOME",
            })) |base| if (std.fs.path.isAbsolutePosix(base)) {
                return try join(os, allocator, &.{ base, "gez", name });
            };
            const home = environ.get("HOME") orelse return null;
            if (!std.fs.path.isAbsolutePosix(home)) return null;
            return try join(os, allocator, &.{ home, switch (kind) {
                .config => ".config",
                .state => ".local/state",
            }, "gez", name });
        },
    }
}

/// The resources for the executable in `exe_dir`, installed the way zig-out has them:
/// <prefix>/bin/gez and <prefix>/share/gez/resources. gez.app's are with its config, as nothing can
/// be added to an app once it's signed.
pub fn resources(allocator: std.mem.Allocator, environ: *const std.process.Environ.Map, exe_dir: []const u8) ![]u8 {
    return resourcesOn(builtin.os.tag, allocator, environ, exe_dir);
}

fn resourcesOn(os: Os, allocator: std.mem.Allocator, environ: *const std.process.Environ.Map, exe_dir: []const u8) ![]u8 {
    if (inApp(os, exe_dir)) if (try fileOn(os, allocator, environ, .config, "resources")) |dir| return dir;
    return std.fs.path.resolveAlloc(allocator, &.{ exe_dir, "..", "share", "gez", "resources" });
}

/// Where the ROM picker starts out: next to gez itself, or at home for gez.app, which it's inside of
pub fn pickerStart(environ: *const std.process.Environ.Map, exe_dir: []const u8) []const u8 {
    return pickerStartOn(builtin.os.tag, environ, exe_dir);
}

fn pickerStartOn(os: Os, environ: *const std.process.Environ.Map, exe_dir: []const u8) []const u8 {
    if (inApp(os, exe_dir)) if (environ.get("HOME")) |home| return home;
    return exe_dir;
}

fn inApp(os: Os, exe_dir: []const u8) bool {
    return os == .macos and std.mem.endsWith(u8, exe_dir, ".app/Contents/MacOS");
}

/// `std.fs.path.join` only knows the separator of the OS it's built for
fn join(os: Os, allocator: std.mem.Allocator, parts: []const []const u8) error{OutOfMemory}![]u8 {
    const separator = if (os == .windows) "\\" else "/";
    var trimmed: [8][]const u8 = undefined;
    for (parts, trimmed[0..parts.len]) |part, *trim| trim.* = std.mem.trimEnd(u8, part, separator);
    return std.mem.join(allocator, separator, trimmed[0..parts.len]);
}

fn expectFile(os: Os, expected: ?[]const u8, variables: []const struct { []const u8, []const u8 }, kind: Kind) !void {
    var environ: std.process.Environ.Map = .init(std.testing.allocator);
    defer environ.deinit();
    for (variables) |variable| try environ.put(variable[0], variable[1]);
    const path = try fileOn(os, std.testing.allocator, &environ, kind, "a.zon");
    defer if (path) |p| std.testing.allocator.free(p);
    if (expected) |e| try std.testing.expectEqualStrings(e, path.?) else try std.testing.expectEqual(null, path);
}

test "the config and state go in the XDG directories, or the home directory without them" {
    try expectFile(.linux, "/xdg/config/gez/a.zon", &.{ .{ "XDG_CONFIG_HOME", "/xdg/config/" }, .{ "HOME", "/home/gb" } }, .config);
    try expectFile(.linux, "/xdg/state/gez/a.zon", &.{ .{ "XDG_STATE_HOME", "/xdg/state" }, .{ "HOME", "/home/gb" } }, .state);
    try expectFile(.freebsd, "/home/gb/.config/gez/a.zon", &.{.{ "HOME", "/home/gb" }}, .config);
    try expectFile(.linux, "/home/gb/.local/state/gez/a.zon", &.{.{ "HOME", "/home/gb" }}, .state);
}

test "an XDG variable that's empty or relative is left out, and there's nowhere without a home" {
    try expectFile(.linux, "/home/gb/.config/gez/a.zon", &.{ .{ "XDG_CONFIG_HOME", "" }, .{ "HOME", "/home/gb" } }, .config);
    try expectFile(.linux, "/home/gb/.local/state/gez/a.zon", &.{ .{ "XDG_STATE_HOME", "state" }, .{ "HOME", "/home/gb" } }, .state);
    try expectFile(.linux, null, &.{}, .config);
    try expectFile(.linux, null, &.{.{ "HOME", "relative" }}, .state);
}

test "Windows keeps the config roaming and the state local, and macOS both in Application Support" {
    const appdata = .{ "APPDATA", "C:\\Users\\gb\\AppData\\Roaming" };
    const local = .{ "LOCALAPPDATA", "C:\\Users\\gb\\AppData\\Local\\" };
    try expectFile(.windows, "C:\\Users\\gb\\AppData\\Roaming\\gez\\a.zon", &.{ appdata, local }, .config);
    try expectFile(.windows, "C:\\Users\\gb\\AppData\\Local\\gez\\a.zon", &.{ appdata, local }, .state);
    try expectFile(.windows, null, &.{.{ "HOME", "/home/gb" }}, .config);
    try expectFile(.macos, "/Users/gb/Library/Application Support/gez/a.zon", &.{.{ "HOME", "/Users/gb" }}, .state);
}

test "the resources are in share/gez next to bin, and gez.app's with its config" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var environ: std.process.Environ.Map = .init(std.testing.allocator);
    defer environ.deinit();
    try environ.put("HOME", "/Users/gb");
    const installed = try resourcesOn(.macos, std.testing.allocator, &environ, "/opt/homebrew/bin");
    defer std.testing.allocator.free(installed);
    try std.testing.expectEqualStrings("/opt/homebrew/share/gez/resources", installed);
    const app = try resourcesOn(.macos, std.testing.allocator, &environ, "/Applications/gez.app/Contents/MacOS");
    defer std.testing.allocator.free(app);
    try std.testing.expectEqualStrings("/Users/gb/Library/Application Support/gez/resources", app);
}

test "the picker starts next to gez, or at home for gez.app" {
    var environ: std.process.Environ.Map = .init(std.testing.allocator);
    defer environ.deinit();
    try environ.put("HOME", "/Users/gb");
    try std.testing.expectEqualStrings("/usr/bin", pickerStartOn(.linux, &environ, "/usr/bin"));
    try std.testing.expectEqualStrings("/Users/gb", pickerStartOn(.macos, &environ, "/Applications/gez.app/Contents/MacOS"));
    try std.testing.expectEqualStrings("/home/gb/gez.app/Contents/MacOS", pickerStartOn(.linux, &environ, "/home/gb/gez.app/Contents/MacOS"));
}

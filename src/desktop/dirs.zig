//! Where gez keeps its files, the XDG Base Directory way: its config in $XDG_CONFIG_HOME/gez and
//! what it remembers between runs in $XDG_STATE_HOME/gez. Without them, or on a system that
//! doesn't have them, in ~/.config/gez and ~/.local/state/gez.
//! https://specifications.freedesktop.org/basedir-spec/latest/

const std = @import("std");
const builtin = @import("builtin");

pub const Kind = enum {
    config,
    state,

    fn variable(kind: Kind) []const u8 {
        return switch (kind) {
            .config => "XDG_CONFIG_HOME",
            .state => "XDG_STATE_HOME",
        };
    }

    /// in the home directory, without the variable
    fn fallback(kind: Kind) []const u8 {
        return switch (kind) {
            .config => ".config",
            .state => ".local" ++ std.fs.path.sep_str ++ "state",
        };
    }
};

/// gez's file `name` in its directory for `kind`. Null when there's no home to put it in.
pub fn file(allocator: std.mem.Allocator, environ: *const std.process.Environ.Map, kind: Kind, name: []const u8) error{OutOfMemory}!?[]u8 {
    // the spec says to leave out a variable that's empty or relative
    if (environ.get(kind.variable())) |base| if (std.fs.path.isAbsolute(base)) {
        return try std.fs.path.join(allocator, &.{ base, "gez", name });
    };
    const home = environ.get("HOME") orelse
        (if (builtin.os.tag == .windows) environ.get("USERPROFILE") else null) orelse return null;
    if (!std.fs.path.isAbsolute(home)) return null;
    return try std.fs.path.join(allocator, &.{ home, kind.fallback(), "gez", name });
}

/// Makes the directories the file at `path` goes in, the ones that aren't there yet only for
/// the user to see into, as the spec says
pub fn makeFor(io: std.Io, path: []const u8) !void {
    const dir = std.fs.path.dirname(path) orelse return;
    const private: std.Io.File.Permissions = if (@hasDecl(std.Io.File.Permissions, "fromMode")) .fromMode(0o700) else .default_dir;
    _ = try std.Io.Dir.cwd().createDirPathStatus(io, dir, private);
}

fn testFile(variables: []const struct { []const u8, []const u8 }, kind: Kind) !?[]u8 {
    var environ: std.process.Environ.Map = .init(std.testing.allocator);
    defer environ.deinit();
    for (variables) |variable| try environ.put(variable[0], variable[1]);
    return file(std.testing.allocator, &environ, kind, "a.zon");
}

fn expectFile(expected: ?[]const u8, variables: []const struct { []const u8, []const u8 }, kind: Kind) !void {
    const path = try testFile(variables, kind);
    defer if (path) |p| std.testing.allocator.free(p);
    if (expected) |e| try std.testing.expectEqualStrings(e, path.?) else try std.testing.expectEqual(null, path);
}

test "the config and state go in the XDG directories, or the home directory without them" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    try expectFile("/xdg/config/gez/a.zon", &.{ .{ "XDG_CONFIG_HOME", "/xdg/config" }, .{ "HOME", "/home/gb" } }, .config);
    try expectFile("/xdg/state/gez/a.zon", &.{ .{ "XDG_STATE_HOME", "/xdg/state" }, .{ "HOME", "/home/gb" } }, .state);
    try expectFile("/home/gb/.config/gez/a.zon", &.{.{ "HOME", "/home/gb" }}, .config);
    try expectFile("/home/gb/.local/state/gez/a.zon", &.{.{ "HOME", "/home/gb" }}, .state);
}

test "an XDG variable that's empty or relative is left out, and there's nowhere without a home" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    try expectFile("/home/gb/.config/gez/a.zon", &.{ .{ "XDG_CONFIG_HOME", "" }, .{ "HOME", "/home/gb" } }, .config);
    try expectFile("/home/gb/.local/state/gez/a.zon", &.{ .{ "XDG_STATE_HOME", "state" }, .{ "HOME", "/home/gb" } }, .state);
    try expectFile(null, &.{}, .config);
    try expectFile(null, &.{.{ "HOME", "relative" }}, .state);
}

//! What gez's platforms share, which is everything but their entry points. Each one opens an `App`
//! with what it knows about where things are, and runs its frames.

const std = @import("std");
const demos = @import("demos");

pub const App = @import("app.zig");
pub const RenderBackend = @import("render.zig").Backend;

/// The config sets it, or the command line. A platform's `std_options` logs with `log` to go by it.
pub var log_level: std.log.Level = .warn;

pub fn log(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime format: []const u8, args: anytype) void {
    if (@backingInt(level) > @backingInt(log_level)) return;
    std.log.defaultLog(level, scope, format, args);
}

/// Makes a folder of ROMs of the platform's own, if it isn't there, with the demos gez comes with in
/// it. A player who deletes one doesn't get it back.
pub fn makeRoms(io: std.Io, path: []const u8) !void {
    std.Io.Dir.cwd().access(io, path, .{}) catch {
        var dir = try std.Io.Dir.cwd().createDirPathOpen(io, path, .{});
        defer dir.close(io);
        for (demos.files) |file| dir.writeFile(io, .{ .sub_path = file.name, .data = file.data }) catch |err| {
            std.log.scoped(.gez).warn("can't add {s}: {t}", .{ file.name, err });
        };
    };
}

test "a folder of ROMs is made with the demos in it, and a deleted one doesn't come back" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fs.path.join(allocator, &.{ ".zig-cache", "tmp", &tmp.sub_path, "roms" });
    defer allocator.free(path);

    try makeRoms(io, path);
    var roms = try tmp.dir.openDir(io, "roms", .{});
    defer roms.close(io);
    for (demos.files) |file| try roms.access(io, file.name, .{});
    try roms.deleteFile(io, "oh.gb");
    try makeRoms(io, path);
    try std.testing.expectError(error.FileNotFound, roms.access(io, "oh.gb", .{}));
}

test {
    _ = App;
    _ = @import("ui.zig");
    _ = @import("input/raylib.zig");
    _ = @import("resources.zig");
    _ = @import("themes.zig");
    _ = @import("render/nanosvg.zig");
    _ = @import("config.zig");
    _ = @import("state.zig");
    _ = @import("zog.zig");
}

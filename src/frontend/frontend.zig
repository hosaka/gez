//! What gez's platforms share, which is everything but their entry points. Each one opens an `App`
//! with what it knows about where things are, and runs its frames.

const std = @import("std");

pub const App = @import("app.zig");
pub const RenderBackend = @import("render.zig").Backend;

/// The config sets it, or the command line. A platform's `std_options` logs with `log` to go by it.
pub var log_level: std.log.Level = .warn;

pub fn log(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime format: []const u8, args: anytype) void {
    if (@backingInt(level) > @backingInt(log_level)) return;
    std.log.defaultLog(level, scope, format, args);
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

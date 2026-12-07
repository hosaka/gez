//! gez in the browser. Its files are kept in the browser's IndexedDB, and the page runs a frame of
//! the app each time the browser draws.

const std = @import("std");
const frontend = @import("frontend");

const log = std.log.scoped(.web);

pub const std_options: std.Options = .{
    .log_level = .debug,
    .logFn = logToConsole,
};

extern fn emscripten_console_log(message: [*:0]const u8) void;
extern fn emscripten_console_warn(message: [*:0]const u8) void;
extern fn emscripten_console_error(message: [*:0]const u8) void;

/// At the console's own levels, as stderr in the browser is the console's errors, with a
/// terminal's colours
fn logToConsole(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime format: []const u8, args: anytype) void {
    if (@backingInt(level) > @backingInt(frontend.log_level)) return;
    var buffer: [1024:0]u8 = undefined;
    // one that doesn't fit is cut short
    const len = if (std.fmt.bufPrint(&buffer, level.asText() ++ "(" ++ @tagName(scope) ++ "): " ++ format, args)) |message| message.len else |_| buffer.len;
    buffer[len] = 0;
    switch (level) {
        .err => emscripten_console_error(&buffer),
        .warn => emscripten_console_warn(&buffer),
        .info, .debug => emscripten_console_log(&buffer),
    }
}

/// The browser's main loop calls back into gez after `main` has returned, so everything the app
/// uses outlives it
var threaded: std.Io.Threaded = .init_single_threaded;
var app: frontend.App = undefined;
var started = false;

/// Where gez's files are kept, which the browser keeps between visits
const home = "/gez";
/// The ROMs that are dropped or picked are copied here, as the browser only lends them
const roms = home ++ "/roms";

extern fn emscripten_set_main_loop(func: *const fn () callconv(.c) void, fps: c_int, simulate_infinite_loop: bool) void;
extern fn gez_mount_storage(home: [*:0]const u8, roms: [*:0]const u8) void;
extern fn gez_storage_ready() bool;
extern fn gez_keep_storage() void;
extern fn gez_pick_rom() void;
extern fn gez_take_picked(buffer: [*]u8, size: usize) usize;
extern fn gez_prefers_dark() bool;
extern fn gez_share_shortcuts() void;
extern fn glfwGetTime() f64;
extern fn glfwSetTime(time: f64) void;

pub fn main() void {
    gez_mount_storage(home, roms);
    gez_share_shortcuts();
    emscripten_set_main_loop(frame, 0, false);
}

/// For the page, which leaves the browser the keys with Ctrl that gez doesn't take
export fn gez_takes_shortcut(key: c_int) bool {
    return started and app.takesShortcut(std.math.cast(u16, key) orelse return false);
}

/// raylib's clock when the page was hidden, which it's put back to when it's seen again. The browser
/// draws no frames meanwhile, and the Game Boy would run all the time it was away.
var hidden_at: ?f64 = null;

/// For the page, which says so before it writes gez's files to IndexedDB
export fn gez_set_hidden(hidden: bool) void {
    if (!started) return;
    if (hidden) {
        if (hidden_at != null) return;
        hidden_at = glfwGetTime();
        app.toBackground();
    } else if (hidden_at) |time| {
        glfwSetTime(time);
        hidden_at = null;
        app.toForeground();
    }
}

fn frame() callconv(.c) void {
    if (!started) {
        // the files have to be read from IndexedDB before gez can start
        if (!gez_storage_ready()) return;
        start() catch |err| {
            log.err("gez can't start: {t}", .{err});
            std.process.exit(1);
        };
        started = true;
    }
    var picked: [std.fs.max_path_bytes]u8 = undefined;
    const picked_len = gez_take_picked(&picked, picked.len);
    _ = app.frame(.{
        .prefers_dark = gez_prefers_dark(),
        .picked = if (picked_len > 0) picked[0..picked_len] else null,
    });
    gez_keep_storage();
}

fn start() !void {
    try frontend.makeRoms(threaded.io(), roms);
    try app.init(std.heap.c_allocator, threaded.io(), .{
        .config_path = home ++ "/config.zon",
        .state_path = home ++ "/state.zon",
        .start_directory = roms,
        .resources_dir = home ++ "/resources",
        .file_dialog = pickRom,
        .picker_top = roms,
        .can_quit = false,
    });
}

fn pickRom() void {
    gez_pick_rom();
}

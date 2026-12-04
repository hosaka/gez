//! gez without a window, to run a ROM from the command line, mostly the test ROMs

const std = @import("std");
const gb = @import("gez");

const build_options = @import("build_options");
const cli = @import("cli.zig");
const testrom = @import("testrom.zig");

test {
    _ = cli;
    _ = testrom;
}

pub fn main(init: std.process.Init) anyerror!u8 {
    const gpa = init.gpa;
    const io = init.io;

    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var stderr_buffer: [1024]u8 = undefined;
    var stderr = std.Io.File.stderr().writer(io, &stderr_buffer);
    const action = cli.parse(gpa, args[1..], &stderr.interface) catch |err| switch (err) {
        error.InvalidArguments => {
            try stderr.interface.flush();
            return 1;
        },
        else => |e| return e,
    };
    const options = switch (action) {
        .run => |options| options,
        .help => {
            var stdout_buffer: [1024]u8 = undefined;
            var stdout = std.Io.File.stdout().writer(io, &stdout_buffer);
            try cli.printHelp(&stdout.interface);
            try stdout.interface.flush();
            return 0;
        },
    };

    const bootrom = if (options.bootrom) |path| try readBootrom(io, path) else gb.bootrom.default;
    if (testrom.suiteOf(options.rom) == null) {
        try runPlain(gpa, io, options.rom, .{
            .bootrom = bootrom,
            .skip_bootrom = options.skip_bootrom,
        }, options.frames orelse cli.default_frames);
        return 0;
    }

    const result = try testrom.run(gpa, io, options.rom, .{
        .bootrom = bootrom,
        .skip_bootrom = options.skip_bootrom or options.bootrom == null,
        .frames = options.frames,
        .actual_dir = build_options.actual_dir,
        .echo_serial = true,
    });
    defer result.deinit(gpa);

    if (result.message.len > 0) std.debug.print("\n{s}\n", .{result.message});
    std.debug.print("[gez-headless] {t} after {} frames (~{}s emulated)\n", .{
        result.verdict, result.frames, result.frames / testrom.FramesPerSecond,
    });
    return switch (result.verdict) {
        .passed => 0,
        .failed => 1,
        .timed_out => 2,
    };
}

fn readBootrom(io: std.Io, path: []const u8) !gb.Bootrom {
    // one more than fits, to tell a file that's too big
    var buffer: [@sizeOf(gb.Bootrom) + 1]u8 = undefined;
    return gb.bootrom.from(try std.Io.Dir.cwd().readFile(io, path, &buffer));
}

fn runPlain(gpa: std.mem.Allocator, io: std.Io, path: []const u8, options: gb.Gameboy.Options, frames: u32) !void {
    const rom = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited);
    defer gpa.free(rom);
    std.log.debug("loaded {} bytes from {s}", .{ rom.len, path });

    // the cart keeps its own copy of the ROM
    var cart = try gb.Cart.init(gpa, rom);
    defer cart.deinit();

    const gameboy = try gpa.create(gb.Gameboy);
    defer gpa.destroy(gameboy);
    try gameboy.init(gpa);
    defer gameboy.deinit();
    try gameboy.insertCart(&cart);
    try gameboy.powerOn(options);

    for (0..frames) |_| {
        gameboy.tickOneFrame();
        std.debug.print("{s}", .{gameboy.serialOutput()});
        gameboy.clearSerial();
    }
    std.debug.print("\n[gez-headless] ran {} frames, PC=0x{X:0>4}\n", .{ frames, gameboy.cpu.reg.pc });
}

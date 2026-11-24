// Headless runner. Runs a ROM without a window and reports test results.
//
// Test ROMs print their results over the serial port. returning "Passed"
// or "Failed" with an exit code:
// 0 = passed, 1 = failed, 2 = no result before the frame limit

const std = @import("std");

const gb = @import("./gameboy.zig");

const FramesPerSecond = 60; // close enough, it's really ~59.7
const DefaultMaxFrames = 120 * FramesPerSecond; // 2 emulated minutes, cpu_instrs takes ~1

var gameboy: gb.Gameboy = undefined;

pub fn main(init: std.process.Init) anyerror!u8 {
    const allocator = init.gpa;
    const io = init.io;

    const args = try init.minimal.args.toSlice(init.arena.allocator());

    var filename: ?[]const u8 = null;
    var options: gb.Options = .{};
    var max_frames: usize = DefaultMaxFrames;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--skip-bootrom")) {
            options.skip_bootrom = true;
        } else if (std.mem.eql(u8, arg, "--frames") and i + 1 < args.len) {
            i += 1;
            max_frames = try std.fmt.parseInt(usize, args[i], 10);
        } else {
            filename = arg;
        }
    }

    if (filename == null) {
        std.debug.print("usage: gez-headless [--skip-bootrom] [--frames N] rom\n", .{});
        return error.MissingArgument;
    }

    const rom_buffer = try std.Io.Dir.cwd().readFileAlloc(io, filename.?, allocator, .unlimited);
    defer allocator.free(rom_buffer);

    // the cart keeps its own copy of the ROM
    var cart = try gb.Cart.init(allocator, rom_buffer);
    defer cart.deinit();

    try gameboy.init(allocator);
    defer gameboy.deinit();
    try gameboy.insertCart(&cart);
    try gameboy.powerOn(options);

    // everything the ROM has sent over serial so far, to look for the result in
    var transcript: std.ArrayList(u8) = .empty;
    defer transcript.deinit(allocator);

    var passed: ?bool = null;
    var frame: usize = 0;
    while (frame < max_frames) : (frame += 1) {
        gameboy.tickOneFrame();

        const serial = gameboy.serialOutput();
        if (serial.len == 0) continue;
        std.debug.print("{s}", .{serial});
        try transcript.appendSlice(allocator, serial);
        gameboy.clearSerial();

        if (passed == null) {
            if (std.mem.indexOf(u8, transcript.items, "Passed") != null) passed = true;
            if (std.mem.indexOf(u8, transcript.items, "Failed") != null) passed = false;
        }
        // let it finish the line
        if (passed != null and std.mem.endsWith(u8, transcript.items, "\n")) break;
    }

    if (passed) |ok| {
        std.debug.print("\n[gez-headless] {s} after {} frames (~{}s emulated)\n", .{
            if (ok) "PASSED" else "FAILED", frame + 1, (frame + 1) / FramesPerSecond,
        });
        return if (ok) 0 else 1;
    }

    std.debug.print("\n[gez-headless] no result after {} frames, PC=0x{X:0>4}\n", .{ max_frames, gameboy.cpu.reg.pc });
    return 2;
}

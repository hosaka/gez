const std = @import("std");
const rl = @import("raylib");
const gb = @import("./gameboy.zig");

pub fn main() anyerror!void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();

    const allocator = gpa.allocator();

    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);

    if (args.len < 2) {
        std.debug.print("usage: gez rom\n", .{});
        return error.MissingArgument;
    }

    // const filepath = try std.fs.realpath(args[1], out_buffer: *[max_path_bytes]u8)
    const filename = args[1];
    var file = std.fs.cwd().openFile(filename, .{ .mode = .read_only }) catch |err| switch (err) {
        error.FileNotFound => {
            std.debug.print("File not found: {s}", .{@errorName(err)});
            return;
        },
        else => {
            std.debug.print("Failed to read file: {s}", .{@errorName(err)});
            return;
        },
    };
    defer file.close();

    const rom_size = try file.getEndPos();
    const rom_buffer = try allocator.alloc(u8, rom_size);
    defer allocator.free(rom_buffer);
    const rom_bytes = try file.readAll(rom_buffer);
    std.debug.print("Loaded {} bytes from the ROM\n", .{rom_bytes});

    var gameboy = try gb.Gameboy.init(allocator, rom_buffer);
    defer gameboy.deinit();

    const screenWidth = 800;
    const screenHeight = 450;

    rl.initWindow(screenWidth, screenHeight, "gez");
    defer rl.closeWindow();

    rl.setTargetFPS(60);

    while (!rl.windowShouldClose()) {
        rl.beginDrawing();
        defer rl.endDrawing();

        rl.clearBackground(rl.Color.white);
        rl.drawText("Hello World", 190, 200, 30, rl.Color.light_gray);
    }
}

test "simple test" {
    var list = std.ArrayList(i32).init(std.testing.allocator);
    defer list.deinit(); // Try commenting this out and see if zig detects the memory leak!
    try list.append(42);
    try std.testing.expectEqual(@as(i32, 42), list.pop());
}

test "fuzz example" {
    const Context = struct {
        fn testOne(context: @This(), input: []const u8) anyerror!void {
            _ = context;
            // Try passing `--fuzz` to `zig build test` and see if it manages to fail this test case!
            try std.testing.expect(!std.mem.eql(u8, "canyoufindme", input));
        }
    };
    try std.testing.fuzz(Context{}, Context.testOne, .{});
}

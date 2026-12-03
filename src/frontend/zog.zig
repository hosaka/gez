//! gez's ZON files, the config and the state

const std = @import("std");

/// They're small, this is for one that's something else by mistake
const max_size: std.Io.Limit = .limited(1 << 20);

pub const ReadError = error{ OutOfMemory, Unreadable };

/// Puts what the file at `path` has in `value`, leaving what it doesn't have as it is. Its
/// strings go in `arena`. Whether it's there, as one that isn't leaves `value` as it was. So does
/// one that can't be read, and it's `error.Unreadable` with the reason logged to `log`.
pub fn read(comptime T: type, value: *T, gpa: std.mem.Allocator, arena: std.mem.Allocator, io: std.Io, path: []const u8, comptime log: type) ReadError!bool {
    const source = std.Io.Dir.cwd().readFileAllocOptions(io, path, gpa, max_size, .of(u8), 0) catch |err| switch (err) {
        error.FileNotFound => return false,
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            log.err("can't read {s}: {t}", .{ path, err });
            return error.Unreadable;
        },
    };
    defer gpa.free(source);

    // a mistake halfway through leaves it partly read, the defaults are kept instead
    var parsed = value.*;
    var diagnostics: std.zon.parse.Diagnostics = .{ .errors = &.{} };
    std.zon.parse.updateFromSlice(T, &parsed, .{ .gpa = gpa, .arena = arena, .source = source, .diagnostics = &diagnostics }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ParseZon => {
            log.err("{f}", .{diagnostics.fmt(path)});
            return error.Unreadable;
        },
    };
    value.* = parsed;
    return true;
}

/// To a file of its own that takes the place of the one at `path`, so a crash halfway through
/// doesn't lose it
pub fn write(io: std.Io, path: []const u8, value: anytype) !void {
    try makeDirFor(io, path);
    var file = try std.Io.Dir.cwd().createFileAtomic(io, path, .{ .replace = true });
    defer file.deinit(io);
    var buffer: [4096]u8 = undefined;
    var writer = file.file.writer(io, &buffer);
    const out = &writer.interface;
    std.zon.stringify.serialize(value, .{}, out) catch return writer.err orelse error.WriteFailed;
    out.writeByte('\n') catch return writer.err orelse error.WriteFailed;
    out.flush() catch return writer.err orelse error.WriteFailed;
    try file.replace(io);
}

/// Makes the directories the file at `path` goes in, the ones that aren't there yet only for the
/// user to see into, as the XDG spec has it for its own
fn makeDirFor(io: std.Io, path: []const u8) !void {
    const dir = std.fs.path.dirname(path) orelse return;
    const private: std.Io.File.Permissions = if (@hasDecl(std.Io.File.Permissions, "fromMode")) .fromMode(0o700) else .default_dir;
    _ = try std.Io.Dir.cwd().createDirPathStatus(io, dir, private);
}

const TestFile = struct {
    name: []const u8 = "gez",
    count: u8 = 1,
    nested: struct { on: bool = false, level: enum { low, high } = .low } = .{},
};

/// What's wrong with a file is logged as an error, which fails a test
const test_log = struct {
    pub fn err(comptime _: []const u8, _: anytype) void {}
};

test "what's written is read back, and what a file leaves out stays as it was" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    const dir = try std.fs.path.join(allocator, &.{ ".zig-cache", "tmp", &tmp.sub_path });
    defer allocator.free(dir);
    // the directory it goes in is made
    const path = try std.fs.path.join(allocator, &.{ dir, "made", "test.zon" });
    defer allocator.free(path);

    var value: TestFile = .{};
    try std.testing.expect(!try read(TestFile, &value, allocator, arena.allocator(), io, path, test_log));
    try std.testing.expectEqualDeep(TestFile{}, value);

    try write(io, path, TestFile{ .name = "zig", .count = 2, .nested = .{ .on = true } });
    var back: TestFile = .{ .count = 9, .nested = .{ .level = .high } };
    try std.testing.expect(try read(TestFile, &back, allocator, arena.allocator(), io, path, test_log));
    try std.testing.expectEqualDeep(TestFile{ .name = "zig", .count = 2, .nested = .{ .on = true, .level = .low } }, back);

    try tmp.dir.writeFile(io, .{ .sub_path = "made/test.zon", .data = ".{ .nested = .{ .level = .high } }" });
    var partial: TestFile = .{ .count = 3 };
    try std.testing.expect(try read(TestFile, &partial, allocator, arena.allocator(), io, path, test_log));
    try std.testing.expectEqualDeep(TestFile{ .count = 3, .nested = .{ .level = .high } }, partial);
}

test "a file with a mistake in it is left out entirely" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    const path = try std.fs.path.join(allocator, &.{ ".zig-cache", "tmp", &tmp.sub_path, "test.zon" });
    defer allocator.free(path);

    // the name's fine, but the count isn't, and the name's left out too
    try tmp.dir.writeFile(io, .{ .sub_path = "test.zon", .data = ".{ .name = \"zig\", .count = 300 }" });
    var value: TestFile = .{};
    try std.testing.expectError(error.Unreadable, read(TestFile, &value, allocator, arena.allocator(), io, path, test_log));
    try std.testing.expectEqualDeep(TestFile{}, value);
}

//! What gez remembers between runs, in state.zon

const std = @import("std");

const zog = @import("zog.zig");

const log = std.log.scoped(.state);

pub const State = @This();

pub const max_recent = 10;

gpa: std.mem.Allocator,
picker_directory: ?[]u8 = null,
/// absolute paths, the latest first, at most `max_recent`
recent_roms: std.ArrayList([]u8) = .empty,

/// As it's written
const File = struct {
    picker_directory: ?[]const u8 = null,
    recent_roms: []const []const u8 = &.{},
};

pub fn init(gpa: std.mem.Allocator) State {
    return .{ .gpa = gpa };
}

/// One that can't be read remembers nothing
pub fn read(gpa: std.mem.Allocator, io: std.Io, path: []const u8) error{OutOfMemory}!State {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var file: File = .{};
    _ = zog.read(File, &file, gpa, arena.allocator(), io, path, log) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        // and it's written over with what's remembered from now on
        error.Unreadable => return .init(gpa),
    };

    var state: State = .init(gpa);
    errdefer state.deinit();
    if (file.picker_directory) |directory| state.picker_directory = try gpa.dupe(u8, directory);
    // the oldest first, so the latest ends up at the top
    var oldest = file.recent_roms.len;
    while (oldest > 0) {
        oldest -= 1;
        try state.opened(file.recent_roms[oldest]);
    }
    return state;
}

pub fn deinit(self: *State) void {
    if (self.picker_directory) |directory| self.gpa.free(directory);
    for (self.recent_roms.items) |rom| self.gpa.free(rom);
    self.recent_roms.deinit(self.gpa);
}

pub fn write(self: *const State, io: std.Io, path: []const u8) !void {
    try zog.write(io, path, File{
        .picker_directory = self.picker_directory,
        .recent_roms = self.recent_roms.items,
    });
}

/// The ROM at `path` goes to the top, or moves up to it
pub fn opened(self: *State, path: []const u8) error{OutOfMemory}!void {
    for (self.recent_roms.items, 0..) |rom, i| {
        if (!std.mem.eql(u8, rom, path)) continue;
        @memmove(self.recent_roms.items[1 .. i + 1], self.recent_roms.items[0..i]);
        self.recent_roms.items[0] = rom;
        return;
    }
    const rom = try self.gpa.dupe(u8, path);
    errdefer self.gpa.free(rom);
    if (self.recent_roms.items.len == max_recent) self.gpa.free(self.recent_roms.pop().?);
    try self.recent_roms.insert(self.gpa, 0, rom);
}

/// Whether it's moved
pub fn setPickerDirectory(self: *State, directory: []const u8) error{OutOfMemory}!bool {
    if (self.picker_directory) |old| if (std.mem.eql(u8, old, directory)) return false;
    const copy = try self.gpa.dupe(u8, directory);
    if (self.picker_directory) |old| self.gpa.free(old);
    self.picker_directory = copy;
    return true;
}

const testing = std.testing;

fn expectRecent(state: *const State, expected: []const []const u8) !void {
    try testing.expectEqual(expected.len, state.recent_roms.items.len);
    for (expected, state.recent_roms.items) |e, rom| try testing.expectEqualStrings(e, rom);
}

test "the latest ROM's at the top, one that's opened again moves up, and the oldest go" {
    var state: State = .init(testing.allocator);
    defer state.deinit();
    try state.opened("/a.gb");
    try state.opened("/b.gb");
    try state.opened("/c.gb");
    try expectRecent(&state, &.{ "/c.gb", "/b.gb", "/a.gb" });

    try state.opened("/a.gb");
    try expectRecent(&state, &.{ "/a.gb", "/c.gb", "/b.gb" });
    try state.opened("/a.gb");
    try expectRecent(&state, &.{ "/a.gb", "/c.gb", "/b.gb" });

    for (0..max_recent) |i| {
        var name: [16]u8 = undefined;
        try state.opened(try std.fmt.bufPrint(&name, "/{d}.gb", .{i}));
    }
    try testing.expectEqual(max_recent, state.recent_roms.items.len);
    try testing.expectEqualStrings("/9.gb", state.recent_roms.items[0]);
    try testing.expectEqualStrings("/0.gb", state.recent_roms.items[max_recent - 1]);
}

test "what's remembered is written and read back, and nothing's remembered without a file" {
    const allocator = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fs.path.join(allocator, &.{ ".zig-cache", "tmp", &tmp.sub_path, "gez", "state.zon" });
    defer allocator.free(path);

    var none = try read(allocator, io, path);
    defer none.deinit();
    try testing.expectEqual(null, none.picker_directory);
    try testing.expectEqual(0, none.recent_roms.items.len);

    var state: State = .init(allocator);
    defer state.deinit();
    try testing.expect(try state.setPickerDirectory("/roms"));
    try testing.expect(try state.setPickerDirectory("/roms/homebrew"));
    try testing.expect(!try state.setPickerDirectory("/roms/homebrew"));
    try state.opened("/roms/a.gb");
    try state.opened("/roms/homebrew/b.gb");
    try state.write(io, path);

    var back = try read(allocator, io, path);
    defer back.deinit();
    try testing.expectEqualStrings("/roms/homebrew", back.picker_directory.?);
    try expectRecent(&back, &.{ "/roms/homebrew/b.gb", "/roms/a.gb" });
}

test "a state file with too many ROMs keeps the latest ones" {
    const allocator = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fs.path.join(allocator, &.{ ".zig-cache", "tmp", &tmp.sub_path, "state.zon" });
    defer allocator.free(path);

    try tmp.dir.writeFile(io, .{ .sub_path = "state.zon", .data =
        \\.{ .recent_roms = .{ "/0.gb", "/1.gb", "/2.gb", "/3.gb", "/4.gb", "/5.gb", "/6.gb", "/7.gb", "/8.gb", "/9.gb", "/10.gb", "/1.gb" } }
    });
    var state = try read(allocator, io, path);
    defer state.deinit();
    try expectRecent(&state, &.{ "/0.gb", "/1.gb", "/2.gb", "/3.gb", "/4.gb", "/5.gb", "/6.gb", "/7.gb", "/8.gb", "/9.gb" });
}

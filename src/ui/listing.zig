//! What's in a directory, the way the ROM picker shows it: the directories in it and then the
//! ROMs, each sorted by name. Hidden files, and files that aren't ROMs, are left out.

const std = @import("std");
const Io = std.Io;

pub const Listing = @This();

pub const Kind = enum { directory, rom };

pub const Entry = struct {
    name: []const u8,
    kind: Kind,
};

arena: std.heap.ArenaAllocator,
/// the directory, as it was given
path: []const u8,
entries: []const Entry,
/// why the directory couldn't be read, there are no entries then
failure: ?anyerror,

/// Lists the directory at `path`. One that can't be read gives an empty listing with the reason.
pub fn read(gpa: std.mem.Allocator, io: Io, path: []const u8) error{OutOfMemory}!Listing {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const allocator = arena.allocator();

    const owned_path = try allocator.dupe(u8, path);
    var entries: std.ArrayList(Entry) = .empty;
    const failure: ?anyerror = if (collect(allocator, io, owned_path, &entries)) null else |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => err,
    };
    if (failure != null) entries.clearRetainingCapacity();
    std.mem.sort(Entry, entries.items, {}, before);

    return .{ .arena = arena, .path = owned_path, .entries = entries.items, .failure = failure };
}

pub fn deinit(self: *Listing) void {
    self.arena.deinit();
}

/// The directory it's in, null at the root
pub fn parent(self: *const Listing) ?[]const u8 {
    return std.fs.path.dirname(self.path);
}

/// Whether the file's named like a Game Boy ROM, .gb or .gbc
pub fn isRomName(name: []const u8) bool {
    const extension = std.fs.path.extension(name);
    return std.ascii.eqlIgnoreCase(extension, ".gb") or std.ascii.eqlIgnoreCase(extension, ".gbc");
}

fn collect(allocator: std.mem.Allocator, io: Io, path: []const u8, entries: *std.ArrayList(Entry)) !void {
    var dir = try Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
    defer dir.close(io);

    var iterator = dir.iterate();
    while (try iterator.next(io)) |entry| {
        if (entry.name.len == 0 or entry.name[0] == '.') continue;
        // a link counts as what it points at
        const kind = if (entry.kind == .sym_link)
            (dir.statFile(io, entry.name, .{}) catch continue).kind
        else
            entry.kind;
        const listed: Kind = switch (kind) {
            .directory => .directory,
            .file => if (isRomName(entry.name)) .rom else continue,
            else => continue,
        };
        try entries.append(allocator, .{ .name = try allocator.dupe(u8, entry.name), .kind = listed });
    }
}

/// Directories first, then by name without minding case
fn before(_: void, a: Entry, b: Entry) bool {
    if (a.kind != b.kind) return a.kind == .directory;
    return switch (std.ascii.orderIgnoreCase(a.name, b.name)) {
        .lt => true,
        .gt => false,
        .eq => std.mem.lessThan(u8, a.name, b.name),
    };
}

test "directories then ROMs, by name, and nothing else" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_][]const u8{ "tetris.gb", "Alleyway.GB", "zelda.gbc", "notes.txt", ".hidden.gb", "gb" }) |name| {
        try tmp.dir.writeFile(io, .{ .sub_path = name, .data = "" });
    }
    for ([_][]const u8{ "translations", "Homebrew", ".git" }) |name| {
        try tmp.dir.createDir(io, name, .default_dir);
    }

    const path = try std.fs.path.join(std.testing.allocator, &.{ ".zig-cache", "tmp", &tmp.sub_path });
    defer std.testing.allocator.free(path);
    var listing = try read(std.testing.allocator, io, path);
    defer listing.deinit();

    try std.testing.expectEqual(null, listing.failure);
    const expected = [_]Entry{
        .{ .name = "Homebrew", .kind = .directory },
        .{ .name = "translations", .kind = .directory },
        .{ .name = "Alleyway.GB", .kind = .rom },
        .{ .name = "tetris.gb", .kind = .rom },
        .{ .name = "zelda.gbc", .kind = .rom },
    };
    try std.testing.expectEqual(expected.len, listing.entries.len);
    for (expected, listing.entries) |want, got| {
        try std.testing.expectEqualStrings(want.name, got.name);
        try std.testing.expectEqual(want.kind, got.kind);
    }
}

test "a directory that isn't there lists nothing, and says why" {
    var listing = try read(std.testing.allocator, std.testing.io, "no/such/directory");
    defer listing.deinit();
    try std.testing.expectEqual(error.FileNotFound, listing.failure.?);
    try std.testing.expectEqual(0, listing.entries.len);
}

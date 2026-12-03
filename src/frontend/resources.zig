//! gez's resources that aren't built into it, the fonts to pick from, in a directory the
//! platform has for them

const std = @import("std");

pub const Resources = @This();

/// it might not be there
dir: []const u8,

/// The .ttf and .otf files in fonts/, by name. None if there's no fonts/.
pub fn fonts(self: Resources, allocator: std.mem.Allocator, io: std.Io) ![]const []const u8 {
    const path = try std.fs.path.join(allocator, &.{ self.dir, "fonts" });
    defer allocator.free(path);
    var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch return &.{};
    defer dir.close(io);

    var names: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (names.items) |name| allocator.free(name);
        names.deinit(allocator);
    }
    var entries = dir.iterate();
    while (try entries.next(io)) |entry| {
        if (entry.kind != .file and entry.kind != .sym_link) continue;
        if (!isFontName(entry.name)) continue;
        try names.append(allocator, try allocator.dupe(u8, entry.name));
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn before(_: void, a: []const u8, b: []const u8) bool {
            return std.ascii.lessThanIgnoreCase(a, b);
        }
    }.before);
    return names.toOwnedSlice(allocator);
}

pub fn freeFonts(allocator: std.mem.Allocator, names: []const []const u8) void {
    for (names) |name| allocator.free(name);
    allocator.free(names);
}

/// The font file `name` from fonts/
pub fn readFont(self: Resources, allocator: std.mem.Allocator, io: std.Io, name: []const u8) ![]u8 {
    const path = try std.fs.path.join(allocator, &.{ self.dir, "fonts", name });
    defer allocator.free(path);
    return std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited);
}

fn isFontName(name: []const u8) bool {
    const extension = std.fs.path.extension(name);
    return std.ascii.eqlIgnoreCase(extension, ".ttf") or std.ascii.eqlIgnoreCase(extension, ".otf");
}

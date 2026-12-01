//! gez's resources, found next to its executable the way they're installed: <prefix>/bin/gez
//! and <prefix>/share/gez/resources. That's zig-out for a local build, and /usr or anywhere else
//! for a package.

const std = @import("std");

pub const Resources = @This();

/// absolute, though it might not be there
dir: []u8,

/// The resources for the executable in `exe_dir`
pub fn find(allocator: std.mem.Allocator, exe_dir: []const u8) !Resources {
    return .{ .dir = try std.fs.path.resolveAlloc(allocator, &.{ exe_dir, "..", "share", "gez", "resources" }) };
}

pub fn deinit(self: *Resources, allocator: std.mem.Allocator) void {
    allocator.free(self.dir);
}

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

test "the resources are in share/gez next to bin" {
    var resources: Resources = try .find(std.testing.allocator, "/usr/bin");
    defer resources.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("/usr/share/gez/resources", resources.dir);
}

//! The themes in themes/ next to the config, a .zon file each, to pick from in the settings as
//! well as the default one

const std = @import("std");

const theme = @import("ui/theme.zig");
const zog = @import("zog.zig");

/// As it's written, raygui's colours for each variant
const File = struct {
    light: ?theme.Style = null,
    dark: ?theme.Style = null,
};

const Found = struct { name: []const u8, variants: theme.Variants };

/// The ones in `dir_path` by their file's name without .zon, sorted, in `arena`. One that can't
/// be read is left out, saying why to `log`. None if there's no `dir_path`.
pub fn read(gpa: std.mem.Allocator, arena: std.mem.Allocator, io: std.Io, dir_path: []const u8, comptime log: type) !theme.Themes {
    var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return .{},
        else => |e| return e,
    };
    defer dir.close(io);

    var found: std.ArrayList(Found) = .empty;
    defer found.deinit(gpa);
    var entries = dir.iterate();
    while (try entries.next(io)) |entry| {
        if (entry.kind != .file and entry.kind != .sym_link) continue;
        if (!std.ascii.eqlIgnoreCase(std.fs.path.extension(entry.name), ".zon")) continue;
        const path = try std.fs.path.join(gpa, &.{ dir_path, entry.name });
        defer gpa.free(path);

        var file: File = .{};
        _ = zog.read(File, &file, gpa, arena, io, path, log) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Unreadable => continue,
        };
        const variants = theme.Variants.fromStyles(file.light, file.dark) orelse {
            log.warn("{s} has neither a .light nor a .dark theme", .{path});
            continue;
        };
        try found.append(gpa, .{ .name = try arena.dupe(u8, std.fs.path.stem(entry.name)), .variants = variants });
    }

    std.mem.sort(Found, found.items, {}, struct {
        fn before(_: void, a: Found, b: Found) bool {
            return std.ascii.lessThanIgnoreCase(a.name, b.name);
        }
    }.before);
    const names = try arena.alloc([]const u8, found.items.len);
    const variants = try arena.alloc(theme.Variants, found.items.len);
    for (found.items, names, variants) |one, *name, *variant| {
        name.* = one.name;
        variant.* = one.variants;
    }
    return .{ .names = names, .variants = variants };
}

/// What's wrong with a theme is logged as an error, which fails a test
const quiet = struct {
    pub fn err(comptime _: []const u8, _: anytype) void {}
    pub fn warn(comptime _: []const u8, _: anytype) void {}
};

test "the themes are by name, the ones with a mistake or no variant left out" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    const dir = try std.fs.path.join(allocator, &.{ ".zig-cache", "tmp", &tmp.sub_path });
    defer allocator.free(dir);

    const raygui_light = try zonOf(allocator, theme.raygui_default);
    defer allocator.free(raygui_light);
    const raygui_dark = try zonOf(allocator, theme.raygui_dark);
    defer allocator.free(raygui_dark);
    const both = try std.fmt.allocPrint(allocator, ".{{ .light = {s}, .dark = {s} }}", .{ raygui_light, raygui_dark });
    defer allocator.free(both);
    var night = theme.raygui_dark;
    night.led = 0xffb4abff;
    const night_dark = try zonOf(allocator, night);
    defer allocator.free(night_dark);
    const dark_only = try std.fmt.allocPrint(allocator, ".{{ .dark = {s} }}", .{night_dark});
    defer allocator.free(dark_only);

    try tmp.dir.writeFile(io, .{ .sub_path = "raygui.zon", .data = both });
    try tmp.dir.writeFile(io, .{ .sub_path = "Night.zon", .data = dark_only });
    try tmp.dir.writeFile(io, .{ .sub_path = "empty.zon", .data = ".{}" });
    try tmp.dir.writeFile(io, .{ .sub_path = "short.zon", .data = ".{ .light = .{ .background = 0xffffffff } }" });
    try tmp.dir.writeFile(io, .{ .sub_path = "notes.txt", .data = "not a theme" });

    const themes = try read(allocator, arena.allocator(), io, dir, quiet);
    try std.testing.expectEqual(2, themes.names.len);
    try std.testing.expectEqualStrings("Night", themes.names[0]);
    try std.testing.expectEqualStrings("raygui", themes.names[1]);
    try std.testing.expectEqualDeep(theme.Variants.default, themes.find("raygui").?.*);
    try std.testing.expectEqualDeep(theme.Theme.fromStyle(night), themes.find("Night").?.light);
}

test "there are no themes without the directory" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const themes = try read(std.testing.allocator, arena.allocator(), std.testing.io, ".zig-cache/tmp/no-themes-here", quiet);
    try std.testing.expectEqual(0, themes.names.len);
}

fn zonOf(allocator: std.mem.Allocator, style: theme.Style) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();
    try std.zon.stringify.serialize(style, .{ .whitespace = false }, &out.writer);
    return out.toOwnedSlice();
}

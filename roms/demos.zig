//! The ROMs gez comes with, and their credits, so there's something to play

pub const files = [_]struct { name: []const u8, data: []const u8 }{
    .{ .name = "oh.gb", .data = @embedFile("oh.gb") },
    .{ .name = "oh.txt", .data = @embedFile("oh.txt") },
    .{ .name = "pocket.gb", .data = @embedFile("pocket.gb") },
    .{ .name = "pocket.txt", .data = @embedFile("pocket.txt") },
};

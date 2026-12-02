//! The bootrom: the 256 bytes a DMG runs when it's switched on, sitting over the start of the
//! cart's ROM until it writes to BANK. It shows the logo, plays the chime, and hands over to the
//! cart at 0x0100 with the registers set the way games expect.
//! https://gbdev.io/pandocs/Power_Up_Sequence.html

const std = @import("std");

pub const Bootrom = [0x100]u8;

/// The one gez runs unless it's given another.
pub const default: Bootrom = embedded: {
    const bytes = @embedFile("bootrom");
    if (bytes.len != @sizeOf(Bootrom)) @compileError(std.fmt.comptimePrint(
        "-Dbootrom: a DMG bootrom is {} bytes, this one's {}",
        .{ @sizeOf(Bootrom), bytes.len },
    ));
    break :embedded bytes.*;
};

/// `bytes` as a bootrom, if they're the right size for one
pub fn from(bytes: []const u8) error{NotABootrom}!Bootrom {
    if (bytes.len != @sizeOf(Bootrom)) return error.NotABootrom;
    return bytes[0..@sizeOf(Bootrom)].*;
}

/// The bootrom in the file at `path`
pub fn read(io: std.Io, path: []const u8) !Bootrom {
    // one more than fits, to tell a file that's too big
    var buffer: [@sizeOf(Bootrom) + 1]u8 = undefined;
    return from(try std.Io.Dir.cwd().readFile(io, path, &buffer));
}

test "a bootrom is 256 bytes, no more and no less" {
    const bytes: [0x101]u8 = @splat(0x31);
    try std.testing.expectEqual(0x31, (try from(bytes[0..0x100]))[0xFF]);
    try std.testing.expectError(error.NotABootrom, from(bytes[0..0xFF]));
    try std.testing.expectError(error.NotABootrom, from(&bytes));
}

//! Text cut short with … to fit in a width

const std = @import("std");
const cl = @import("zclay");

const MeasureText = @import("context.zig").MeasureText;

/// `text`, or as much of it as fits in `width` with … after it, put in `buffer`. It's never cut in
/// the middle of a character, or after a space.
pub fn fit(measure: MeasureText, config: *cl.TextElementConfig, text: []const u8, width: f32, buffer: []u8) []const u8 {
    if (measure(text, config, {}).w <= width) return text;
    var end = text.len;
    while (end > 0) {
        end -= 1;
        // back to the start of the character
        while (end > 0 and text[end] & 0xC0 == 0x80) end -= 1;
        const kept = std.mem.trimEnd(u8, text[0..end], " ");
        const label = std.fmt.bufPrint(buffer, "{s}…", .{kept}) catch continue;
        if (measure(label, config, {}).w <= width) return label;
    }
    return "…";
}

/// Every character 10 wide
fn measureTens(text: []const u8, _: *cl.TextElementConfig, _: void) cl.Dimensions {
    const count = std.unicode.utf8CountCodepoints(text) catch text.len;
    return .{ .w = @floatFromInt(count * 10), .h = 10 };
}

fn testFit(text: []const u8, width: f32) []const u8 {
    const buffer = struct {
        var bytes: [64]u8 = undefined;
    };
    var config: cl.TextElementConfig = .{};
    return fit(measureTens, &config, text, width, &buffer.bytes);
}

test "text that fits is left as it is" {
    try std.testing.expectEqualStrings("TETRIS", testFit("TETRIS", 60));
}

test "text that doesn't fit is cut short with …" {
    try std.testing.expectEqualStrings("POKEMON…", testFit("POKEMON RED", 80));
    // not "AB …"
    try std.testing.expectEqualStrings("AB…", testFit("AB CD", 40));
    // not half an É
    try std.testing.expectEqualStrings("CAFÉ…", testFit("CAFÉS DU MONDE", 50));
    try std.testing.expectEqualStrings("…", testFit("TETRIS", 5));
}

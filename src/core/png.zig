//! Just enough PNG to read the expected screens that come with the test ROMs, and to
//! write our own screen out when it doesn't match.
//! https://www.w3.org/TR/png-3/

const std = @import("std");
const flate = std.compress.flate;
const Allocator = std.mem.Allocator;

pub const Rgb = struct { r: u8, g: u8, b: u8 };

pub const Image = struct {
    width: u32,
    height: u32,
    /// row by row from the top, alpha is dropped
    pixels: []Rgb,

    pub fn deinit(self: Image, allocator: Allocator) void {
        allocator.free(self.pixels);
    }

    pub fn at(self: Image, x: usize, y: usize) Rgb {
        return self.pixels[y * self.width + x];
    }
};

const signature = "\x89PNG\r\n\x1a\n";

const ColorType = enum(u8) {
    gray = 0,
    rgb = 2,
    palette = 3,
    gray_alpha = 4,
    rgba = 6,
    _,

    fn channels(self: ColorType) ?u8 {
        return switch (self) {
            .gray, .palette => 1,
            .gray_alpha => 2,
            .rgb => 3,
            .rgba => 4,
            _ => null,
        };
    }
};

pub fn decode(allocator: Allocator, data: []const u8) !Image {
    if (!std.mem.startsWith(u8, data, signature)) return error.NotPng;

    var width: u32 = 0;
    var height: u32 = 0;
    var bit_depth: u8 = 0;
    var color_type: ColorType = .gray;
    var palette: [256]Rgb = undefined;
    var palette_len: usize = 0;
    // the image data can be split over several IDAT chunks, it's one zlib stream
    var idat: std.ArrayList(u8) = .empty;
    defer idat.deinit(allocator);

    // chunks: length, type, data, CRC of type and data
    var pos: usize = signature.len;
    while (true) {
        if (data.len < pos + 12) return error.Truncated;
        const len = std.mem.readInt(u32, data[pos..][0..4], .big);
        if (data.len < pos + 12 + len) return error.Truncated;
        const chunk_type = data[pos + 4 ..][0..4];
        const body = data[pos + 8 ..][0..len];
        const crc = std.mem.readInt(u32, data[pos + 8 + len ..][0..4], .big);
        if (std.hash.Crc32.hash(data[pos + 4 .. pos + 8 + len]) != crc) return error.BadCrc;
        pos += 12 + len;

        if (std.mem.eql(u8, chunk_type, "IHDR")) {
            if (len != 13) return error.BadHeader;
            width = std.mem.readInt(u32, body[0..4], .big);
            height = std.mem.readInt(u32, body[4..8], .big);
            bit_depth = body[8];
            color_type = @fromBackingInt(body[9]);
            if (body[10] != 0 or body[11] != 0) return error.BadHeader; // compression, filter method
            if (body[12] != 0) return error.Interlaced;
        } else if (std.mem.eql(u8, chunk_type, "PLTE")) {
            palette_len = @min(len / 3, palette.len);
            for (palette[0..palette_len], 0..) |*entry, i| {
                entry.* = .{ .r = body[i * 3], .g = body[i * 3 + 1], .b = body[i * 3 + 2] };
            }
        } else if (std.mem.eql(u8, chunk_type, "IDAT")) {
            try idat.appendSlice(allocator, body);
        } else if (std.mem.eql(u8, chunk_type, "IEND")) {
            break;
        }
        // anything else (gamma, text, ...) doesn't change the pixels
    }

    const channels = color_type.channels() orelse return error.BadHeader;
    switch (bit_depth) {
        1, 2, 4 => if (color_type != .gray and color_type != .palette) return error.BadHeader,
        8 => {},
        16 => if (color_type == .palette) return error.BadHeader,
        else => return error.BadHeader,
    }
    const bits_per_pixel = @as(usize, channels) * bit_depth;
    const stride = (width * bits_per_pixel + 7) / 8;

    var in: std.Io.Reader = .fixed(idat.items);
    var zlib: flate.Decompress = .init(&in, .zlib, &.{});
    const raw = try zlib.reader.allocRemaining(allocator, .unlimited);
    defer allocator.free(raw);
    if (raw.len != height * (stride + 1)) return error.Truncated;

    // every row starts with a filter type, the bytes are differences from their neighbours
    const scanlines = try allocator.alloc(u8, height * stride);
    defer allocator.free(scanlines);
    const left_distance = @max(1, bits_per_pixel / 8); // to the same channel of the pixel on the left
    for (0..height) |y| {
        const filter = raw[y * (stride + 1)];
        const filtered = raw[y * (stride + 1) + 1 ..][0..stride];
        const row = scanlines[y * stride ..][0..stride];
        const above: ?[]const u8 = if (y > 0) scanlines[(y - 1) * stride ..][0..stride] else null;
        for (row, filtered, 0..) |*out, byte, i| {
            const a: u8 = if (i >= left_distance) row[i - left_distance] else 0;
            const b: u8 = if (above) |prev| prev[i] else 0;
            const c: u8 = if (above != null and i >= left_distance) above.?[i - left_distance] else 0;
            out.* = byte +% switch (filter) {
                0 => 0,
                1 => a,
                2 => b,
                3 => @as(u8, @intCast((@as(u16, a) + b) / 2)),
                4 => paeth(a, b, c),
                else => return error.BadFilter,
            };
        }
    }

    const pixels = try allocator.alloc(Rgb, @as(usize, width) * height);
    errdefer allocator.free(pixels);
    for (0..height) |y| {
        const row = scanlines[y * stride ..][0..stride];
        for (0..width) |x| {
            const first = x * channels;
            pixels[y * width + x] = switch (color_type) {
                .gray, .gray_alpha => gray: {
                    const v = to8(sample(row, first, bit_depth), bit_depth);
                    break :gray .{ .r = v, .g = v, .b = v };
                },
                .rgb, .rgba => .{
                    .r = to8(sample(row, first, bit_depth), bit_depth),
                    .g = to8(sample(row, first + 1, bit_depth), bit_depth),
                    .b = to8(sample(row, first + 2, bit_depth), bit_depth),
                },
                .palette => entry: {
                    const index = sample(row, first, bit_depth);
                    if (index >= palette_len) return error.BadPalette;
                    break :entry palette[index];
                },
                _ => unreachable,
            };
        }
    }

    return .{ .width = width, .height = height, .pixels = pixels };
}

/// Sample number `index` in a row. Below 8 bits they're packed, leftmost in the high bits.
fn sample(row: []const u8, index: usize, bit_depth: u8) u16 {
    return switch (bit_depth) {
        8 => row[index],
        16 => std.mem.readInt(u16, row[index * 2 ..][0..2], .big),
        else => packed_sample: {
            const bit = index * bit_depth;
            const shift: u3 = @intCast(8 - bit_depth - bit % 8);
            const mask = (@as(u8, 1) << @intCast(bit_depth)) - 1;
            break :packed_sample (row[bit / 8] >> shift) & mask;
        },
    };
}

/// Scale a sample to 0-255, e.g. 2 bits: 0, 1, 2, 3 -> 0x00, 0x55, 0xAA, 0xFF
fn to8(value: u16, bit_depth: u8) u8 {
    if (bit_depth == 16) return @intCast(value >> 8);
    const max = (@as(u32, 1) << @intCast(bit_depth)) - 1;
    return @intCast(@as(u32, value) * 255 / max);
}

/// Whichever of left, above and upper-left is closest to left + above - upper left
fn paeth(a: u8, b: u8, c: u8) u8 {
    const p = @as(i16, a) + b - c;
    const pa = @abs(p - a);
    const pb = @abs(p - b);
    const pc = @abs(p - c);
    if (pa <= pb and pa <= pc) return a;
    if (pb <= pc) return b;
    return c;
}

/// An 8-bit grayscale PNG of `gray`, one byte per pixel row by row. Caller owns the result.
pub fn encodeGray(allocator: Allocator, width: u32, height: u32, gray: []const u8) ![]u8 {
    std.debug.assert(gray.len == @as(usize, width) * height);

    // filter type 0 (none) at the start of every row
    const raw = try allocator.alloc(u8, height * (width + 1));
    defer allocator.free(raw);
    for (0..height) |y| {
        raw[y * (width + 1)] = 0;
        @memcpy(raw[y * (width + 1) + 1 ..][0..width], gray[y * width ..][0..width]);
    }

    var compressed: std.Io.Writer.Allocating = try .initCapacity(allocator, 4096);
    defer compressed.deinit();
    const window = try allocator.alloc(u8, flate.max_window_len);
    defer allocator.free(window);
    var zlib = try flate.Compress.init(&compressed.writer, window, .zlib, .default);
    try zlib.writer.writeAll(raw);
    try zlib.finish();

    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], width, .big);
    std.mem.writeInt(u32, ihdr[4..8], height, .big);
    ihdr[8..].* = .{ 8, @backingInt(ColorType.gray), 0, 0, 0 };

    var out: std.Io.Writer.Allocating = try .initCapacity(allocator, compressed.written().len + 64);
    errdefer out.deinit();
    try out.writer.writeAll(signature);
    try writeChunk(&out.writer, "IHDR", &ihdr);
    try writeChunk(&out.writer, "IDAT", compressed.written());
    try writeChunk(&out.writer, "IEND", "");
    return out.toOwnedSlice();
}

fn writeChunk(w: *std.Io.Writer, chunk_type: *const [4]u8, body: []const u8) !void {
    try w.writeInt(u32, @intCast(body.len), .big);
    try w.writeAll(chunk_type);
    try w.writeAll(body);
    var crc = std.hash.Crc32.init();
    crc.update(chunk_type);
    crc.update(body);
    try w.writeInt(u32, crc.final(), .big);
}

const testing = std.testing;

test "a grayscale image survives encoding and decoding" {
    const width = 7;
    const height = 3;
    var gray: [width * height]u8 = undefined;
    for (&gray, 0..) |*g, i| g.* = @intCast(i * 12);

    const encoded = try encodeGray(testing.allocator, width, height, &gray);
    defer testing.allocator.free(encoded);
    const image = try decode(testing.allocator, encoded);
    defer image.deinit(testing.allocator);

    try testing.expectEqual(width, image.width);
    try testing.expectEqual(height, image.height);
    for (gray, image.pixels) |g, pixel| {
        try testing.expectEqual(Rgb{ .r = g, .g = g, .b = g }, pixel);
    }
}

test "packed samples and the Paeth filter" {
    // 2-bit gray: 0b00_01_10_11 is the 4 pixels 0x00, 0x55, 0xAA, 0xFF
    try testing.expectEqual(1, sample(&.{0b00_01_10_11}, 1, 2));
    try testing.expectEqual(3, sample(&.{0b00_01_10_11}, 3, 2));
    try testing.expectEqual(0x55, to8(1, 2));
    try testing.expectEqual(0xAA, to8(2, 2));
    try testing.expectEqual(10, paeth(10, 20, 20)); // p = 10, left is spot on
    try testing.expectEqual(20, paeth(10, 20, 10)); // p = 20, above is spot on
}

//! Save states: the console and the cart in its slot as they are at one moment, to carry on from
//! there later.
//!
//! A state is every field of theirs one after the other, each in as few whole bytes as it fits in,
//! little-endian, and gzipped. That's only read back by a gez whose fields are the same, so it
//! starts with a fingerprint of them, which changes when they do. The fields that aren't the
//! hardware's state, like the pointers from one part to another, are in `skipped`, and left as they
//! are when a state's loaded.

const std = @import("std");
const flate = std.compress.flate;

const Apu = @import("./apu.zig").Apu;
const Cart = @import("./cart.zig").Cart;
const Cpu = @import("./cpu.zig").Cpu;
const Gameboy = @import("./gameboy.zig").Gameboy;
const mbc = @import("./mbc.zig");
const Mmu = @import("./memory.zig").Mmu;
const Ppu = @import("./ppu.zig").Ppu;
const Serial = @import("./serial.zig").Serial;

/// What a state starts with, once it's unzipped
const Magic = "GEZ";

/// Goes up when what a saved field means changes but the fields themselves don't, so states from
/// before aren't loaded as if they meant the same
const Revision = 1;

/// Changes whenever the fields that are saved do, or `Revision` does
const Fingerprint: u64 = fingerprint: {
    @setEvalBranchQuota(1_000_000);
    const spelled = std.fmt.comptimePrint("{d}", .{Revision}) ++ layout(Gameboy) ++ layout(Cart);
    break :fingerprint std.hash.Fnv1a_64.hash(spelled);
};

/// Far more than any state unzips to, the biggest is about 220 KiB: 64 KiB of the address space,
/// 128 KiB of cart RAM and the screen
const MaxStateSize = 1024 * 1024;

/// The fields of each part that aren't saved
fn skipped(comptime T: type) []const std.meta.FieldEnum(T) {
    return switch (T) {
        Cpu => &.{ .mmu, .ppu, .fixed },
        Ppu => &.{.mmu},
        Mmu => &.{ .cart, .bootrom, .allocator, .wram0, .wram1, .oam, .hram },
        Apu => &.{ .sample_rate, .charge, .samples, .sample_count },
        Serial => &.{.out},
        Cart => &.{ .allocator, .rom, .battery, .header, .unsaved },
        mbc.MbcNone, mbc.Mbc1, mbc.Mbc2, mbc.Mbc3, mbc.Mbc5 => &.{ .rom, .ram },
        else => &.{},
    };
}

pub const SaveError = error{ NoGame, OutOfMemory } || std.Io.Writer.Error;

pub const LoadError = error{
    NoGame,
    NotAState,
    /// saved by a gez whose fields are different
    WrongGez,
    /// saved while another ROM was in the slot
    WrongRom,
    /// it doesn't unzip, ends early, goes on too long or has a value in it that the field can't have
    CorruptState,
    OutOfMemory,
};

/// Writes the console's state, with `now` (the Unix time) for MBC3's clock to catch up from. It has
/// to be switched on with a cart in.
pub fn save(allocator: std.mem.Allocator, w: *std.Io.Writer, gameboy: *const Gameboy, now: i64) SaveError!void {
    const cart = try running(gameboy);
    var state: std.Io.Writer.Allocating = .init(allocator);
    defer state.deinit();
    writeState(&state.writer, gameboy, cart, now) catch return error.OutOfMemory;
    try gzip(allocator, w, state.written());
}

/// Puts the console back the way `file`, written by `save`, has it. It has to be switched on with the
/// same cart in as when it was saved. A state that can't be loaded leaves the console as it was.
pub fn load(allocator: std.mem.Allocator, gameboy: *Gameboy, file: []const u8, now: i64) LoadError!void {
    const cart = try running(gameboy);
    const state = try gunzip(allocator, file);
    defer allocator.free(state);

    var r: std.Io.Reader = .fixed(state);
    const start = r.takeArray(Magic.len) catch return error.NotAState;
    if (!std.mem.eql(u8, start, Magic)) return error.NotAState;
    if ((r.takeInt(u64, .little) catch return error.CorruptState) != Fingerprint) return error.WrongGez;
    if ((r.takeInt(u32, .little) catch return error.CorruptState) != std.hash.Crc32.hash(cart.rom)) return error.WrongRom;
    const saved_at = r.takeInt(i64, .little) catch return error.CorruptState;

    // the console as it is, to put back if the state turns out to be broken partway through
    var before: std.Io.Writer.Allocating = .init(allocator);
    defer before.deinit();
    write(&before.writer, Gameboy, gameboy) catch return error.OutOfMemory;
    write(&before.writer, Cart, cart) catch return error.OutOfMemory;
    errdefer {
        var undo: std.Io.Reader = .fixed(before.written());
        read(&undo, Gameboy, gameboy) catch unreachable;
        read(&undo, Cart, cart) catch unreachable;
    }

    read(&r, Gameboy, gameboy) catch return error.CorruptState;
    read(&r, Cart, cart) catch return error.CorruptState;
    if (r.bufferedLen() != 0) return error.CorruptState;

    // the battery kept the clock going in the meantime
    if (cart.mbc.rtc()) |rtc| if (now > saved_at) rtc.advance(@intCast(@as(i128, now) - saved_at));
    // what the battery keeps isn't what was last saved any more
    if (cart.battery) cart.unsaved = .{};
}

/// The cart in the console, if it's switched on with one in
fn running(gameboy: *const Gameboy) error{NoGame}!*Cart {
    if (!gameboy.isPoweredOn()) return error.NoGame;
    return gameboy.insertedCart() orelse error.NoGame;
}

/// A state before it's zipped
fn writeState(w: *std.Io.Writer, gameboy: *const Gameboy, cart: *const Cart, now: i64) std.Io.Writer.Error!void {
    try w.writeAll(Magic);
    try w.writeInt(u64, Fingerprint, .little);
    try w.writeInt(u32, std.hash.Crc32.hash(cart.rom), .little);
    try w.writeInt(i64, now, .little);
    try write(w, Gameboy, gameboy);
    try write(w, Cart, cart);
}

/// Zips `bytes` into `w`. Most of a state is the same few bytes over and over: the parts of the
/// address space that nothing's at, the screen's 4 shades and whatever cart RAM the game isn't using.
fn gzip(allocator: std.mem.Allocator, w: *std.Io.Writer, bytes: []const u8) SaveError!void {
    // too big for the stack
    const compress = try allocator.create(flate.Compress);
    defer allocator.destroy(compress);
    const window = try allocator.alloc(u8, flate.max_window_len);
    defer allocator.free(window);

    // it needs more than 8 bytes of `w`'s buffer, and an allocating writer's starts out empty
    try w.rebase(0, 9);
    compress.* = try .init(w, window, .gzip, .default);
    try compress.writer.writeAll(bytes);
    try compress.finish();
}

/// What `gzip` zipped
fn gunzip(allocator: std.mem.Allocator, file: []const u8) LoadError![]u8 {
    var zipped: std.Io.Reader = .fixed(file);
    var decompress: flate.Decompress = .init(&zipped, .gzip, &.{});
    const state = decompress.reader.allocRemaining(allocator, .limited(MaxStateSize)) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.StreamTooLong => error.CorruptState,
        // something that isn't zipped isn't a state, but one that doesn't unzip is a broken one
        error.ReadFailed => if ((decompress.err orelse error.ReadFailed) == error.BadGzipHeader) error.NotAState else error.CorruptState,
    };
    errdefer allocator.free(state);
    // the decompressor reads the checksum and size at the end, but leaves checking them to us
    const end = decompress.container_metadata.gzip;
    if (end.crc != std.hash.Crc32.hash(state) or end.count != @as(u32, @truncate(state.len))) return error.CorruptState;
    return state;
}

fn write(w: *std.Io.Writer, comptime T: type, value: *const T) std.Io.Writer.Error!void {
    switch (@typeInfo(T)) {
        .void => {},
        .bool => try w.writeByte(@intFromBool(value.*)),
        .int => try w.writeInt(std.math.ByteAlignedInt(T), value.*, .little),
        .float => |info| try w.writeInt(@Int(.unsigned, info.bits), @bitCast(value.*), .little),
        .@"enum" => |info| try write(w, info.tag_type, &@backingInt(value.*)),
        .array => |info| if (info.child == u8) {
            try w.writeAll(value);
        } else for (value) |*item| try write(w, info.child, item),
        .optional => |info| {
            try write(w, bool, &(value.* != null));
            if (value.*) |*payload| try write(w, info.child, payload);
        },
        // a slice is saved as what's in it, and read back into the one that's there
        .pointer => |info| {
            try w.writeInt(u32, @intCast(value.*.len), .little);
            if (info.child == u8) {
                try w.writeAll(value.*);
            } else for (value.*) |*item| try write(w, info.child, item);
        },
        .@"struct" => |info| if (info.layout == .@"packed") {
            try write(w, info.backing_integer.?, &@as(info.backing_integer.?, @bitCast(value.*)));
        } else inline for (comptime savedFields(T)) |name| {
            try write(w, @FieldType(T, name), &@field(value.*, name));
        },
        .@"union" => |info| if (info.layout == .@"packed") {
            try write(w, info.backing_integer.?, &@as(info.backing_integer.?, @bitCast(value.*)));
        } else switch (value.*) {
            inline else => |*payload, tag| {
                try write(w, @TypeOf(tag), &tag);
                try write(w, @TypeOf(payload.*), payload);
            },
        },
        else => unsaveable(T),
    }
}

const ReadError = std.Io.Reader.Error || error{CorruptState};

/// Reads into what's there, the fields that aren't saved keep what they have
fn read(r: *std.Io.Reader, comptime T: type, into: *T) ReadError!void {
    switch (@typeInfo(T)) {
        .void => {},
        .bool => into.* = switch (try r.takeByte()) {
            0 => false,
            1 => true,
            else => return error.CorruptState,
        },
        .int => into.* = std.math.cast(T, try r.takeInt(std.math.ByteAlignedInt(T), .little)) orelse return error.CorruptState,
        .float => |info| into.* = @bitCast(try r.takeInt(@Int(.unsigned, info.bits), .little)),
        .@"enum" => |info| {
            var tag: info.tag_type = undefined;
            try read(r, info.tag_type, &tag);
            into.* = std.enums.fromInt(T, tag) orelse return error.CorruptState;
        },
        .array => |info| if (info.child == u8) {
            try r.readSliceAll(into);
        } else for (into) |*item| try read(r, info.child, item),
        .optional => |info| {
            var some: bool = undefined;
            try read(r, bool, &some);
            // what isn't saved can't be made up, or put back if loading fails, so it can't come or go
            if (some != (into.* != null) and comptime !savedWhole(info.child)) return error.CorruptState;
            if (!some) {
                into.* = null;
                return;
            }
            if (into.* == null) into.* = @as(info.child, undefined);
            try read(r, info.child, &into.*.?);
        },
        .pointer => |info| {
            if (try r.takeInt(u32, .little) != into.*.len) return error.CorruptState;
            if (info.child == u8) {
                try r.readSliceAll(into.*);
            } else for (into.*) |*item| try read(r, info.child, item);
        },
        .@"struct" => |info| if (info.layout == .@"packed") {
            var backing: info.backing_integer.? = undefined;
            try read(r, info.backing_integer.?, &backing);
            into.* = @bitCast(backing);
        } else inline for (comptime savedFields(T)) |name| {
            try read(r, @FieldType(T, name), &@field(into.*, name));
        },
        .@"union" => |info| if (info.layout == .@"packed") {
            var backing: info.backing_integer.? = undefined;
            try read(r, info.backing_integer.?, &backing);
            into.* = @bitCast(backing);
        } else {
            const Tag = info.tag_type orelse unsaveable(T);
            var tag: Tag = undefined;
            try read(r, Tag, &tag);
            switch (tag) {
                inline else => |which| {
                    const name = @tagName(which);
                    if (std.meta.activeTag(into.*) != which) {
                        // like an optional's payload
                        if (comptime !savedWhole(T)) return error.CorruptState;
                        into.* = @unionInit(T, name, undefined);
                    }
                    try read(r, @FieldType(T, name), &@field(into.*, name));
                },
            }
        },
        else => unsaveable(T),
    }
}

/// The fields of a struct that are saved, in order
fn savedFields(comptime T: type) []const [:0]const u8 {
    @setEvalBranchQuota(100_000);
    const Field = std.meta.FieldEnum(T);
    const skip: std.EnumSet(Field) = .initMany(skipped(T));
    var names: [std.enums.values(Field).len][:0]const u8 = undefined;
    var count: usize = 0;
    for (std.enums.values(Field)) |field| {
        if (skip.contains(field)) continue;
        names[count] = @tagName(field);
        count += 1;
    }
    const saved = names[0..count].*;
    return &saved;
}

/// Whether all of a `T` is saved, so one can be read from nothing
fn savedWhole(comptime T: type) bool {
    @setEvalBranchQuota(100_000);
    return switch (@typeInfo(T)) {
        .@"struct" => |info| info.layout == .@"packed" or (skipped(T).len == 0 and for (savedFields(T)) |name| {
            if (!savedWhole(@FieldType(T, name))) break false;
        } else true),
        .@"union" => |info| for (info.field_types) |Payload| {
            if (!savedWhole(Payload)) break false;
        } else true,
        .array => |info| savedWhole(info.child),
        .optional => |info| savedWhole(info.child),
        // what's in a slice is read into the one that's there
        .pointer => false,
        else => true,
    };
}

/// The saved fields of a `T` spelled out, every type's the same as another with the same layout
fn layout(comptime T: type) []const u8 {
    @setEvalBranchQuota(100_000);
    return switch (@typeInfo(T)) {
        .void => "void",
        .bool => "bool",
        .int => |info| std.fmt.comptimePrint("{c}{d}", .{ @as(u8, if (info.signedness == .signed) 'i' else 'u'), info.bits }),
        .float => |info| std.fmt.comptimePrint("f{d}", .{info.bits}),
        .@"enum" => |info| spelled: {
            var spelled: []const u8 = "enum(" ++ layout(info.tag_type) ++ "){";
            for (info.field_names, info.field_values) |name, value| {
                spelled = spelled ++ std.fmt.comptimePrint("{s}={d},", .{ name, value });
            }
            break :spelled spelled ++ "}";
        },
        .array => |info| std.fmt.comptimePrint("[{d}]", .{info.len}) ++ layout(info.child),
        .optional => |info| "?" ++ layout(info.child),
        .pointer => |info| if (info.size != .slice or info.attrs.@"const") unsaveable(T) else "[]" ++ layout(info.child),
        .@"struct" => |info| spelled: {
            if (info.layout == .@"packed") break :spelled "packed(" ++ layout(info.backing_integer.?) ++ ")" ++ fieldsLayout(T, info.field_names);
            break :spelled fieldsLayout(T, savedFields(T));
        },
        .@"union" => |info| if (info.layout == .@"packed")
            "packed(" ++ layout(info.backing_integer.?) ++ ")" ++ fieldsLayout(T, info.field_names)
        else if (info.tag_type) |Tag|
            "union(" ++ layout(Tag) ++ ")" ++ fieldsLayout(T, info.field_names)
        else
            unsaveable(T),
        else => unsaveable(T),
    };
}

fn fieldsLayout(comptime T: type, comptime names: []const [:0]const u8) []const u8 {
    var spelled: []const u8 = "{";
    for (names) |name| spelled = spelled ++ name ++ ":" ++ layout(@FieldType(T, name)) ++ ",";
    return spelled ++ "}";
}

fn unsaveable(comptime T: type) noreturn {
    @compileError("a " ++ @typeName(T) ++ " can't go in a save state, the field it's in needs to be in `skipped`");
}

const testing = std.testing;

test "the fingerprint goes by the fields that are saved" {
    const Saved = struct { a: u8, b: ?enum { x, y } };
    try testing.expectEqualStrings("{a:u8,b:?enum(u1){x=0,y=1,},}", comptime layout(Saved));
    try testing.expect(!std.mem.eql(u8, comptime layout(Saved), comptime layout(struct { b: ?enum { x, y }, a: u8 })));
    try testing.expect(!std.mem.eql(u8, comptime layout(Saved), comptime layout(struct { a: u16, b: ?enum { x, y } })));
    // what's skipped isn't in it
    try testing.expect(std.mem.indexOf(u8, comptime layout(Serial), "sb:u8") != null);
    try testing.expect(std.mem.indexOf(u8, comptime layout(Serial), "out:") == null);
}

/// An MBC cart with RAM that runs a loop at 0x0150, adding 1 to the start of the cart's RAM and
/// copying DIV to the start of WRAM
fn testRom(cart_type: Cart.CartType) [2 * 0x4000]u8 {
    var rom: [2 * 0x4000]u8 = @splat(0);
    rom[0x0100..0x0104].* = .{ 0x00, 0xC3, 0x50, 0x01 }; // nop; jp $0150
    rom[0x0147] = @backingInt(cart_type);
    rom[0x0149] = 0x02; // 8 KiB of RAM
    const code = [_]u8{
        0x3E, 0x0A, // ld a, $0A
        0xEA, 0x00, 0x00, // ld ($0000), a: RAM on
        0x21, 0x00, 0xA0, // ld hl, $A000
        0x34, // loop: inc (hl)
        0xF0, 0x04, // ldh a, (DIV)
        0xEA, 0x00, 0xC0, // ld ($C000), a
        0x18, 0xF8, // jr loop
    };
    rom[0x0150..][0..code.len].* = code;
    return rom;
}

/// A console switched on with its own cart, made from `rom`
const TestConsole = struct {
    cart: Cart,
    gameboy: Gameboy,

    fn init(self: *TestConsole, rom: []const u8, options: Gameboy.Options) !void {
        self.cart = try Cart.init(testing.allocator, rom);
        errdefer self.cart.deinit();
        try self.gameboy.init(testing.allocator);
        errdefer self.gameboy.deinit();
        try self.gameboy.insertCart(&self.cart);
        try self.gameboy.powerOn(options);
    }

    fn deinit(self: *TestConsole) void {
        self.gameboy.deinit();
        self.cart.deinit();
    }

    /// Its state as it is now, saved at 0 seconds past 1970
    fn zipped(self: *TestConsole) ![]u8 {
        var w: std.Io.Writer.Allocating = .init(testing.allocator);
        defer w.deinit();
        try save(testing.allocator, &w.writer, &self.gameboy, 0);
        return w.toOwnedSlice();
    }

    /// The same, before it's zipped
    fn unzipped(self: *TestConsole) ![]u8 {
        var w: std.Io.Writer.Allocating = .init(testing.allocator);
        defer w.deinit();
        try writeState(&w.writer, &self.gameboy, &self.cart, 0);
        return w.toOwnedSlice();
    }

    /// Loads a state that's been unzipped, after zipping it again
    fn loadUnzipped(self: *TestConsole, state: []const u8) !void {
        var w: std.Io.Writer.Allocating = .init(testing.allocator);
        defer w.deinit();
        try gzip(testing.allocator, &w.writer, state);
        try load(testing.allocator, &self.gameboy, w.written(), 0);
    }
};

test "a state loaded into another console carries on just like the one it was saved from" {
    var rom = testRom(.mbc1_ram_battery);
    var console: TestConsole = undefined;
    try console.init(&rom, .{ .skip_bootrom = true });
    defer console.deinit();
    console.gameboy.tickOneFrame();
    for (0..1234) |_| _ = console.gameboy.step(); // partway through a line
    const file = try console.zipped();
    defer testing.allocator.free(file);
    const unzipped = try console.unzipped();
    defer testing.allocator.free(unzipped);
    try testing.expect(file.len < unzipped.len / 4);

    // one that's somewhere else entirely, running the bootrom
    var other: TestConsole = undefined;
    try other.init(&rom, .{});
    defer other.deinit();
    for (0..5000) |_| _ = other.gameboy.step();
    try load(testing.allocator, &other.gameboy, file, 0);
    try testing.expectEqualSlices(u8, console.cart.ram, other.cart.ram);

    for (0..2) |_| {
        console.gameboy.tickOneFrame();
        other.gameboy.tickOneFrame();
    }
    const expected = try console.unzipped();
    defer testing.allocator.free(expected);
    const actual = try other.unzipped();
    defer testing.allocator.free(actual);
    try testing.expectEqualSlices(u8, expected, actual);
}

test "a state that can't be loaded leaves the console as it was" {
    var rom = testRom(.mbc1_ram_battery);
    var console: TestConsole = undefined;
    try console.init(&rom, .{ .skip_bootrom = true });
    defer console.deinit();
    console.gameboy.tickOneFrame();
    const file = try console.zipped();
    defer testing.allocator.free(file);
    const state = try console.unzipped();
    defer testing.allocator.free(state);
    console.gameboy.tickOneFrame();
    const before = try console.unzipped();
    defer testing.allocator.free(before);

    // one that isn't zipped, and one that doesn't unzip
    try testing.expectError(error.NotAState, load(testing.allocator, &console.gameboy, state, 0));
    const broken = try testing.allocator.dupe(u8, file);
    defer testing.allocator.free(broken);
    broken[broken.len / 2] +%= 1;
    try testing.expectError(error.CorruptState, load(testing.allocator, &console.gameboy, broken, 0));

    const changed = try testing.allocator.dupe(u8, state);
    defer testing.allocator.free(changed);
    changed[0] +%= 1;
    try testing.expectError(error.NotAState, console.loadUnzipped(changed));
    @memcpy(changed, state);
    changed[Magic.len] +%= 1;
    try testing.expectError(error.WrongGez, console.loadUnzipped(changed));
    // by the time it's found to be short, all but the last byte's been loaded
    try testing.expectError(error.CorruptState, console.loadUnzipped(state[0 .. state.len - 1]));
    const longer = try std.mem.concat(testing.allocator, u8, &.{ state, &[_]u8{0} });
    defer testing.allocator.free(longer);
    try testing.expectError(error.CorruptState, console.loadUnzipped(longer));

    const after = try console.unzipped();
    defer testing.allocator.free(after);
    try testing.expectEqualSlices(u8, before, after);

    // another ROM, even one that's only a byte different
    var other_rom = rom;
    other_rom[0x7FFF] = 0x01;
    var other: TestConsole = undefined;
    try other.init(&other_rom, .{ .skip_bootrom = true });
    defer other.deinit();
    try testing.expectError(error.WrongRom, load(testing.allocator, &other.gameboy, file, 0));

    // without a game running there's nothing to save, or load into
    console.gameboy.powerOff();
    try testing.expectError(error.NoGame, load(testing.allocator, &console.gameboy, file, 0));
    try testing.expectError(error.NoGame, console.zipped());
}

test "a zipped state with any of its bytes changed doesn't unzip to anything else" {
    var rom = testRom(.mbc1_ram_battery);
    var console: TestConsole = undefined;
    try console.init(&rom, .{ .skip_bootrom = true });
    defer console.deinit();
    console.gameboy.tickOneFrame();
    const file = try console.zipped();
    defer testing.allocator.free(file);
    const state = try console.unzipped();
    defer testing.allocator.free(state);

    // gzip's 10 byte header has the time in it, which isn't checked
    const broken = try testing.allocator.dupe(u8, file);
    defer testing.allocator.free(broken);
    for (0..64) |i| {
        const at = 10 + i * (file.len - 10) / 64;
        @memcpy(broken, file);
        broken[at] +%= 1;
        if (gunzip(testing.allocator, broken)) |unzipped| {
            defer testing.allocator.free(unzipped);
            try testing.expectEqualSlices(u8, state, unzipped);
        } else |err| try testing.expectEqual(error.CorruptState, err);
    }
}

test "MBC3's clock catches up on the time since the state was saved, and the battery's RAM needs saving" {
    var rom = testRom(.mbc3_timer_ram_battery);
    var console: TestConsole = undefined;
    try console.init(&rom, .{ .skip_bootrom = true });
    defer console.deinit();
    console.cart.mbc.rtc().?.write(.hours, 5);
    var w: std.Io.Writer.Allocating = .init(testing.allocator);
    defer w.deinit();
    try save(testing.allocator, &w.writer, &console.gameboy, 1000);

    console.cart.unsaved = null;
    try load(testing.allocator, &console.gameboy, w.written(), 1000 + 2 * std.time.s_per_hour);
    try testing.expectEqual(7, console.cart.mbc.rtc().?.live.hours);
    try testing.expect(console.cart.unsaved != null);
}

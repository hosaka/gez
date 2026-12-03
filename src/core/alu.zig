//! The ALU. It's 8 bits wide, and works out a result and the flags from its operands, while
//! the instructions decide where those come from and where the result goes.
//! https://gbdev.io/pandocs/CPU_Registers_and_Flags.html
//! https://rgbds.gbdev.io/docs/v0.9.1/gbz80.7 (what each instruction does to the flags)

const std = @import("std");

/// The F register, its low 4 bits are always 0
pub const Flags = packed struct(u8) {
    _: u4 = 0,
    c: bool = false, // carry, out of bit 7 or borrowed into it
    h: bool = false, // half carry, out of bit 3 or borrowed into it
    n: bool = false, // it was a subtraction, which DAA goes by
    z: bool = false, // the result's 0
};

pub const Result = struct { value: u8, flags: Flags };
pub const Result16 = struct { value: u16, flags: Flags };

/// ADD and ADC
pub fn add(a: u8, b: u8, carry: bool) Result {
    const c: u8 = @intFromBool(carry);
    const sum = @as(u9, a) + b + c;
    const value: u8 = @truncate(sum);
    return .{ .value = value, .flags = .{
        .z = value == 0,
        .h = (a & 0x0F) + (b & 0x0F) + c > 0x0F,
        .c = sum > 0xFF,
    } };
}

/// SUB, SBC, and CP, which only keeps the flags
pub fn sub(a: u8, b: u8, carry: bool) Result {
    const c: u8 = @intFromBool(carry);
    const value = a -% b -% c;
    return .{ .value = value, .flags = .{
        .z = value == 0,
        .n = true,
        .h = (a & 0x0F) < (b & 0x0F) + c,
        .c = @as(u9, a) < @as(u9, b) + c,
    } };
}

pub fn and_(a: u8, b: u8) Result {
    const value = a & b;
    return .{ .value = value, .flags = .{ .z = value == 0, .h = true } };
}

pub fn xor(a: u8, b: u8) Result {
    const value = a ^ b;
    return .{ .value = value, .flags = .{ .z = value == 0 } };
}

pub fn or_(a: u8, b: u8) Result {
    const value = a | b;
    return .{ .value = value, .flags = .{ .z = value == 0 } };
}

/// INC leaves the carry as it was
pub fn inc(a: u8, carry: bool) Result {
    const value = a +% 1;
    return .{ .value = value, .flags = .{ .z = value == 0, .h = a & 0x0F == 0x0F, .c = carry } };
}

/// DEC leaves the carry as it was
pub fn dec(a: u8, carry: bool) Result {
    const value = a -% 1;
    return .{ .value = value, .flags = .{ .z = value == 0, .n = true, .h = a & 0x0F == 0, .c = carry } };
}

pub const Rotation = enum { rlc, rrc, rl, rr, sla, sra, swap, srl };

/// The rotations and shifts. The bit shifted out goes to the carry, and RL and RR rotate `carry`
/// in.
pub fn rotate(rotation: Rotation, a: u8, carry: bool) Result {
    const in: u8 = @intFromBool(carry);
    const value = switch (rotation) {
        .rlc => a << 1 | a >> 7,
        .rrc => a >> 1 | a << 7,
        .rl => a << 1 | in,
        .rr => a >> 1 | in << 7,
        .sla => a << 1,
        .sra => a >> 1 | (a & 0x80),
        .swap => a << 4 | a >> 4,
        .srl => a >> 1,
    };
    const out = switch (rotation) {
        .rlc, .rl, .sla => a & 0x80 != 0,
        .rrc, .rr, .sra, .srl => a & 0x01 != 0,
        .swap => false,
    };
    return .{ .value = value, .flags = .{ .z = value == 0, .c = out } };
}

/// BIT: Z is whether bit `n` is clear, and the carry's left as it was
pub fn bit(a: u8, n: u3, carry: bool) Flags {
    return .{ .z = a & (@as(u8, 1) << n) == 0, .h = true, .c = carry };
}

/// DAA turns A back into BCD after adding or subtracting two BCD numbers. N says which it was, and
/// H and C which digits went past 9.
pub fn daa(a: u8, flags: Flags) Result {
    var value = a;
    var carry = flags.c;
    if (!flags.n) {
        if (flags.c or a > 0x99) {
            value +%= 0x60;
            carry = true;
        }
        if (flags.h or a & 0x0F > 0x09) value +%= 0x06;
    } else {
        if (flags.c) value -%= 0x60;
        if (flags.h) value -%= 0x06;
    }
    return .{ .value = value, .flags = .{ .z = value == 0, .n = flags.n, .c = carry } };
}

/// CPL
pub fn cpl(a: u8, flags: Flags) Result {
    return .{ .value = ~a, .flags = .{ .z = flags.z, .n = true, .h = true, .c = flags.c } };
}

/// SCF
pub fn scf(flags: Flags) Flags {
    return .{ .z = flags.z, .c = true };
}

/// CCF
pub fn ccf(flags: Flags) Flags {
    return .{ .z = flags.z, .c = !flags.c };
}

/// ADD HL,r16 takes two goes, the low bytes and then the high bytes with the carry, so its half
/// carry's out of bit 11 and its carry out of bit 15. Z is left as it was.
pub fn add16(a: u16, b: u16, flags: Flags) Result16 {
    const low = add(@truncate(a), @truncate(b), false);
    const high = add(@truncate(a >> 8), @truncate(b >> 8), low.flags.c);
    return .{
        .value = @as(u16, high.value) << 8 | low.value,
        .flags = .{ .z = flags.z, .h = high.flags.h, .c = high.flags.c },
    };
}

/// SP plus a signed offset, for ADD SP,e8 and LD HL,SP+e8. The low byte of SP and the offset go
/// through the ALU and its flags are the ones kept, so they're out of bits 3 and 7 even when the
/// offset's negative. The high byte's only adjusted for the carry and the sign.
pub fn addOffset(sp: u16, offset: u8) Result16 {
    const low = add(@truncate(sp), offset, false);
    const delta: u16 = @bitCast(@as(i16, @as(i8, @bitCast(offset))));
    return .{ .value = sp +% delta, .flags = .{ .h = low.flags.h, .c = low.flags.c } };
}

const testing = std.testing;

test "the half carry's out of bit 3, and the carry out of bit 7" {
    try testing.expectEqual(Result{ .value = 0x10, .flags = .{ .h = true } }, add(0x0F, 0x01, false));
    try testing.expectEqual(Result{ .value = 0x00, .flags = .{ .z = true, .h = true, .c = true } }, add(0xFF, 0x01, false));
    try testing.expectEqual(Result{ .value = 0x10, .flags = .{ .h = true } }, add(0x0F, 0x00, true)); // ADC
}

test "subtracting borrows into bits 3 and 7, and the carry's borrowed too with SBC" {
    try testing.expectEqual(Result{ .value = 0x0F, .flags = .{ .n = true, .h = true } }, sub(0x10, 0x01, false));
    try testing.expectEqual(Result{ .value = 0xFF, .flags = .{ .n = true, .h = true, .c = true } }, sub(0x00, 0x01, false));
    try testing.expectEqual(Result{ .value = 0x00, .flags = .{ .z = true, .n = true, .h = true } }, sub(0x10, 0x0F, true));
}

test "INC and DEC leave the carry alone" {
    try testing.expectEqual(Result{ .value = 0x00, .flags = .{ .z = true, .h = true, .c = true } }, inc(0xFF, true));
    try testing.expectEqual(Result{ .value = 0x0F, .flags = .{ .n = true, .h = true } }, dec(0x10, false));
}

test "DAA puts BCD right after adding or subtracting" {
    // 15 + 27 = 0x3C, which is 42
    try testing.expectEqual(Result{ .value = 0x42, .flags = .{} }, daa(add(0x15, 0x27, false).value, .{}));
    // 99 + 1 = 0x9A, which is 100: 00 and a carry
    try testing.expectEqual(Result{ .value = 0x00, .flags = .{ .z = true, .c = true } }, daa(0x9A, .{}));
    // 42 - 15 = 0x2D with a half borrow, which is 27
    const difference = sub(0x42, 0x15, false);
    try testing.expectEqual(Result{ .value = 0x27, .flags = .{ .n = true } }, daa(difference.value, difference.flags));
}

test "the rotations and shifts put what's shifted out in the carry" {
    try testing.expectEqual(Result{ .value = 0x01, .flags = .{ .c = true } }, rotate(.rlc, 0x80, false));
    try testing.expectEqual(Result{ .value = 0x00, .flags = .{ .z = true, .c = true } }, rotate(.rl, 0x80, false));
    try testing.expectEqual(Result{ .value = 0x80, .flags = .{} }, rotate(.rr, 0x00, true));
    try testing.expectEqual(Result{ .value = 0xC0, .flags = .{ .c = true } }, rotate(.sra, 0x81, false)); // bit 7 stays
    try testing.expectEqual(Result{ .value = 0x21, .flags = .{} }, rotate(.swap, 0x12, true));
}

test "BIT sets Z for a clear bit and leaves the carry" {
    try testing.expectEqual(Flags{ .z = true, .h = true, .c = true }, bit(0x7F, 7, true));
    try testing.expectEqual(Flags{ .h = true }, bit(0x80, 7, false));
}

test "ADD HL,r16's flags are from the high bytes, bits 11 and 15" {
    try testing.expectEqual(Result16{ .value = 0x1000, .flags = .{ .h = true } }, add16(0x0FFF, 0x0001, .{}));
    try testing.expectEqual(Result16{ .value = 0x0000, .flags = .{ .z = true, .h = true, .c = true } }, add16(0xFFFF, 0x0001, .{ .z = true }));
}

test "SP plus a negative offset still carries out of the low byte" {
    // SP - 1, but 0xFF + 0xFF carries out of bits 3 and 7
    try testing.expectEqual(Result16{ .value = 0x00FE, .flags = .{ .h = true, .c = true } }, addOffset(0x00FF, 0xFF));
    try testing.expectEqual(Result16{ .value = 0xFFFF, .flags = .{} }, addOffset(0x0000, 0xFF));
}

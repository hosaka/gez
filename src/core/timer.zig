//! DIV, TIMA, TMA and TAC.
//! https://gbdev.io/pandocs/Timer_and_Divider_Registers.html
//! https://gbdev.io/pandocs/Timer_Obscure_Behaviour.html

const std = @import("std");

const IO = @import("./memory.zig").IO;

pub const Timer = @This();

const TAC_ENABLE: u8 = 1 << 2;

/// The system counter, it goes up every T-cycle and DIV is its top byte
counter: u16 = 0,
tima: u8 = 0,
tma: u8 = 0,
tac: u8 = 0,
overflowed: bool = false, // TIMA overflowed in the last M-cycle ("cycle A"), it reads 0 until TMA is copied in
reloading: bool = false, // TMA was copied into TIMA in this M-cycle ("cycle B")

/// Returns whether the timer interrupt fires.
pub fn tick(self: *Timer) bool {
    self.reloading = false;
    var interrupt = false;
    if (self.overflowed) {
        // a cycle after the overflow, TMA goes into TIMA and the interrupt fires
        self.overflowed = false;
        self.reloading = true;
        self.tima = self.tma;
        interrupt = true;
    }

    const before = self.input();
    self.counter +%= 4;
    self.tickOnFallingEdge(before);
    return interrupt;
}

pub fn read(self: *const Timer, addr: u16) u8 {
    return switch (addr) {
        IO.DIV => @truncate(self.counter >> 8),
        IO.TIMA => self.tima,
        IO.TMA => self.tma,
        IO.TAC => self.tac,
        else => unreachable,
    };
}

pub fn write(self: *Timer, addr: u16, value: u8) void {
    const before = self.input();
    switch (addr) {
        // writing anything resets the whole counter
        IO.DIV => self.counter = 0,
        IO.TIMA => {
            // in cycle A the write wins and there's no reload, in cycle B TMA wins
            if (self.reloading) return;
            self.overflowed = false;
            self.tima = value;
        },
        IO.TMA => {
            self.tma = value;
            if (self.reloading) self.tima = value;
        },
        IO.TAC => self.tac = value,
        else => unreachable,
    }
    // resetting the counter or changing TAC can drop the input too
    self.tickOnFallingEdge(before);
}

/// What TIMA counts the falling edges of. The counter bit TAC picks, if the timer is on
fn input(self: *const Timer) bool {
    if (self.tac & TAC_ENABLE == 0) return false;
    const bit: u16 = switch (@as(u2, @truncate(self.tac))) {
        0b00 => 1 << 9, // 4096 Hz   (every 1024 T-cycles)
        0b01 => 1 << 3, // 262144 Hz (every 16)
        0b10 => 1 << 5, // 65536 Hz  (every 64)
        0b11 => 1 << 7, // 16384 Hz  (every 256)
    };
    return self.counter & bit != 0;
}

fn tickOnFallingEdge(self: *Timer, before: bool) void {
    if (!before or self.input()) return;
    if (self.tima == 0xFF) {
        self.tima = 0;
        self.overflowed = true;
    } else {
        self.tima += 1;
    }
}

const testing = std.testing;

/// A timer with TIMA at `tima`, counting every 16 T-cycles, 4 T-cycles before the next ticks
fn testTimer(tima: u8) Timer {
    return .{ .counter = 0x000C, .tima = tima, .tma = 0x23, .tac = TAC_ENABLE | 0b01 };
}

test "TIMA reads 0 for an M-cycle after it overflows, then TMA is copied in and the interrupt fires" {
    var timer = testTimer(0xFF);
    try testing.expect(!timer.tick()); // overflows: cycle A
    try testing.expectEqual(0x00, timer.read(IO.TIMA));
    try testing.expect(timer.tick()); // cycle B
    try testing.expectEqual(0x23, timer.read(IO.TIMA));
}

test "writing TIMA in cycle A cancels the reload and the interrupt" {
    var timer = testTimer(0xFF);
    _ = timer.tick();
    timer.write(IO.TIMA, 0x42);
    try testing.expect(!timer.tick());
    try testing.expectEqual(0x42, timer.read(IO.TIMA));
}

test "in cycle B TIMA writes are ignored, and TMA writes go into TIMA too" {
    var timer = testTimer(0xFF);
    _ = timer.tick();
    _ = timer.tick();
    timer.write(IO.TIMA, 0x42);
    try testing.expectEqual(0x23, timer.read(IO.TIMA));
    timer.write(IO.TMA, 0x55);
    try testing.expectEqual(0x55, timer.read(IO.TIMA));
}

test "resetting DIV while the selected bit is 1 ticks TIMA" {
    var timer = testTimer(0x10);
    timer.counter = 0x0008; // bit 3 is set
    timer.write(IO.DIV, 0);
    try testing.expectEqual(0x11, timer.read(IO.TIMA));
    timer.write(IO.DIV, 0); // already 0, no edge this time
    try testing.expectEqual(0x11, timer.read(IO.TIMA));
}

test "turning the timer off while the selected bit is 1 ticks TIMA on a DMG" {
    var timer = testTimer(0x10);
    timer.counter = 0x0008;
    timer.write(IO.TAC, 0b01); // off
    try testing.expectEqual(0x11, timer.read(IO.TIMA));
}

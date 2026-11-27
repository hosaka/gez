//! The serial port, SB and SC. There's never a link cable, so whatever's sent is just collected,
//! and 1s come in from the other end.
//! https://gbdev.io/pandocs/Serial_Data_Transfer_(Link_Cable).html

const std = @import("std");

const IO = @import("./memory.zig").IO;

pub const Serial = @This();

const SC_TRANSFER: u8 = 1 << 7;
const SC_INTERNAL_CLOCK: u8 = 1 << 0;

/// What's been sent
out: std.ArrayList(u8) = .empty,
sb: u8 = 0,
sc: u8 = 0,
/// Bits of the transfer still to go, 0 if there isn't one
bits: u4 = 0,
/// The counter bit the serial clock comes from, as of the last M-cycle
clock: bool = false,

pub fn deinit(self: *Serial, allocator: std.mem.Allocator) void {
    self.out.deinit(allocator);
}

/// Back to how it powers on, with nothing sent
pub fn reset(self: *Serial) void {
    self.out.clearRetainingCapacity();
    self.* = .{ .out = self.out };
}

pub fn read(self: *const Serial, addr: u16) u8 {
    return switch (addr) {
        IO.SB => self.sb,
        IO.SC => self.sc,
        else => unreachable,
    };
}

pub fn write(self: *Serial, allocator: std.mem.Allocator, addr: u16, value: u8) void {
    switch (addr) {
        IO.SB => self.sb = value,
        // with the internal clock the 8 bits go at 8192 Hz, see `tick`
        IO.SC => {
            self.sc = value;
            if (value & (SC_TRANSFER | SC_INTERNAL_CLOCK) == SC_TRANSFER | SC_INTERNAL_CLOCK) {
                self.out.append(allocator, self.sb) catch {}; // dropping output is fine
                self.bits = 8;
            }
        },
        else => unreachable,
    }
}

/// One M-cycle. The serial clock is bit 8 of the timer's counter, the same one DIV comes from, so
/// its ticks line up with when the console was switched on, not with when the transfer started.
/// Returns whether the transfer's done, which requests the serial interrupt.
pub fn tick(self: *Serial, counter: u16) bool {
    const clock = counter & 0x100 != 0;
    defer self.clock = clock;
    if (!self.clock or clock or self.bits == 0) return false;
    self.sb = self.sb << 1 | 1;
    self.bits -= 1;
    if (self.bits > 0) return false;
    self.sc &= ~SC_TRANSFER;
    return true;
}

const std = @import("std");

const Cart = @import("./cart.zig").Cart;
const Cpu = @import("./cpu.zig").Cpu;
const IO = @import("./memory.zig").IO;
const Mmu = @import("./memory.zig").Mmu;
const Ppu = @import("./ppu.zig").Ppu;
const Timer = @import("./timer.zig").Timer;

const MasterClock = 4_194_304; // Hz

pub fn getScreenWidth() comptime_int {
    return Ppu.ScreenWidth;
}

pub fn getScreenHeight() comptime_int {
    return Ppu.ScreenHeight;
}

pub const Gameboy = @This();

test {
    // pull in all the tests
    _ = @import("./cart.zig");
    _ = @import("./cpu.zig");
    _ = @import("./instructions.zig");
    _ = @import("./mbc.zig");
    _ = @import("./memory.zig");
    _ = @import("./ppu.zig");
    _ = @import("./timer.zig");
}

cart: Cart,
mmu: Mmu,
cpu: Cpu,
ppu: Ppu,
timer: Timer,
// apu: apu.Apu,

pub const Options = struct {
    /// start at 0x0100 with the post-bootrom registers set
    skip_bootrom: bool = false,
};

pub fn init(self: *Gameboy, allocator: std.mem.Allocator, rom: []u8, options: Options) !void {
    self.cart = try Cart.init(rom);
    self.mmu = try Mmu.init(allocator, &self.cart);
    self.cpu = try Cpu.init(&self.mmu);
    self.ppu = try Ppu.init(&self.mmu);
    self.timer = try Timer.init(&self.mmu);

    if (options.skip_bootrom) {
        self.cpu.setup();
    }
}

/// Bytes sent over the serial port
/// The caller must print/consume them before calling `clearSerial()`
pub fn serialOutput(self: *Gameboy) []const u8 {
    return self.mmu.serial_out.items;
}

pub fn clearSerial(self: *Gameboy) void {
    self.mmu.serial_out.clearRetainingCapacity();
}

pub fn deinit(self: *Gameboy) void {
    self.mmu.deinit();
}

pub fn load(self: *Gameboy) void {
    // todo: load cart
    _ = self;
}

pub fn run(self: *Gameboy) void {
    self.cart.dump();

    while (true) {
        self.tick();
    }
}

pub fn tick(self: *Gameboy, delta_sec: f32) void {
    const ticks_to_run = @as(usize, @intFromFloat(delta_sec * MasterClock));
    var ticks_ran: usize = 0;

    while (ticks_ran < ticks_to_run) {
        const cpu_ticks = self.cpu.tick();
        // if (self.cpu.reg.pc == 0x0100) {
        //     std.debug.print("CPU PC: {x}\n", .{self.cpu.reg.pc});
        //     return;
        // }
        self.timer.tick(cpu_ticks);
        self.ppu.tick(cpu_ticks);
        ticks_ran += cpu_ticks;
    }
}

pub fn tickOneFrame(self: *Gameboy) void {
    var ticks_ran: usize = 0;
    while (ticks_ran < Ppu.TicksPerFrame) {
        const cpu_ticks = self.cpu.tick();
        self.timer.tick(cpu_ticks);
        self.ppu.tick(cpu_ticks);
        ticks_ran += cpu_ticks;
    }
}

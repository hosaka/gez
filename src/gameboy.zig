const std = @import("std");

const Cart = @import("./cart.zig").Cart;
const Cpu = @import("./cpu.zig").Cpu;
const IO = @import("./memory.zig").IO;
const Mmu = @import("./memory.zig").Mmu;
const Ppu = @import("./ppu.zig").Ppu;

const MasterClock = 4_194_304; // Hz

pub fn getScreenWidth() comptime_int {
    return Ppu.ScreenWidth;
}

pub fn getScreenHeight() comptime_int {
    return Ppu.ScreenHeight;
}

pub const Gameboy = @This();

cart: Cart,
mmu: Mmu,
cpu: Cpu,
ppu: Ppu,
// apu: apu.Apu,

pub fn init(self: *Gameboy, allocator: std.mem.Allocator, rom: []u8) !void {
    self.cart = try Cart.init(rom);
    self.mmu = try Mmu.init(allocator, &self.cart);
    self.cpu = try Cpu.init(&self.mmu);
    self.ppu = try Ppu.init(&self.mmu);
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
        self.ppu.tick(cpu_ticks);
        ticks_ran += cpu_ticks;
    }
}

pub fn tickOneFrame(self: *Gameboy) void {
    var ticks_ran: usize = 0;
    while (ticks_ran < Ppu.TicksPerFrame) {
        const cpu_ticks = self.cpu.tick();
        self.ppu.tick(cpu_ticks);
        ticks_ran += cpu_ticks;
    }
}

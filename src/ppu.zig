const Mmu = @import("./memory.zig").Mmu;

const ScreenWidth = 160;
const ScreenHeight = 144;
const PixelsPerByte = 4;

pub const Ppu = @This();

mmu: *Mmu,
ticks: usize,

pub fn init(mmu: *Mmu) !Ppu {
    return Ppu{
        .mmu = mmu,
        .ticks = 0,
    };
}

pub fn tick(self: *Ppu) usize {
    return self.ticks;
}

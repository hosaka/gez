const memory = @import("./memory.zig");

const ScreenWidth = 160;
const ScreenHeight = 144;
const PixelsPerByte = 4;

pub const Ppu = struct {
    mem: []u8,

    ticks: usize,

    pub fn init(mmu: *memory.Mmu) Ppu {}

    pub fn tick(self: *Ppu) void {
        _ = self;
    }
};

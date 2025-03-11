const memory = @import("./memory.zig");

pub const Ppu = struct {
    mem: []u8,

    ticks: usize,

    pub fn init(mmu: *memory.Mmu) Ppu {}

    pub fn tick(self: *Ppu) void {
        _ = self;
    }
};

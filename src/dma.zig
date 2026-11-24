//! OAM DMA. A write of XX to the DMA register copies XX00-XX9F into OAM.
//! https://gbdev.io/pandocs/OAM_DMA_Transfer.html

const std = @import("std");

const Mmu = @import("./memory.zig").Mmu;
const Region = @import("./memory.zig").Region;

pub const Dma = @This();

pub const Length = 0xA0;

copying: ?Transfer = null,
starting: ?Starting = null,

const Transfer = struct { source: u16, index: u8 = 0 };
const Starting = struct { source: u16, cycles_left: u2 = 2 };

/// The CPU wrote `high` to the DMA register
pub fn start(self: *Dma, high: u8) void {
    self.starting = .{ .source = @as(u16, high) << 8 };
}

/// OAM is held by DMA's while it's copying
pub fn isCopying(self: *const Dma) bool {
    return self.copying != null;
}

pub fn tick(self: *Dma, mmu: *Mmu) void {
    if (self.starting) |*starting| {
        starting.cycles_left -= 1;
        if (starting.cycles_left == 0) {
            self.copying = .{ .source = starting.source };
            self.starting = null;
        }
    }

    const transfer = &(self.copying orelse return);
    if (transfer.index == Length) {
        self.copying = null;
        return;
    }
    const oam_start, _ = Region.oam.range();
    mmu.mem[oam_start + transfer.index] = mmu.dmaRead(transfer.source + transfer.index);
    transfer.index += 1;
}

const testing = std.testing;
const IO = @import("./memory.zig").IO;

test "OAM is free for a cycle after the write, then the DMA's for 160 while it copies" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    for (0..Length) |i| mmu.mem[0xC000 + i] = @intCast(i + 1);

    mmu.write(IO.DMA, 0xC0); // M-cycle 0
    mmu.dma.tick(&mmu); // 1
    try testing.expectEqual(0x00, mmu.read(0xFE00)); // not started yet

    for (2..162) |_| {
        mmu.dma.tick(&mmu);
        try testing.expectEqual(0xFF, mmu.read(0xFE00));
    }

    mmu.dma.tick(&mmu); // 162
    try testing.expectEqual(0x01, mmu.read(0xFE00));
    try testing.expectEqual(0xA0, mmu.read(0xFE9F));
}

test "a DMA started during another one takes over 2 M-cycles later" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    @memset(mmu.mem[0xC000..][0..Length], 0x11);
    @memset(mmu.mem[0xD000..][0..Length], 0x22);

    mmu.write(IO.DMA, 0xC0);
    for (0..12) |_| mmu.dma.tick(&mmu); // 10 bytes in
    mmu.write(IO.DMA, 0xD0);
    for (0..2 + Length) |_| mmu.dma.tick(&mmu);

    try testing.expectEqual(0x22, mmu.mem[0xFE00]);
    try testing.expectEqual(0x22, mmu.mem[0xFE9F]);
    try testing.expect(!mmu.dma.isCopying());
}

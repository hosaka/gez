//! OAM DMA. A write of XX to the DMA register copies XX00-XX9F into OAM.
//! https://gbdev.io/pandocs/OAM_DMA_Transfer.html

const std = @import("std");

const Mmu = @import("./memory.zig").Mmu;
const Region = @import("./memory.zig").Region;

pub const Dma = @This();

/// It copies all of OAM
pub const Length = Region.oam.size();

copying: ?Transfer = null,
starting: ?Starting = null,
/// the byte it copied this M-cycle
copied: u8 = 0,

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

/// What the CPU reads from `addr` while DMA's copying, if it's on the bus DMA's copying from: on
/// a DMG that's the cart and WRAM, or VRAM. It gets the byte DMA's copying instead, and its
/// writes go nowhere.
/// https://gbdev.io/pandocs/OAM_DMA_Transfer.html#oam-dma-bus-conflicts
pub fn busConflict(self: *const Dma, addr: u16) ?u8 {
    const transfer = self.copying orelse return null;
    if (busOf(addr) != sourceBus(transfer.source)) return null;
    return self.copied;
}

const Bus = enum { external, video, internal };

fn busOf(addr: u16) Bus {
    return switch (Region.of(addr)) {
        .vram => .video,
        .oam, .unusable, .io, .hram, .ie => .internal,
        else => .external, // the cart and WRAM, echo RAM too
    };
}

/// The bus DMA copies from. Past DFFF that's WRAM's again on a DMG, see `Mmu.dmaRead`.
fn sourceBus(source: u16) Bus {
    const echo_start, _ = Region.echo.range();
    return if (source >= echo_start) .external else busOf(source);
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
    self.copied = mmu.dmaRead(transfer.source + transfer.index);
    mmu.mem[oam_start + transfer.index] = self.copied;
    transfer.index += 1;
}

const testing = std.testing;
const IO = @import("./memory.zig").IO;

test "OAM is free for a cycle after the write, then the DMA's for 160 while it copies" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    const oam_start, const oam_end = Region.oam.range();
    for (0..Length) |i| mmu.mem[0xC000 + i] = @intCast(i + 1);

    mmu.write(IO.DMA, 0xC0); // M-cycle 0
    mmu.dma.tick(&mmu); // 1
    try testing.expectEqual(0x00, mmu.read(oam_start)); // not started yet

    for (2..162) |_| {
        mmu.dma.tick(&mmu);
        try testing.expectEqual(0xFF, mmu.read(oam_start));
    }

    mmu.dma.tick(&mmu); // 162
    try testing.expectEqual(0x01, mmu.read(oam_start));
    try testing.expectEqual(0xA0, mmu.read(oam_end));
}

test "a DMA started during another one takes over 2 M-cycles later" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    const oam_start, const oam_end = Region.oam.range();
    @memset(mmu.mem[0xC000..][0..Length], 0x11);
    @memset(mmu.mem[0xD000..][0..Length], 0x22);

    mmu.write(IO.DMA, 0xC0);
    for (0..12) |_| mmu.dma.tick(&mmu); // 10 bytes in
    mmu.write(IO.DMA, 0xD0);
    for (0..2 + Length) |_| mmu.dma.tick(&mmu);

    try testing.expectEqual(0x22, mmu.mem[oam_start]);
    try testing.expectEqual(0x22, mmu.mem[oam_end]);
    try testing.expect(!mmu.dma.isCopying());
}

test "copying from WRAM, the CPU gets DMA's byte from that bus and can't write it, other buses are fine" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    for (0..Length) |i| mmu.mem[0xC000 + i] = @intCast(i + 1);
    mmu.mem[0xD000] = 0x42;
    mmu.mem[0x8000] = 0x55;

    mmu.write(IO.DMA, 0xC0);
    for (0..1 + 3) |_| mmu.dma.tick(&mmu); // a cycle to start, then 3 bytes in
    try testing.expectEqual(0x03, mmu.read(0xD000)); // the cart and WRAM share the bus
    mmu.write(0xD000, 0x99);
    try testing.expectEqual(0x42, mmu.mem[0xD000]);
    try testing.expectEqual(0x55, mmu.read(0x8000)); // VRAM's on its own
    mmu.write(0xFF80, 0x66);
    try testing.expectEqual(0x66, mmu.read(0xFF80)); // and so is HRAM
}

test "copying from FE00-FFFF it's WRAM DMA's on, so HRAM's still the CPU's" {
    var mmu = try Mmu.init(testing.allocator);
    defer mmu.deinit();
    _, const oam_end = Region.oam.range();
    for (0..Length) |i| mmu.mem[0xDE00 + i] = @intCast(i + 1);
    mmu.mem[0xFF80] = 0x66;

    mmu.write(IO.DMA, 0xFE);
    for (0..1 + 3) |_| mmu.dma.tick(&mmu);
    try testing.expectEqual(0x66, mmu.read(0xFF80));
    try testing.expectEqual(0x03, mmu.read(0xC000));
    for (0..Length - 3) |_| mmu.dma.tick(&mmu);
    try testing.expectEqual(0xA0, mmu.mem[oam_end]);
}

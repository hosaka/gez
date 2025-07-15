const std = @import("std");

const Mmu = @import("./memory.zig").Mmu;
const IO = @import("./memory.zig").IO;

const ScreenWidth = 160;
const ScreenHeight = 144;
const ScreenScanlines = ScreenHeight + 10;

const PixelsPerByte = 4;

const DotsPerOAM = 80;
const DotsPerScanline = 456;
const DotsPerFrame = 70224;

const LCDC = struct {
    const ENABLED: u8 = 1 << 7;
};

const STAT = struct {
    const LYC_INTERRUPT: u8 = 1 << 6;
    const OAM_INTERRUPT: u8 = 1 << 5; // mode 2
    const VBLANK_INTERRUPT: u8 = 1 << 4; // mode 1
    const HBLANK_INTERRUPT: u8 = 1 << 3; // mode 0
    const LYC_LY_EQUAL: u8 = 1 << 2;
    const PPU_MODE: u8 = 1 << 1 | 1 << 0;
};

const MODE = struct {
    const OAM: u8 = 0x02; // 80 dots
    const DRAW: u8 = 0x03; // 172 ~ 289 dots
    const HBLANK: u8 = 0x00; // 376
    const VBLANK: u8 = 0x01; // 4560 dots (10 scanlines)
};

const Sprite = packed struct {
    y: u8,
    x: u8,
    tile_id: u8,
};

pub const Ppu = @This();

mmu: *Mmu,
dots: usize,

pub fn init(mmu: *Mmu) !Ppu {
    return Ppu{
        .mmu = mmu,
        .dots = 0,
    };
}

pub fn tick(self: *Ppu, cpu_ticks: usize) void {
    const lcdc = self.mmu.read(IO.LCDC);
    if ((lcdc & LCDC.ENABLED) == 0) {
        // todo: when LCD is disabled, reset the scanline counter?
        self.dots = 0;
        self.mmu.write(IO.LY, 0);
        return;
    }

    self.dots += cpu_ticks;

    var status = self.mmu.read(IO.STAT);
    status &= ~STAT.LYC_LY_EQUAL;

    const mode = status & STAT.PPU_MODE;
    status &= ~STAT.PPU_MODE;

    var ly = self.mmu.read(IO.LY);

    // lyc interrupt
    if (ly == self.mmu.read(IO.LYC)) {
        status |= STAT.LYC_LY_EQUAL;
        if (status & STAT.LYC_INTERRUPT != 0) {}
    }

    switch (mode) {
        MODE.OAM => {
            if (self.dots >= 80) {
                self.dots -= 80;

                if (status & STAT.OAM_INTERRUPT != 0) {}
                status |= MODE.DRAW;
            } else {
                status |= MODE.OAM;
            }
        },
        MODE.DRAW => {
            if (self.dots >= 172) {
                self.dots -= 172;

                if (status & STAT.HBLANK_INTERRUPT != 0) {}
                status |= MODE.HBLANK;

                if (ly < 144) {
                    // render
                }
            } else {
                status |= MODE.DRAW;
            }
        },
        MODE.HBLANK => {
            if (self.dots >= 204) {
                self.dots -= 204;
                if (status & STAT.VBLANK_INTERRUPT != 0) {}

                ly += 1;

                if (ly == 144) {
                    status |= MODE.VBLANK;
                } else {
                    status |= MODE.OAM;
                }
                self.mmu.write(IO.LY, ly);
            } else {
                status |= MODE.HBLANK;
            }
        },
        MODE.VBLANK => {
            if (self.dots >= 456) {
                self.dots -= 456;

                if (ly == 153) {
                    ly = 0;
                    status |= MODE.OAM;
                } else {
                    ly += 1;
                    status |= MODE.VBLANK;
                }
                self.mmu.write(IO.LY, ly);
            } else {
                status |= MODE.VBLANK;
            }
        },
        else => unreachable,
    }
    self.mmu.write(IO.STAT, status);
}

fn render_background(self: *Ppu) void {
    _ = self;
}

fn render_window(self: *Ppu) void {
    _ = self;
}

fn render_sprites(self: *Ppu) void {
    _ = self;
}

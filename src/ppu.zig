const std = @import("std");

const Mmu = @import("./memory.zig").Mmu;
const IO = @import("./memory.zig").IO;

const PixelsPerByte = 4;
const PixelFifoSize = 0xF;

const DotsPerOAM = 80;
const DotsPerScanline = 456;

/// LCD Control Register
const LCDC = struct {
    const PPU_ENABLE: u8 = 1 << 7;
    const WINDOW_TILEMAP: u8 = 1 << 6;
    const WINDOW_ENABLE: u8 = 1 << 5;
    const BG_WINDOW_TILES: u8 = 1 << 4;
    const BG_TILE_MAP: u8 = 1 << 3;
    const OBJ_SIZE: u8 = 1 << 2;
    const OBJ_ENABLE: u8 = 1 << 1;
    const BG_WINDOW_ENABLE: u8 = 1 << 0;
};

/// LCD Status Register
const STAT = struct {
    const LYC_IRQ: u8 = 1 << 6; // LYC == LY
    const OAM_IRQ: u8 = 1 << 5; // mode 2
    const VBLANK_IRQ: u8 = 1 << 4; // mode 1
    const HBLANK_IRQ: u8 = 1 << 3; // mode 0
    const LYC_LY_EQUAL: u8 = 1 << 2; // aka coincidence flag
    const PPU_MODE: u8 = 1 << 1 | 1 << 0;
};

/// PPU Modes
const MODE = struct {
    const OAM: u8 = 0x02; // 80 dots
    const DRAW: u8 = 0x03; // 172 ~ 289 dots
    const HBLANK: u8 = 0x00; // 376
    const VBLANK: u8 = 0x01; // 4560 dots (10 scanlines)
};

/// VRAM Offsets
const VRAM = struct {
    const TILE_BLOCK_0: u16 = 0x8000; // aka unsigned addressing
    const TILE_BLOCK_1: u16 = 0x8800; // aka signed addressing
    const TILE_BLOCK_2: u16 = 0x9000;
    const TILE_MAP_0: u16 = 0x9800;
    const TILE_MAP_1: u16 = 0x9C00;
};

const Sprite = packed struct {
    y: u8,
    x: u8,
    tile_id: u8,
};

const Pixel = packed struct {
    color: u2,
    palette: u3,
    bg_priority: u1,
};

pub const Ppu = @This();

pub const ScreenWidth: u8 = 160;
pub const ScreenHeight: u8 = 144;
pub const ScreenScanlines = ScreenHeight + 10;
pub const TicksPerFrame = 70224;

mmu: *Mmu,
ticks: usize, // aka dots
bg_fifo: [PixelFifoSize]Pixel,
sprite_fifo: [PixelFifoSize]Pixel,
framebuffer: [ScreenWidth][ScreenHeight]u32,

pub fn init(mmu: *Mmu) !Ppu {
    const pixel = comptime Pixel{
        .color = 0,
        .palette = 0,
        .bg_priority = 0,
    };
    return Ppu{
        .mmu = mmu,
        .ticks = 0,
        .bg_fifo = [_]Pixel{pixel} ** PixelFifoSize,
        .sprite_fifo = [_]Pixel{pixel} ** PixelFifoSize,
        .framebuffer = [_][ScreenHeight]u32{[_]u32{0} ** ScreenHeight} ** ScreenWidth,
    };
}

pub fn tick(self: *Ppu, cpu_ticks: usize) void {
    const lcdc = self.mmu.read(IO.LCDC);
    if ((lcdc & LCDC.PPU_ENABLE) == 0) {
        self.ticks = 0;
        self.mmu.write(IO.LY, 0);
        return;
    }

    self.ticks += cpu_ticks;

    var status = self.mmu.read(IO.STAT);
    status &= ~STAT.LYC_LY_EQUAL;

    const mode = status & STAT.PPU_MODE;
    status &= ~STAT.PPU_MODE;

    var ly = self.mmu.read(IO.LY);

    // lyc interrupt
    if (ly == self.mmu.read(IO.LYC)) {
        status |= STAT.LYC_LY_EQUAL;
        if (status & STAT.LYC_IRQ != 0) {}
    }

    switch (mode) {
        MODE.OAM => {
            if (self.ticks >= 80) {
                self.ticks -= 80;

                if (status & STAT.OAM_IRQ != 0) {}
                status |= MODE.DRAW;
            } else {
                status |= MODE.OAM;
            }
        },
        MODE.DRAW => {
            if (self.ticks >= 172) {
                self.ticks -= 172;

                if (status & STAT.HBLANK_IRQ != 0) {}
                status |= MODE.HBLANK;

                if (ly < 144) {
                    self.draw_scanline(ly);
                }
            } else {
                status |= MODE.DRAW;
            }
        },
        MODE.HBLANK => {
            // todo: technically hblank is entered when LX == 160 no?
            if (self.ticks >= 204) {
                self.ticks -= 204;
                if (status & STAT.VBLANK_IRQ != 0) {}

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
            if (self.ticks >= 456) {
                self.ticks -= 456;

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

fn draw_scanline(self: *Ppu, ly: u16) void {
    const lcdc = self.mmu.read(IO.LCDC);

    // debug pattern
    // const color: u32 = if ((ly / 8) % 2 == 0) 0xFF00FF00 else 0xFF003300;
    // for (0..ScreenWidth) |x| {
    //     self.framebuffer[x][ly] = color;
    // }

    // background tiles
    if (lcdc & LCDC.BG_WINDOW_ENABLE != 0) {
        const scroll_x = self.mmu.read(IO.SCX);
        // const scroll_y = self.mmu.read(IO.SCY);

        // const use_signed_index = (lcdc & LCDC.BG_WINDOW_TILES) == 0;
        // const tile_data_base: u16 = if (use_signed_index) VRAM.TILE_BLOCK_1 else VRAM.TILE_BLOCK_0;
        // const tile_map_base: u16 = if (lcdc & LCDC.BG_TILE_MAP != 0) VRAM.TILE_MAP_1 else VRAM.TILE_MAP_0;

        // const y = scroll_y + @as(u8, @intCast(ly)); // vertical position on screen
        // const tile_y: u16 = y / 8;

        for (0..ScreenWidth) |screen_x| {
            const x = @as(u8, @intCast(screen_x)) + scroll_x; // horizontal position on screen
            // const tile_x = x / 8;
            // const tile_map_index = tile_map_base + tile_y * 32 + tile_x;

            // var tile_id: u8 = self.mmu.read(tile_map_index);
            // if (use_signed_index) {
            //     // tile_id += 0x100;
            //     tile_id = @as(u8, @bitCast(@as(i8, @bitCast(tile_id))));
            // }

            // const tile_address: u16 = tile_data_base + tile_id * 16 + y % 8 * 2;
            // const low_byte = self.mmu.read(tile_address);
            // const high_byte = self.mmu.read(tile_address + 1);

            // const pixel_index: u3 = @intCast(7 - (x % 8)); // MSB first
            // const lo_bit: u1 = @intCast((low_byte >> pixel_index) & 1);
            // const hi_bit: u1 = @intCast((high_byte >> pixel_index) & 1);
            // const palette: u2 = (hi_bit << 1) | lo_bit;

            // const color = switch (palette) {
            //     0 => 0xFFFFFFFF,
            //     1 => 0xAAAAAAFF,
            //     2 => 0x555555FF,
            //     3 => 0x000000FF,
            //     else => 0x000000FF,
            // };

            self.framebuffer[x][ly] = 0x555555FF;
        }
    }

    // window tiles
    // if (lcdc & LCDC.WINDOW_ENABLE != 0) {
    //     const window_x = self.mmu.read(IO.WX);
    //     const window_y = self.mmu.read(IO.WY);
    // }

    // sprites
    // if (lcdc & LCDC.OBJ_ENABLE != 0) {
    //     const double = lcdc & LCDC.OBJ_SIZE != 0;
    //     const sprites: [40]Sprite = @ptrCast(&self.mmu.oam);
    // }
}

pub fn isEnabled(self: *Ppu) bool {
    return self.mmu.read(IO.LCDC) & LCDC.PPU_ENABLE != 0;
}

//! gez, a Game Boy (DMG) emulator. It's the console and its carts without a window or speakers,
//! those are up to whoever embeds it, starting from `Gameboy`.

const ppu = @import("ppu.zig");

pub const Gameboy = @import("gameboy.zig");
pub const Cart = @import("cart.zig");
pub const Button = @import("joypad.zig").Button;
pub const Bug = @import("cpu.zig").Bug;
pub const AudioFrame = @import("apu.zig").Frame;
pub const RomBankSize = @import("mbc.zig").RomBankSize;
pub const RamBankSize = @import("mbc.zig").RamBankSize;
pub const bootrom = @import("bootrom.zig");
pub const Bootrom = bootrom.Bootrom;

pub const screen_width = ppu.Ppu.ScreenWidth;
pub const screen_height = ppu.Ppu.ScreenHeight;
pub const ticks_per_frame = ppu.Ppu.TicksPerFrame;
pub const Shade = ppu.Shade;
/// Row by row, top to bottom
pub const Screen = [screen_height][screen_width]Shade;

test {
    _ = @import("alu.zig");
    _ = @import("apu.zig");
    _ = bootrom;
    _ = Cart;
    _ = @import("cpu.zig");
    _ = @import("dma.zig");
    _ = Gameboy;
    _ = @import("instructions.zig");
    _ = @import("joypad.zig");
    _ = @import("mbc.zig");
    _ = @import("memory.zig");
    _ = ppu;
    _ = @import("savestate.zig");
    _ = @import("timer.zig");
}

const std = @import("std");

const LogoSize = 48;
const CartHeaderSize = 0x50;
const CartHeaderOffset = 0x0100;

pub const CartHeader = extern struct {
    entry_point: [4]u8, // 0x0100 - 0x0103
    logo: [48]u8, // 0x0104 - 0x0133
    title: [15]u8, // 0x0134 - 0x0143
    cgb_flag: u8, // 0x0143
    new_licensee_code: [2]u8, // 0x0144 - 0x0145
    sgb_flag: u8, // 0x0146
    cart_type: u8, // 0x0147
    rom_size: u8, // 0x0148
    ram_size: u8, // 0x0149
    destination_code: u8, // 0x014A
    old_licensee_code: u8, // 0x014B
    mask_rom_version: u8, // 0x014C
    header_checksum: u8, // 0x014D
    global_checksum: [2]u8, // 0x014E - 0x014F
};

pub const Cart = struct {
    rom: []u8,
    header: *const CartHeader,

    pub fn init(memory: []u8) !Cart {
        return Cart{
            .rom = memory,
            .header = @ptrCast(&memory[CartHeaderOffset]),
        };
    }

    pub fn dump(self: *Cart) void {
        std.debug.print(
            \\Cart
            \\  entry_point: {X}
            \\  title: {s}
            \\  cgb_flag: {X}
            \\  new_licensee_code: {X}
            \\  sgb_flag: {X}
            \\  cart_type: {X}
        , .{
            self.header.entry_point,
            self.header.title,
            self.header.cgb_flag,
            self.header.new_licensee_code,
            self.header.sgb_flag,
            self.header.cart_type,
        });
    }

    fn read_header(memory: []u8) CartHeader {
        var header: CartHeader = undefined;
        const bytes = std.mem.asBytes(&header);
        std.mem.copyForwards(u8, bytes, memory[CartHeaderOffset .. CartHeaderOffset + CartHeaderSize]);
        return header;
    }
};

const LogoBitmap = [LogoSize]u8{
    0xCE, 0xED, 0x66, 0x66, 0xCC, 0x0D, 0x00, 0x0B, 0x03, 0x73, 0x00, 0x83, 0x00, 0x0C, 0x00, 0x0D,
    0x00, 0x08, 0x11, 0x1F, 0x88, 0x89, 0x00, 0x0E, 0xDC, 0xCC, 0x6E, 0xE6, 0xDD, 0xDD, 0xD9, 0x99,
    0xBB, 0xBB, 0x67, 0x63, 0x6E, 0x0E, 0xEC, 0xCC, 0xDD, 0xDC, 0x99, 0x9F, 0xBB, 0xB9, 0x33, 0x3E,
};

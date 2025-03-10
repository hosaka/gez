const std = @import("std");

pub const Cart = struct {
    rom: []u8,

    pub fn init(memory: []u8) !Cart {
        return Cart{
            .rom = memory,
        };
    }
};

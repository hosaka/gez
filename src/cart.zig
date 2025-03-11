const std = @import("std");

pub const CartHeader = packed struct {};

pub const Cart = struct {
    rom: []u8,
    // header: *const CartHeader,

    pub fn init(memory: []u8) !Cart {
        return Cart{
            .rom = memory,
        };
    }
};

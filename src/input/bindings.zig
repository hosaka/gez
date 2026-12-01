//! Which key plays each of the Game Boy's buttons. Keys are the input backend's key codes, and
//! the backend names them.

const std = @import("std");

const Button = @import("../joypad.zig").Button;

pub const Key = u16;

pub const Bindings = std.EnumArray(Button, Key);

/// The key's name, for showing it
pub const KeyName = *const fn (key: Key) []const u8;

/// gez's own commands, each on a key that's pressed with Ctrl
pub const Command = enum {
    pause,
    reset,
    quit,
    /// only in debug builds
    debug,
};

pub const Shortcuts = std.EnumArray(Command, Key);

//! Which key plays each of the Game Boy's buttons. Keys are the input backend's key codes, and
//! the backend names them.

const std = @import("std");

const Button = @import("../joypad.zig").Button;

/// The backend's code for a key, or for the mouse wheel turning one way or the other
pub const Key = u16;

pub const Bindings = std.EnumArray(Button, Key);

/// The key's name, for showing it
pub const KeyName = *const fn (key: Key) []const u8;

/// gez's own commands, each on a key that's pressed with Ctrl
pub const Command = enum {
    open_rom,
    pause,
    fast_forward,
    mute,
    reset,
    save_state,
    load_state,
    quit,
    scale_up,
    scale_down,
    /// only in debug builds
    debug,
};

pub const Shortcuts = std.EnumArray(Command, Key);

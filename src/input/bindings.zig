//! Which key, and which of the gamepad's buttons, plays each of the Game Boy's buttons. Keys and
//! gamepad buttons are the input backend's codes, and the backend names them.

const std = @import("std");

const Button = @import("../joypad.zig").Button;

/// The backend's code for a key, or for the mouse wheel turning one way or the other
pub const Key = u16;

pub const Bindings = std.EnumArray(Button, Key);

/// The key's name, for showing it
pub const KeyName = *const fn (key: Key) []const u8;

/// The backend's code for one of the gamepad's buttons
pub const PadButton = u8;

pub const PadBindings = std.EnumArray(Button, PadButton);

/// The gamepad button's name, for showing it
pub const PadButtonName = *const fn (button: PadButton) []const u8;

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

/// Every binding, the Game Boy's buttons' on keys and gamepad buttons and gez's commands'
pub const InputMap = struct {
    bindings: Bindings,
    pad_bindings: PadBindings,
    shortcuts: Shortcuts,
};

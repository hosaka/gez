//! The keys the UI reacts to, pressed this frame (or repeating while they're held down).

pub const Keys = struct {
    up: bool = false,
    down: bool = false,
    left: bool = false,
    right: bool = false,
    enter: bool = false,
    escape: bool = false,
};

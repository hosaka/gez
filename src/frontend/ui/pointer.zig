//! The mouse as the UI sees it this frame, and the control it's holding down.
//!
//! clay knows what's under the pointer from the last frame's layout, a control gets clicked when
//! the button goes down and comes back up over it.

const cl = @import("zclay");

pub const Pointer = @This();

pub const State = struct {
    x: f32 = 0,
    y: f32 = 0,
    down: bool = false,
    /// went down this frame
    pressed: bool = false,
    /// came up this frame
    released: bool = false,
};

pub const Interaction = struct {
    /// under the pointer, and nothing else is being held
    hovered: bool,
    /// the button went down on it and hasn't come up yet
    held: bool,
    clicked: bool,
};

state: State = .{},
/// the control the button went down on, 0 for none
active: u32 = 0,
/// whether a control's under the pointer, for the mouse cursor
over_control: bool = false,

pub fn begin(self: *Pointer, state: State) void {
    self.state = state;
    self.over_control = false;
}

pub fn end(self: *Pointer) void {
    if (!self.state.down) self.active = 0;
}

pub fn interact(self: *Pointer, id: cl.ElementId) Interaction {
    const over = cl.pointerOver(id);
    if (self.state.pressed and over) self.active = id.id;
    const holding = self.active == id.id;
    if (over or holding) self.over_control = true;
    return .{
        .hovered = over and (self.active == 0 or holding),
        .held = holding and self.state.down,
        .clicked = holding and self.state.released and over,
    };
}

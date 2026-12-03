//! The input backends gez can read the keyboard and gamepads with

const RenderBackend = @import("render.zig").Backend;

pub const Backend = enum {
    raylib,

    pub fn builtIn(backend: Backend) bool {
        return switch (backend) {
            .raylib => true,
        };
    }

    pub fn worksWith(backend: Backend, renderer: RenderBackend) bool {
        return switch (backend) {
            .raylib => renderer == .raylib,
        };
    }
};

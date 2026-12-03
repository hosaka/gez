//! The renderers gez can draw with, picked with `--renderer`

pub const Backend = enum {
    raylib,

    /// Whether this build has it. raylib's always there, others will be build options.
    pub fn builtIn(backend: Backend) bool {
        return switch (backend) {
            .raylib => true,
        };
    }
};

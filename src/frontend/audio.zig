//! The audio backends gez can play sound with

pub const Backend = enum {
    miniaudio,

    pub fn builtIn(backend: Backend) bool {
        return switch (backend) {
            .miniaudio => true,
        };
    }
};

//! What gez uses from the NDK: EGL, native windows, logging and JNI.
//! zig's translate-c can't read the NDK's headers, it reads the host's /usr/include along with them.

pub const EGLint = i32;
pub const EGLBoolean = c_uint;
pub const EGLDisplay = ?*anyopaque;
pub const EGLConfig = ?*anyopaque;
pub const EGLContext = ?*anyopaque;
pub const EGLSurface = ?*anyopaque;

pub const EGL_FALSE: EGLBoolean = 0;
pub const EGL_TRUE: EGLBoolean = 1;
pub const EGL_DEFAULT_DISPLAY: ?*anyopaque = null;
pub const EGL_NO_DISPLAY: EGLDisplay = null;
pub const EGL_NO_CONTEXT: EGLContext = null;
pub const EGL_NO_SURFACE: EGLSurface = null;
pub const EGL_NONE: EGLint = 0x3038;
pub const EGL_BLUE_SIZE: EGLint = 0x3022;
pub const EGL_GREEN_SIZE: EGLint = 0x3023;
pub const EGL_RED_SIZE: EGLint = 0x3024;
pub const EGL_NATIVE_VISUAL_ID: EGLint = 0x302E;
pub const EGL_SAMPLES: EGLint = 0x3031;
pub const EGL_SAMPLE_BUFFERS: EGLint = 0x3032;
pub const EGL_SURFACE_TYPE: EGLint = 0x3033;
pub const EGL_RENDERABLE_TYPE: EGLint = 0x3040;
pub const EGL_CONTEXT_CLIENT_VERSION: EGLint = 0x3098;
pub const EGL_WINDOW_BIT: EGLint = 0x0004;
pub const EGL_OPENGL_ES2_BIT: EGLint = 0x0004;

pub extern fn eglGetDisplay(display_id: ?*anyopaque) EGLDisplay;
pub extern fn eglInitialize(display: EGLDisplay, major: ?*EGLint, minor: ?*EGLint) EGLBoolean;
pub extern fn eglTerminate(display: EGLDisplay) EGLBoolean;
pub extern fn eglChooseConfig(display: EGLDisplay, attributes: [*]const EGLint, configs: ?*EGLConfig, size: EGLint, count: *EGLint) EGLBoolean;
pub extern fn eglGetConfigAttrib(display: EGLDisplay, config: EGLConfig, attribute: EGLint, value: *EGLint) EGLBoolean;
pub extern fn eglCreateContext(display: EGLDisplay, config: EGLConfig, share: EGLContext, attributes: [*]const EGLint) EGLContext;
pub extern fn eglDestroyContext(display: EGLDisplay, context: EGLContext) EGLBoolean;
pub extern fn eglCreateWindowSurface(display: EGLDisplay, config: EGLConfig, window: *ANativeWindow, attributes: ?[*]const EGLint) EGLSurface;
pub extern fn eglDestroySurface(display: EGLDisplay, surface: EGLSurface) EGLBoolean;
pub extern fn eglMakeCurrent(display: EGLDisplay, draw: EGLSurface, read: EGLSurface, context: EGLContext) EGLBoolean;
pub extern fn eglSwapBuffers(display: EGLDisplay, surface: EGLSurface) EGLBoolean;
pub extern fn eglGetError() EGLint;

pub const ANativeWindow = opaque {};

pub extern fn ANativeWindow_fromSurface(env: *JNIEnv, surface: jobject) ?*ANativeWindow;
pub extern fn ANativeWindow_acquire(window: *ANativeWindow) void;
pub extern fn ANativeWindow_release(window: *ANativeWindow) void;
pub extern fn ANativeWindow_setBuffersGeometry(window: *ANativeWindow, width: i32, height: i32, format: i32) i32;

pub const LogPriority = enum(c_int) { debug = 3, info = 4, warn = 5, err = 6 };
pub extern fn __android_log_write(priority: LogPriority, tag: [*:0]const u8, text: [*:0]const u8) c_int;

pub const jobject = ?*anyopaque;
pub const jstring = jobject;
pub const jint = i32;
pub const jboolean = u8;

/// The JNI's functions are a table, in an order that's part of the JNI's specification
pub const JNIEnv = extern struct {
    functions: *const [233]?*const fn () callconv(.c) void,

    pub fn getStringUTFChars(env: *JNIEnv, string: jstring) ?[*:0]const u8 {
        const function: *const fn (*JNIEnv, jstring, ?*jboolean) callconv(.c) ?[*:0]const u8 = @ptrCast(env.functions[169].?);
        return function(env, string, null);
    }

    pub fn releaseStringUTFChars(env: *JNIEnv, string: jstring, chars: [*:0]const u8) void {
        const function: *const fn (*JNIEnv, jstring, [*:0]const u8) callconv(.c) void = @ptrCast(env.functions[170].?);
        function(env, string, chars);
    }
};

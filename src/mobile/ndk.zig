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
pub const jclass = jobject;
pub const jmethodID = ?*opaque {};
pub const jint = i32;
pub const jboolean = u8;
pub const jvalue = extern union { z: jboolean, i: jint, j: i64, f: f32, d: f64, l: jobject };

/// The JNI's functions are a table, in an order that's part of the JNI's specification
pub const JNIEnv = extern struct {
    functions: *const [233]?*const fn () callconv(.c) void,

    fn function(env: *JNIEnv, comptime index: usize, comptime Function: type) *const Function {
        return @ptrCast(env.functions[index].?);
    }

    pub fn exceptionDescribe(env: *JNIEnv) void {
        env.function(16, fn (*JNIEnv) callconv(.c) void)(env);
    }

    pub fn exceptionClear(env: *JNIEnv) void {
        env.function(17, fn (*JNIEnv) callconv(.c) void)(env);
    }

    pub fn newGlobalRef(env: *JNIEnv, object: jobject) jobject {
        return env.function(21, fn (*JNIEnv, jobject) callconv(.c) jobject)(env, object);
    }

    pub fn deleteGlobalRef(env: *JNIEnv, object: jobject) void {
        env.function(22, fn (*JNIEnv, jobject) callconv(.c) void)(env, object);
    }

    pub fn deleteLocalRef(env: *JNIEnv, object: jobject) void {
        env.function(23, fn (*JNIEnv, jobject) callconv(.c) void)(env, object);
    }

    pub fn getObjectClass(env: *JNIEnv, object: jobject) jclass {
        return env.function(31, fn (*JNIEnv, jobject) callconv(.c) jclass)(env, object);
    }

    /// Null with an exception pending when there's no such method
    pub fn getMethodID(env: *JNIEnv, class: jclass, name: [*:0]const u8, signature: [*:0]const u8) jmethodID {
        return env.function(33, fn (*JNIEnv, jclass, [*:0]const u8, [*:0]const u8) callconv(.c) jmethodID)(env, class, name, signature);
    }

    pub fn callVoidMethod(env: *JNIEnv, object: jobject, method: jmethodID, args: []const jvalue) void {
        env.function(63, fn (*JNIEnv, jobject, jmethodID, [*]const jvalue) callconv(.c) void)(env, object, method, args.ptr);
    }

    pub fn getStringUTFChars(env: *JNIEnv, string: jstring) ?[*:0]const u8 {
        return env.function(169, fn (*JNIEnv, jstring, ?*jboolean) callconv(.c) ?[*:0]const u8)(env, string, null);
    }

    pub fn releaseStringUTFChars(env: *JNIEnv, string: jstring, chars: [*:0]const u8) void {
        env.function(170, fn (*JNIEnv, jstring, [*:0]const u8) callconv(.c) void)(env, string, chars);
    }

    pub fn getJavaVM(env: *JNIEnv) ?*JavaVM {
        var vm: ?*JavaVM = null;
        _ = env.function(219, fn (*JNIEnv, *?*JavaVM) callconv(.c) jint)(env, &vm);
        return vm;
    }

    pub fn exceptionCheck(env: *JNIEnv) bool {
        return env.function(228, fn (*JNIEnv) callconv(.c) jboolean)(env) != 0;
    }
};

/// The JNI's invocation functions are a table too
pub const JavaVM = extern struct {
    functions: *const [8]?*const fn () callconv(.c) void,

    /// For a thread of gez's own to call into the JVM
    pub fn attachCurrentThread(vm: *JavaVM) ?*JNIEnv {
        var env: ?*JNIEnv = null;
        const attach: *const fn (*JavaVM, *?*JNIEnv, ?*anyopaque) callconv(.c) jint = @ptrCast(vm.functions[4].?);
        return if (attach(vm, &env, null) == 0) env else null;
    }

    pub fn detachCurrentThread(vm: *JavaVM) void {
        const detach: *const fn (*JavaVM) callconv(.c) jint = @ptrCast(vm.functions[5].?);
        _ = detach(vm);
    }
};

// raylib's platform on Android, in place of its own, which needs NativeActivity, and on iOS, which
// raylib has none for. raylib's state is private to rcore.c, so this is built with it. The window
// and input come from platform.zig on Android and ios.zig on iOS.

#include "rcore.c"

#if defined(__ANDROID__)
#include <EGL/egl.h>
#endif

bool gezInitGraphics(bool multisampled);
void gezCloseGraphics(void);
void gezSwapBuffers(void);
void gezPollEvents(void);

static float density = 1.0f;

// The surface is width × height pixels, and the screen's in density independent pixels
void GezResize(int width, int height, float scale)
{
    density = scale;
    CORE.Window.display.width = width;
    CORE.Window.display.height = height;
    CORE.Window.screen.width = (int)(width/scale);
    CORE.Window.screen.height = (int)(height/scale);
    CORE.Window.screenScale = MatrixScale(scale, scale, 1.0f);
    CORE.Input.Mouse.scale = (Vector2){ 1.0f/scale, 1.0f/scale };
    // InitWindow sets up the viewport once rlgl is
    if (CORE.Window.ready) SetupViewport(width, height);
    else CORE.Window.render = (Size){ width, height };
    CORE.Window.currentFbo = CORE.Window.render;
    CORE.Window.resizedLastFrame = true;
}

void GezSetPointer(float x, float y, bool down)
{
    CORE.Input.Mouse.currentPosition = (Vector2){ x, y };
    CORE.Input.Mouse.currentButtonState[MOUSE_BUTTON_LEFT] = down;
}

typedef struct { int id; float x; float y; } GezFinger;

void GezSetTouches(int count, const GezFinger *fingers)
{
    CORE.Input.Touch.pointCount = count;
    for (int i = 0; i < MAX_TOUCH_POINTS; i++)
    {
        bool down = i < count;
        CORE.Input.Touch.pointId[i] = down ? fingers[i].id : -1;
        // in the screen's units, the mouse's position is only scaled to them when it's read
        CORE.Input.Touch.position[i] = down ? (Vector2){ fingers[i].x/density, fingers[i].y/density } : (Vector2){ 0 };
        CORE.Input.Touch.currentTouchState[i] = down;
    }
}

void GezKey(int key, bool down, bool repeat)
{
    CORE.Input.Keyboard.currentKeyState[key] = down;
    if (down && repeat) CORE.Input.Keyboard.keyRepeatInFrame[key] = 1;
    else if (down && CORE.Input.Keyboard.keyPressedQueueCount < MAX_KEY_PRESSED_QUEUE)
    {
        CORE.Input.Keyboard.keyPressedQueue[CORE.Input.Keyboard.keyPressedQueueCount++] = key;
    }
}

// Without a name there's no gamepad
void GezSetGamepad(int gamepad, const char *name, unsigned int buttons, const float axes[8])
{
    CORE.Input.Gamepad.ready[gamepad] = name != NULL;
    if (name == NULL) return;
    snprintf(CORE.Input.Gamepad.name[gamepad], MAX_GAMEPAD_NAME_LENGTH, "%s", name);
    char *state = CORE.Input.Gamepad.currentButtonState[gamepad];
    for (int button = 0; button < MAX_GAMEPAD_BUTTONS; button++)
    {
        bool down = (buttons >> button) & 1;
        if (down && !state[button]) CORE.Input.Gamepad.lastButtonPressed = button;
        state[button] = down;
    }
    // some gamepads' d-pads are a hat
    if (axes[6] < -0.5f) state[GAMEPAD_BUTTON_LEFT_FACE_LEFT] = 1;
    if (axes[6] > 0.5f) state[GAMEPAD_BUTTON_LEFT_FACE_RIGHT] = 1;
    if (axes[7] < -0.5f) state[GAMEPAD_BUTTON_LEFT_FACE_UP] = 1;
    if (axes[7] > 0.5f) state[GAMEPAD_BUTTON_LEFT_FACE_DOWN] = 1;
    CORE.Input.Gamepad.axisCount[gamepad] = 6;
    for (int axis = 0; axis < 4; axis++) CORE.Input.Gamepad.axisState[gamepad][axis] = axes[axis];
    // raylib's triggers go from -1, Android's from 0
    CORE.Input.Gamepad.axisState[gamepad][GAMEPAD_AXIS_LEFT_TRIGGER] = axes[4]*2.0f - 1.0f;
    CORE.Input.Gamepad.axisState[gamepad][GAMEPAD_AXIS_RIGHT_TRIGGER] = axes[5]*2.0f - 1.0f;
}

void GezClose(void)
{
    CORE.Window.shouldClose = true;
}

int InitPlatform(void)
{
    FLAG_SET(CORE.Window.flags, FLAG_FULLSCREEN_MODE);
    FLAG_SET(CORE.Window.flags, FLAG_WINDOW_HIGHDPI);
    if (!gezInitGraphics(FLAG_IS_SET(CORE.Window.flags, FLAG_MSAA_4X_HINT))) return -1;
#if defined(__ANDROID__)
    rlLoadExtensions(eglGetProcAddress);
#else
    // OpenGL ES 3's are all there
    rlLoadExtensions(NULL);
#endif
    InitTimer();
    CORE.Storage.basePath = GetWorkingDirectory();
    CORE.Window.ready = true;
    return 0;
}

void ClosePlatform(void)
{
    gezCloseGraphics();
}

void SwapScreenBuffer(void)
{
    gezSwapBuffers();
}

void PollInputEvents(void)
{
    CORE.Window.resizedLastFrame = false;
    CORE.Input.Keyboard.keyPressedQueueCount = 0;
    CORE.Input.Keyboard.charPressedQueueCount = 0;
    for (int i = 0; i < MAX_KEYBOARD_KEYS; i++)
    {
        CORE.Input.Keyboard.previousKeyState[i] = CORE.Input.Keyboard.currentKeyState[i];
        CORE.Input.Keyboard.keyRepeatInFrame[i] = 0;
    }
    for (int i = 0; i < MAX_MOUSE_BUTTONS; i++) CORE.Input.Mouse.previousButtonState[i] = CORE.Input.Mouse.currentButtonState[i];
    CORE.Input.Mouse.previousWheelMove = CORE.Input.Mouse.currentWheelMove;
    CORE.Input.Mouse.currentWheelMove = (Vector2){ 0.0f, 0.0f };
    CORE.Input.Mouse.previousPosition = CORE.Input.Mouse.currentPosition;
    for (int i = 0; i < MAX_TOUCH_POINTS; i++) CORE.Input.Touch.previousTouchState[i] = CORE.Input.Touch.currentTouchState[i];
    memcpy(CORE.Input.Gamepad.previousButtonState, CORE.Input.Gamepad.currentButtonState, sizeof(CORE.Input.Gamepad.currentButtonState));
    CORE.Input.Gamepad.lastButtonPressed = GAMEPAD_BUTTON_UNKNOWN;
    gezPollEvents();
}

bool WindowShouldClose(void)
{
    return !CORE.Window.ready || CORE.Window.shouldClose;
}

static unsigned long long Now(void)
{
    struct timespec ts = { 0 };
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (unsigned long long)ts.tv_sec*1000000000LLU + (unsigned long long)ts.tv_nsec;
}

// The clock stops while gez can't be seen, or the Game Boy would run all the time it was away
static unsigned long long awayFrom = 0;
static unsigned long long awayFor = 0;

void GezAway(bool away)
{
    if (away) awayFrom = Now();
    else awayFor += Now() - awayFrom;
}

double GetTime(void)
{
    return (double)(Now() - awayFor - CORE.Time.base)*1e-9;
}

Vector2 GetWindowScaleDPI(void)
{
    return (Vector2){ density, density };
}

void SetWindowTitle(const char *title)
{
    CORE.Window.title = title;
}

void SetWindowMinSize(int width, int height)
{
    CORE.Window.screenMin = (Size){ width, height };
}

void SetWindowMaxSize(int width, int height)
{
    CORE.Window.screenMax = (Size){ width, height };
}

void SetMousePosition(int x, int y)
{
    CORE.Input.Mouse.currentPosition = (Vector2){ (float)x, (float)y };
}

void ShowCursor(void) { CORE.Input.Mouse.cursorHidden = false; }
void HideCursor(void) { CORE.Input.Mouse.cursorHidden = true; }
void EnableCursor(void) { CORE.Input.Mouse.cursorHidden = false; }
void DisableCursor(void) { CORE.Input.Mouse.cursorHidden = true; }

// what a phone has no window, monitor, clipboard or cursor for
void ToggleFullscreen(void) {}
void ToggleBorderlessWindowed(void) {}
void MaximizeWindow(void) {}
void MinimizeWindow(void) {}
void RestoreWindow(void) {}
void SetWindowState(unsigned int flags) {}
void ClearWindowState(unsigned int flags) {}
void SetWindowIcon(Image image) {}
void SetWindowIcons(Image *images, int count) {}
void SetWindowPosition(int x, int y) {}
void SetWindowMonitor(int monitor) {}
void SetWindowSize(int width, int height) {}
void SetWindowOpacity(float opacity) {}
void SetWindowFocused(void) {}
void *GetWindowHandle(void) { return NULL; }
int GetMonitorCount(void) { return 1; }
int GetCurrentMonitor(void) { return 0; }
Vector2 GetMonitorPosition(int monitor) { return (Vector2){ 0, 0 }; }
int GetMonitorWidth(int monitor) { return CORE.Window.display.width; }
int GetMonitorHeight(int monitor) { return CORE.Window.display.height; }
int GetMonitorPhysicalWidth(int monitor) { return 0; }
int GetMonitorPhysicalHeight(int monitor) { return 0; }
int GetMonitorRefreshRate(int monitor) { return 0; }
const char *GetMonitorName(int monitor) { return ""; }
Vector2 GetWindowPosition(void) { return (Vector2){ 0, 0 }; }
void SetClipboardText(const char *text) {}
const char *GetClipboardText(void) { return NULL; }
Image GetClipboardImage(void) { return (Image){ 0 }; }
void OpenURL(const char *url) {}
int SetGamepadMappings(const char *mappings) { return 0; }
void SetGamepadVibration(int gamepad, float leftMotor, float rightMotor, float duration) {}
void SetMouseCursor(int cursor) {}
const char *GetKeyName(int key) { return ""; }

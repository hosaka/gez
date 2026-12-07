// raylib's platform on Android, in place of its own, which needs NativeActivity. raylib's state is
// private to rcore.c, so this is built with it. The window and touches come from platform.zig.

#include "rcore.c"

#include <EGL/egl.h>
#include <android/keycodes.h>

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

int GezKeyFromAndroid(int keycode)
{
    if (keycode >= AKEYCODE_A && keycode <= AKEYCODE_Z) return KEY_A + keycode - AKEYCODE_A;
    if (keycode >= AKEYCODE_0 && keycode <= AKEYCODE_9) return KEY_ZERO + keycode - AKEYCODE_0;
    if (keycode >= AKEYCODE_F1 && keycode <= AKEYCODE_F12) return KEY_F1 + keycode - AKEYCODE_F1;
    if (keycode >= AKEYCODE_NUMPAD_0 && keycode <= AKEYCODE_NUMPAD_9) return KEY_KP_0 + keycode - AKEYCODE_NUMPAD_0;
    switch (keycode)
    {
        case AKEYCODE_DPAD_UP: return KEY_UP;
        case AKEYCODE_DPAD_DOWN: return KEY_DOWN;
        case AKEYCODE_DPAD_LEFT: return KEY_LEFT;
        case AKEYCODE_DPAD_RIGHT: return KEY_RIGHT;
        case AKEYCODE_ENTER: return KEY_ENTER;
        case AKEYCODE_ESCAPE: return KEY_ESCAPE;
        case AKEYCODE_DEL: return KEY_BACKSPACE;
        case AKEYCODE_FORWARD_DEL: return KEY_DELETE;
        case AKEYCODE_TAB: return KEY_TAB;
        case AKEYCODE_SPACE: return KEY_SPACE;
        case AKEYCODE_SHIFT_LEFT: return KEY_LEFT_SHIFT;
        case AKEYCODE_SHIFT_RIGHT: return KEY_RIGHT_SHIFT;
        case AKEYCODE_CTRL_LEFT: return KEY_LEFT_CONTROL;
        case AKEYCODE_CTRL_RIGHT: return KEY_RIGHT_CONTROL;
        case AKEYCODE_ALT_LEFT: return KEY_LEFT_ALT;
        case AKEYCODE_ALT_RIGHT: return KEY_RIGHT_ALT;
        case AKEYCODE_META_LEFT: return KEY_LEFT_SUPER;
        case AKEYCODE_META_RIGHT: return KEY_RIGHT_SUPER;
        case AKEYCODE_MENU: return KEY_KB_MENU;
        case AKEYCODE_CAPS_LOCK: return KEY_CAPS_LOCK;
        case AKEYCODE_SCROLL_LOCK: return KEY_SCROLL_LOCK;
        case AKEYCODE_NUM_LOCK: return KEY_NUM_LOCK;
        case AKEYCODE_SYSRQ: return KEY_PRINT_SCREEN;
        case AKEYCODE_BREAK: return KEY_PAUSE;
        case AKEYCODE_INSERT: return KEY_INSERT;
        case AKEYCODE_MOVE_HOME: return KEY_HOME;
        case AKEYCODE_MOVE_END: return KEY_END;
        case AKEYCODE_PAGE_UP: return KEY_PAGE_UP;
        case AKEYCODE_PAGE_DOWN: return KEY_PAGE_DOWN;
        case AKEYCODE_GRAVE: return KEY_GRAVE;
        case AKEYCODE_MINUS: return KEY_MINUS;
        case AKEYCODE_EQUALS: return KEY_EQUAL;
        case AKEYCODE_LEFT_BRACKET: return KEY_LEFT_BRACKET;
        case AKEYCODE_RIGHT_BRACKET: return KEY_RIGHT_BRACKET;
        case AKEYCODE_BACKSLASH: return KEY_BACKSLASH;
        case AKEYCODE_SEMICOLON: return KEY_SEMICOLON;
        case AKEYCODE_APOSTROPHE: return KEY_APOSTROPHE;
        case AKEYCODE_COMMA: return KEY_COMMA;
        case AKEYCODE_PERIOD: return KEY_PERIOD;
        case AKEYCODE_SLASH: return KEY_SLASH;
        case AKEYCODE_NUMPAD_ENTER: return KEY_KP_ENTER;
        case AKEYCODE_NUMPAD_DIVIDE: return KEY_KP_DIVIDE;
        case AKEYCODE_NUMPAD_MULTIPLY: return KEY_KP_MULTIPLY;
        case AKEYCODE_NUMPAD_SUBTRACT: return KEY_KP_SUBTRACT;
        case AKEYCODE_NUMPAD_ADD: return KEY_KP_ADD;
        case AKEYCODE_NUMPAD_DOT: return KEY_KP_DECIMAL;
        case AKEYCODE_NUMPAD_EQUALS: return KEY_KP_EQUAL;
        default: return KEY_NULL;
    }
}

int GezGamepadButtonFromAndroid(int keycode)
{
    switch (keycode)
    {
        case AKEYCODE_BUTTON_A: return GAMEPAD_BUTTON_RIGHT_FACE_DOWN;
        case AKEYCODE_BUTTON_B: return GAMEPAD_BUTTON_RIGHT_FACE_RIGHT;
        case AKEYCODE_BUTTON_X: return GAMEPAD_BUTTON_RIGHT_FACE_LEFT;
        case AKEYCODE_BUTTON_Y: return GAMEPAD_BUTTON_RIGHT_FACE_UP;
        case AKEYCODE_BUTTON_L1: return GAMEPAD_BUTTON_LEFT_TRIGGER_1;
        case AKEYCODE_BUTTON_R1: return GAMEPAD_BUTTON_RIGHT_TRIGGER_1;
        case AKEYCODE_BUTTON_L2: return GAMEPAD_BUTTON_LEFT_TRIGGER_2;
        case AKEYCODE_BUTTON_R2: return GAMEPAD_BUTTON_RIGHT_TRIGGER_2;
        case AKEYCODE_BUTTON_THUMBL: return GAMEPAD_BUTTON_LEFT_THUMB;
        case AKEYCODE_BUTTON_THUMBR: return GAMEPAD_BUTTON_RIGHT_THUMB;
        case AKEYCODE_BUTTON_SELECT: return GAMEPAD_BUTTON_MIDDLE_LEFT;
        case AKEYCODE_BUTTON_MODE: return GAMEPAD_BUTTON_MIDDLE;
        case AKEYCODE_BUTTON_START: return GAMEPAD_BUTTON_MIDDLE_RIGHT;
        case AKEYCODE_DPAD_UP: return GAMEPAD_BUTTON_LEFT_FACE_UP;
        case AKEYCODE_DPAD_DOWN: return GAMEPAD_BUTTON_LEFT_FACE_DOWN;
        case AKEYCODE_DPAD_LEFT: return GAMEPAD_BUTTON_LEFT_FACE_LEFT;
        case AKEYCODE_DPAD_RIGHT: return GAMEPAD_BUTTON_LEFT_FACE_RIGHT;
        default: return GAMEPAD_BUTTON_UNKNOWN;
    }
}

int InitPlatform(void)
{
    FLAG_SET(CORE.Window.flags, FLAG_FULLSCREEN_MODE);
    FLAG_SET(CORE.Window.flags, FLAG_WINDOW_HIGHDPI);
    if (!gezInitGraphics(FLAG_IS_SET(CORE.Window.flags, FLAG_MSAA_4X_HINT))) return -1;
    rlLoadExtensions(eglGetProcAddress);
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

// Android's key codes as raylib's keys and gamepad buttons

#include "raylib.h"

#include <android/keycodes.h>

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

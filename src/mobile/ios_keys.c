// The USB HID usages UIKit has for a keyboard's keys, as raylib's keys

#include "raylib.h"

int GezKeyFromHid(int usage)
{
    if (usage >= 0x04 && usage <= 0x1D) return KEY_A + usage - 0x04;
    if (usage >= 0x1E && usage <= 0x26) return KEY_ONE + usage - 0x1E;
    if (usage >= 0x3A && usage <= 0x45) return KEY_F1 + usage - 0x3A;
    if (usage >= 0x59 && usage <= 0x61) return KEY_KP_1 + usage - 0x59;
    switch (usage)
    {
        case 0x27: return KEY_ZERO;
        case 0x28: return KEY_ENTER;
        case 0x29: return KEY_ESCAPE;
        case 0x2A: return KEY_BACKSPACE;
        case 0x2B: return KEY_TAB;
        case 0x2C: return KEY_SPACE;
        case 0x2D: return KEY_MINUS;
        case 0x2E: return KEY_EQUAL;
        case 0x2F: return KEY_LEFT_BRACKET;
        case 0x30: return KEY_RIGHT_BRACKET;
        case 0x31: return KEY_BACKSLASH;
        case 0x33: return KEY_SEMICOLON;
        case 0x34: return KEY_APOSTROPHE;
        case 0x35: return KEY_GRAVE;
        case 0x36: return KEY_COMMA;
        case 0x37: return KEY_PERIOD;
        case 0x38: return KEY_SLASH;
        case 0x39: return KEY_CAPS_LOCK;
        case 0x46: return KEY_PRINT_SCREEN;
        case 0x47: return KEY_SCROLL_LOCK;
        case 0x48: return KEY_PAUSE;
        case 0x49: return KEY_INSERT;
        case 0x4A: return KEY_HOME;
        case 0x4B: return KEY_PAGE_UP;
        case 0x4C: return KEY_DELETE;
        case 0x4D: return KEY_END;
        case 0x4E: return KEY_PAGE_DOWN;
        case 0x4F: return KEY_RIGHT;
        case 0x50: return KEY_LEFT;
        case 0x51: return KEY_DOWN;
        case 0x52: return KEY_UP;
        case 0x53: return KEY_NUM_LOCK;
        case 0x54: return KEY_KP_DIVIDE;
        case 0x55: return KEY_KP_MULTIPLY;
        case 0x56: return KEY_KP_SUBTRACT;
        case 0x57: return KEY_KP_ADD;
        case 0x58: return KEY_KP_ENTER;
        case 0x62: return KEY_KP_0;
        case 0x63: return KEY_KP_DECIMAL;
        case 0x65: return KEY_KB_MENU;
        case 0x67: return KEY_KP_EQUAL;
        case 0xE0: return KEY_LEFT_CONTROL;
        case 0xE1: return KEY_LEFT_SHIFT;
        case 0xE2: return KEY_LEFT_ALT;
        case 0xE3: return KEY_LEFT_SUPER;
        case 0xE4: return KEY_RIGHT_CONTROL;
        case 0xE5: return KEY_RIGHT_SHIFT;
        case 0xE6: return KEY_RIGHT_ALT;
        case 0xE7: return KEY_RIGHT_SUPER;
        default: return KEY_NULL;
    }
}

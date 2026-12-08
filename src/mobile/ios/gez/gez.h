// What libgez.a, which zig builds from src/mobile/ios.zig, has for the app. Everything's on the main
// thread.

#include <stdbool.h>

typedef struct {
    void (*pick_rom)(void);
    void (*haptic)(void);
} GezCallbacks;

bool gez_start(const char *files, const char *roms, GezCallbacks callbacks);
void gez_frame(void);
void gez_background(void);
void gez_foreground(void);
void gez_resize(int width, int height, float scale);
void gez_insets(float top, float right, float bottom, float left);
void gez_dark(bool dark);
void gez_picked(const char *path);
void gez_touch(int id, float x, float y, bool down);
bool gez_key(int usage, bool down);
void gez_pad(int device, const char *name, unsigned int buttons, const float axes[8]);
void gez_pad_gone(int device);

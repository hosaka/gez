// raylib's core, with the app id raylib doesn't give its window, which Wayland goes by to match the
// window to gez.desktop
#define GLFW_INCLUDE_NONE
#include "GLFW/glfw3.h"

static void gezDefaultWindowHints(void)
{
    glfwDefaultWindowHints();
    glfwWindowHintString(GLFW_WAYLAND_APP_ID, "gez");
}

// raylib's GLFW platform starts the window's hints with it, which wipes any that were set before
#define glfwDefaultWindowHints gezDefaultWindowHints
#include "rcore.c"

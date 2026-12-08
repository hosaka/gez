// rlgl includes OpenGL ES where Khronos has it, and iOS has it in its own framework, without the
// extensions' names for what OpenGL ES 3 has itself
#include <OpenGLES/ES3/glext.h>

#define GL_DEPTH_COMPONENT24_OES GL_DEPTH_COMPONENT24
#define GL_DEPTH_COMPONENT32_OES 0x81A7
#define GL_R32F_EXT GL_R32F
#define GL_RED_EXT GL_RED
#define GL_RGB32F_EXT GL_RGB32F
#define GL_RGBA32F_EXT GL_RGBA32F

// ahl_gles_version: the OpenGL ES version of the world (ro.opengles.version) and whether it has the Android extension pack.
//
// On a device the product sets ro.opengles.version for its GPU (goldfish and cuttlefish from what the host's GPU offers at
// boot). The world's GLES is ANGLE (ro.hardware.egl) on Vulkan from Mesa's Venus and the process's render server: what it
// offers is the desktop's GPU, known only when the world starts. broker/device-world.sh runs this program in the world, with
// the render server of the broker, before system_server reads the property (ActivityManagerService's reqGlEsVersion, the
// PackageManager's feature list), as it asks ahl_vulkan_features (report what the world has).
//
// The version is the one CTS checks it against (android.opengl.cts.OpenGlEsVersionTest): the highest version a context can
// be made of (an ES 3 config with minor version 2, 1, 0 asked for, EGL_KHR_create_context, else ES 2), as the context's
// GL_VERSION ("OpenGL ES M.N") names it.
// The extension pack: GL_ANDROID_extension_pack_es31a among the context's extensions, which that test requires the feature
// android.hardware.opengles.aep for (testExtensionPack).
//
// The world has no service manager yet then (the broker is it), and two things on the way would wait for it for ever:
// - Android's EGL loader asks the GPU service for ANGLE's feature overrides, with ro.zygote.disable_gl_preload at every load.
//   So the program is linked with ANGLE itself and asks for its display as the loader does (egl_display.cpp).
// - ANGLE's query of the surface formats without a surface (VK_GOOGLE_surfaceless_query,
//   DisplayVk::initSupportedSurfaceFormatColorspaces) goes through Android's Vulkan loader to gralloc's allocator service
//   (AHardwareBuffer_isSupported). This program has no surface: the feature is off in its own environment
//   (ANGLE_FEATURE_OVERRIDES_DISABLED); the version ANGLE offers does not depend on it (vk::Renderer::getMaxSupportedESVersion:
//   the device's features and limits).
//
// Output, one line each: "version N" (major << 16 | minor), "aep 1" or "aep 0", "renderer TEXT" (for the log). Exit status 0
// when a context was made, 1 otherwise (then nothing is reported: the property stays unset).
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <EGL/eglext_angle.h>
#include <GLES2/gl2.h>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>

namespace {

// a context of that version on a 1x1 pbuffer, current; false if there is none
bool context(EGLDisplay d, int32_t major, int32_t minor) {
    const EGLint attrs[] = {EGL_RENDERABLE_TYPE, major >= 3 ? EGL_OPENGL_ES3_BIT_KHR : EGL_OPENGL_ES2_BIT,
                            EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_NONE};
    EGLConfig config;
    EGLint n = 0;
    if (!eglChooseConfig(d, attrs, &config, 1, &n) || n < 1) return false;
    const EGLint ctx[] = {EGL_CONTEXT_MAJOR_VERSION_KHR, major, EGL_CONTEXT_MINOR_VERSION_KHR, minor, EGL_NONE};
    EGLContext c = eglCreateContext(d, config, EGL_NO_CONTEXT, ctx);
    if (c == EGL_NO_CONTEXT) return false;
    const EGLint pb[] = {EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE};
    EGLSurface s = eglCreatePbufferSurface(d, config, pb);
    if (s == EGL_NO_SURFACE || !eglMakeCurrent(d, s, s, c)) return false;
    return true;
}

}  // namespace

int main() {
    setenv("ANGLE_FEATURE_OVERRIDES_DISABLED", "supportsSurfacelessQueryExtension", 1);
    const EGLAttrib vulkan[] = {EGL_PLATFORM_ANGLE_TYPE_ANGLE, EGL_PLATFORM_ANGLE_TYPE_VULKAN_ANGLE, EGL_NONE};
    EGLDisplay d = eglGetPlatformDisplay(EGL_PLATFORM_ANGLE_ANGLE, reinterpret_cast<void*>(EGL_DEFAULT_DISPLAY), vulkan);
    if (d == EGL_NO_DISPLAY || !eglInitialize(d, nullptr, nullptr)) {
        fprintf(stderr, "ahl_gles_version: no EGL display\n");
        return 1;
    }
    if (!context(d, 3, 2) && !context(d, 3, 1) && !context(d, 3, 0) && !context(d, 2, 0)) {
        fprintf(stderr, "ahl_gles_version: no OpenGL ES context (EGL error 0x%x)\n", eglGetError());
        return 1;
    }
    const char* version = reinterpret_cast<const char*>(glGetString(GL_VERSION));
    int32_t major = 0, minor = 0;
    if (version == nullptr || sscanf(version, "OpenGL ES %d.%d", &major, &minor) != 2 || major < 2) {
        fprintf(stderr, "ahl_gles_version: GL_VERSION \"%s\"\n", version == nullptr ? "" : version);
        return 1;
    }
    const char* extensions = reinterpret_cast<const char*>(glGetString(GL_EXTENSIONS));
    const bool aep = extensions != nullptr && strstr(extensions, "GL_ANDROID_extension_pack_es31a") != nullptr;
    const char* renderer = reinterpret_cast<const char*>(glGetString(GL_RENDERER));
    printf("version %d\naep %d\nrenderer %s\n", (major << 16) | minor, aep ? 1 : 0, renderer == nullptr ? "" : renderer);
    return 0;
}

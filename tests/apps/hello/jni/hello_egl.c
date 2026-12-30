/* A library linked to libEGL's eglCreateNativeClientBufferANDROID (NDK API 26), as apps have them: it loads only where the native bridge's libEGL has the function too (arm64.sh). */
extern void *eglCreateNativeClientBufferANDROID(const int *attributes);

__attribute__((visibility("default"))) void *hello_client_buffer_function(void) { return (void *)&eglCreateNativeClientBufferANDROID; }

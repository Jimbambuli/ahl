/* Test JNI library of io.github.jimbambuli.ahl.hello, built for x86_64 and arm64-v8a against bionic (NDK-style stubs, hello_stubs.c):
 * JNI_OnLoad + RegisterNatives (Native.abi) and a by-name native (Java_..._add); snprintf comes from the app's libc. */
#include <android/native_window_jni.h>
#include <jni.h>
#include <stdint.h>
#include <stdio.h>

static jstring abi(JNIEnv *env, jclass c)
{
	(void)c;
	char b[96];
#if defined(__aarch64__)
	snprintf(b, sizeof b, "%s via snprintf", "arm64");
#elif defined(__x86_64__)
	snprintf(b, sizeof b, "%s via snprintf", "x86_64");
#endif
	return (*env)->NewStringUTF(env, b);
}

/* A picture in a surface's buffer of w x h pixels with Android's buffer transform (ANativeWindow_setBuffersTransform), for
 * window.sh: quarters red (top left), green (top right), blue (bottom left), yellow (bottom right) as the buffer has them,
 * or all green (solid). The compositor shows them turned by the transform. */
static jboolean quarters(JNIEnv *env, jclass c, jobject surface, jint transform, jint w, jint h, jboolean solid)
{
	(void)c;
	ANativeWindow *win = ANativeWindow_fromSurface(env, surface);
	if (!win) return JNI_FALSE;
	ANativeWindow_Buffer b;
	if (ANativeWindow_setBuffersGeometry(win, w, h, WINDOW_FORMAT_RGBA_8888) != 0 || ANativeWindow_setBuffersTransform(win, transform) != 0
	    || ANativeWindow_lock(win, &b, NULL) != 0) {
		ANativeWindow_release(win);
		return JNI_FALSE;
	}
	static const uint32_t colour[4] = {0xff0000ff, 0xff00ff00, 0xffff0000, 0xff00ffff};   /* RGBA bytes: red, green, blue, yellow */
	for (int32_t y = 0; y < b.height; y++)
		for (int32_t x = 0; x < b.width; x++)
			((uint32_t *)b.bits)[y * b.stride + x] = solid ? colour[1] : colour[(y * 2 >= b.height ? 2 : 0) + (x * 2 >= b.width ? 1 : 0)];
	ANativeWindow_unlockAndPost(win);
	ANativeWindow_release(win);
	return JNI_TRUE;
}

JNIEXPORT jint JNICALL Java_io_github_jimbambuli_ahl_hello_Native_add(JNIEnv *env, jclass c, jint a, jint b) { (void)env; (void)c; return a + b; }

JNIEXPORT jint JNI_OnLoad(JavaVM *vm, void *r)
{
	(void)r;
	JNIEnv *env;
	if ((*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6) != JNI_OK) return JNI_ERR;
	jclass k = (*env)->FindClass(env, "io/github/jimbambuli/ahl/hello/Native");
	static const JNINativeMethod m[] = {{"abi", "()Ljava/lang/String;", (void *)abi},
		{"quarters", "(Landroid/view/Surface;IIIZ)Z", (void *)quarters}};
	if (!k || (*env)->RegisterNatives(env, k, m, 2)) return JNI_ERR;
	return JNI_VERSION_1_6;
}

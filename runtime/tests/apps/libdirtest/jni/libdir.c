// liblibdir: which build of the library is loaded (its ABI and the version components/broker.sh gives it) and where its
// code lies in the process (the address of one of its functions, which Main finds in /proc/self/maps). No libc.
#include <jni.h>
#include <stdint.h>

#if defined(__aarch64__)
#define ABI "arm64"
#elif defined(__x86_64__)
#define ABI "x86_64"
#endif

JNIEXPORT jstring JNICALL Java_io_github_jimbambuli_ahl_libdir_Main_build(JNIEnv* env, jclass c) {
    (void)c;
    return (*env)->NewStringUTF(env, ABI " " LIBDIR_VERSION);
}

JNIEXPORT jlong JNICALL Java_io_github_jimbambuli_ahl_libdir_Main_address(JNIEnv* env, jclass c) {
    (void)env; (void)c;
    return (jlong)(uintptr_t)&Java_io_github_jimbambuli_ahl_libdir_Main_build;
}

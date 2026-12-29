// libiso: direct system calls (no libc) for isotest: call(nr, a..f) -> result or -errno; a String arg is passed as UTF-8 bytes, a byte[] as a pointer to a copy (what the call wrote there is in the array afterwards), a Number as is.
// Callers use x86_64 numbers and open flags; built as arm64 code the library translates them to arm64's (as_arm64), using the call arm64's libc makes where arm64 has none (open, stat, unlink).
// A number without an entry is not made (-9998).
#include <jni.h>
#include <stdint.h>

static int64_t sys(int64_t n, int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, int64_t f) {
#if defined(__x86_64__)
    int64_t r;
    register int64_t r10 __asm__("r10") = d, r8 __asm__("r8") = e, r9 __asm__("r9") = f;
    __asm__ volatile("syscall" : "=a"(r) : "a"(n), "D"(a), "S"(b), "d"(c), "r"(r10), "r"(r8), "r"(r9) : "rcx", "r11", "memory");
    return r;
#else
    register int64_t x8 __asm__("x8") = n, x0 __asm__("x0") = a, x1 __asm__("x1") = b, x2 __asm__("x2") = c, x3 __asm__("x3") = d, x4 __asm__("x4") = e, x5 __asm__("x5") = f;
    __asm__ volatile("svc #0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2), "r"(x3), "r"(x4), "r"(x5) : "memory");
    return x0;
#endif
}

#if defined(__aarch64__)
// the open flags whose bits differ: O_DIRECT, O_LARGEFILE, O_DIRECTORY, O_NOFOLLOW
static int64_t open_flags(int64_t f) {
    return (f & ~(int64_t)0740000) | (f & 040000 ? 0200000 : 0) | (f & 0100000 ? 0400000 : 0) | (f & 0200000 ? 040000 : 0) | (f & 0400000 ? 0100000 : 0);
}
static int64_t as_arm64(int64_t n, int64_t* v) {
    static const int16_t same[][2] = {{0, 63}, {1, 64}, {3, 57}, {5, 80}, {17, 67}, {41, 198}, {42, 203}, {49, 200}, {50, 201}, {53, 199}, {55, 209}, {59, 221}, {62, 129}, {63, 160}, {76, 45},
        {101, 117}, {129, 138}, {140, 141}, {141, 140}, {144, 119}, {145, 120}, {155, 41}, {157, 167}, {188, 5}, {200, 130}, {234, 131}, {254, 27}, {258, 34}, {262, 79},
        {263, 35}, {266, 36}, {267, 78}, {268, 53}, {272, 97}, {280, 88}, {294, 26}, {298, 241}, {302, 261}, {308, 268}, {310, 270}, {311, 271}, {316, 276}, {319, 279},
        {321, 280}, {322, 281}};
    switch (n) {
    case 2: v[3] = v[2]; v[2] = open_flags(v[1]); v[1] = v[0]; v[0] = -100; return 56;  // open: openat(AT_FDCWD, ...)
    case 4: v[2] = v[1]; v[1] = v[0]; v[0] = -100; v[3] = 0; return 79;  // stat: newfstatat(AT_FDCWD, ..., 0)
    case 87: v[1] = v[0]; v[0] = -100; v[2] = 0; return 35;  // unlink: unlinkat(AT_FDCWD, ..., 0)
    case 257: v[2] = open_flags(v[2]); return 56;
    case 56: { int64_t tls = v[4]; v[4] = v[3]; v[3] = tls; return 220; }  // clone: tls before the child's tid
    }
    if (n >= 424) return n;
    for (uint32_t i = 0; i < sizeof same / sizeof same[0]; i++) if (same[i][0] == n) return same[i][1];
    return -1;
}
#endif

JNIEXPORT jstring JNICALL Java_io_github_jimbambuli_ahl_isotest_Try_arch(JNIEnv* env, jclass c) {
#if defined(__aarch64__)
    return (*env)->NewStringUTF(env, "arm64");
#else
    return (*env)->NewStringUTF(env, "x86_64");
#endif
}

JNIEXPORT jlong JNICALL Java_io_github_jimbambuli_ahl_isotest_Try_call(JNIEnv* env, jclass c, jlong nr, jobjectArray args) {
    jclass bytes = (*env)->FindClass(env, "[B"), num = (*env)->FindClass(env, "java/lang/Number"), str = (*env)->FindClass(env, "java/lang/String");
    jmethodID lv = (*env)->GetMethodID(env, num, "longValue", "()J");
    int64_t v[6] = {0, 0, 0, 0, 0, 0};
    char buf[6][512];
    for (jint i = 0; i < (*env)->GetArrayLength(env, args) && i < 6; i++) {
        jobject o = (*env)->GetObjectArrayElement(env, args, i);
        if ((*env)->IsInstanceOf(env, o, num)) { v[i] = (*env)->CallLongMethod(env, o, lv); continue; }
        jsize n;
        if ((*env)->IsInstanceOf(env, o, str)) {
            n = (*env)->GetStringUTFLength(env, o);
            if (n > 500) return -9999;
            (*env)->GetStringUTFRegion(env, o, 0, (*env)->GetStringLength(env, o), buf[i]);
            buf[i][n] = 0;
        } else if ((*env)->IsInstanceOf(env, o, bytes)) {
            n = (*env)->GetArrayLength(env, o);
            if (n > 500) return -9999;
            (*env)->GetByteArrayRegion(env, o, 0, n, (jbyte*)buf[i]);
        }
        v[i] = (int64_t)(intptr_t)buf[i];
    }
#if defined(__aarch64__)
    nr = as_arm64(nr, v);
    if (nr < 0) return -9998;
#endif
    const int64_t r = sys(nr, v[0], v[1], v[2], v[3], v[4], v[5]);
    for (jint i = 0; i < (*env)->GetArrayLength(env, args) && i < 6; i++) {
        jobject o = (*env)->GetObjectArrayElement(env, args, i);
        if ((*env)->IsInstanceOf(env, o, bytes)) (*env)->SetByteArrayRegion(env, o, 0, (*env)->GetArrayLength(env, o), (jbyte*)buf[i]);
    }
    return r;
}

JNIEXPORT jlong JNICALL Java_io_github_jimbambuli_ahl_isotest_Try_peerPidfd(JNIEnv* env, jclass c, jlong fd) {
    int32_t pidfd = -1;
    uint32_t len = sizeof(pidfd);
#if defined(__aarch64__)
    const int64_t getsockopt_nr = 209;
#else
    const int64_t getsockopt_nr = 55;
#endif
    int64_t r = sys(getsockopt_nr, fd, 1 /* SOL_SOCKET */, 77 /* SO_PEERPIDFD */, (int64_t)(intptr_t)&pidfd, (int64_t)(intptr_t)&len, 0);
    return r < 0 ? r : pidfd;
}

// swap(a, b, ms): a process of the app's own, which outlives the app's end by ActivityManagerService, exchanges a[i] and b[i] (renameat2) for ms
// milliseconds: a directory and a symbolic link take turns at one name while the system works there (tests/smoke/links.sh). Its pid or -errno.
#define SWAPS 400
static char swaps[2][SWAPS][256];
JNIEXPORT jlong JNICALL Java_io_github_jimbambuli_ahl_isotest_Try_swap(JNIEnv* env, jclass c, jobjectArray a, jobjectArray b, jint ms) {
#if defined(__aarch64__)
    const int64_t clone_nr = 220, rename_nr = 276, clock_nr = 113, exit_nr = 94, setsid_nr = 157;
#else
    const int64_t clone_nr = 56, rename_nr = 316, clock_nr = 228, exit_nr = 231, setsid_nr = 112;
#endif
    const jsize n = (*env)->GetArrayLength(env, a);
    if (n > SWAPS || (*env)->GetArrayLength(env, b) != n) return -9999;
    for (jsize i = 0; i < n; i++) for (int32_t k = 0; k < 2; k++) {
        jstring s = (*env)->GetObjectArrayElement(env, k == 0 ? a : b, i);
        const jsize l = (*env)->GetStringUTFLength(env, s);
        if (l > 255) return -9999;
        (*env)->GetStringUTFRegion(env, s, 0, (*env)->GetStringLength(env, s), swaps[k][i]);
        swaps[k][i][l] = 0;
        (*env)->DeleteLocalRef(env, s);
    }
    const int64_t pid = sys(clone_nr, 17 /* SIGCHLD */, 0, 0, 0, 0, 0);
    if (pid != 0) return pid;
    int64_t t0[2], t[2];
    sys(setsid_nr, 0, 0, 0, 0, 0, 0);
    sys(clock_nr, 1, (int64_t)(intptr_t)t0, 0, 0, 0, 0);
    do {
        for (jsize i = 0; i < n; i++) sys(rename_nr, -100, (int64_t)(intptr_t)swaps[0][i], -100, (int64_t)(intptr_t)swaps[1][i], 2 /* RENAME_EXCHANGE */, 0);
        sys(clock_nr, 1, (int64_t)(intptr_t)t, 0, 0, 0, 0);
    } while ((t[0] - t0[0]) * 1000 + (t[1] - t0[1]) / 1000000 < ms);
    sys(exit_nr, 0, 0, 0, 0, 0, 0);
    return 0;
}

// childOpen(path, orphan): what a process forked here gets from opening path (a descriptor or -errno); orphan: one whose own parent has ended
JNIEXPORT jlong JNICALL Java_io_github_jimbambuli_ahl_isotest_Try_childOpen(JNIEnv* env, jclass c, jstring path, jboolean orphan) {
#if defined(__aarch64__)
    const int64_t clone_nr = 220, pipe_nr = 59, read_nr = 63, write_nr = 64, open_nr = 56, sleep_nr = 101, exit_nr = 94, close_nr = 57, wait_nr = 260;
#else
    const int64_t clone_nr = 56, pipe_nr = 293, read_nr = 0, write_nr = 1, open_nr = 257, sleep_nr = 35, exit_nr = 231, close_nr = 3, wait_nr = 61;
#endif
    int32_t p[2];
    const char* f = (*env)->GetStringUTFChars(env, path, 0);
    int64_t r = sys(pipe_nr, (int64_t)p, 0, 0, 0, 0, 0);
    if (r < 0) return r;
    const int64_t child = sys(clone_nr, 17, 0, 0, 0, 0, 0);   // SIGCHLD
    if (child == 0) {
        if (orphan) {
            if (sys(clone_nr, 17, 0, 0, 0, 0, 0) != 0) sys(exit_nr, 0, 0, 0, 0, 0, 0);
            const int64_t t[2] = {0, 200000000};
            sys(sleep_nr, (int64_t)t, 0, 0, 0, 0, 0);
        }
        r = sys(open_nr, -100, (int64_t)f, 0, 0, 0, 0);
        sys(write_nr, p[1], (int64_t)&r, sizeof r, 0, 0, 0);
        sys(exit_nr, 0, 0, 0, 0, 0, 0);
    }
    sys(close_nr, p[1], 0, 0, 0, 0, 0);
    r = child;
    if (child > 0 && sys(read_nr, p[0], (int64_t)&r, sizeof r, 0, 0, 0) != sizeof r) r = -9997;
    sys(close_nr, p[0], 0, 0, 0, 0, 0);
    if (child > 0) sys(wait_nr, child, 0, 0, 0, 0, 0);
    (*env)->ReleaseStringUTFChars(env, path, f);
    return r;
}

/* The NDK's C library on the shared storage by path (tests/apps/filetest Pa.java): fopen, and a child forked without exec */
#include <errno.h>
#include <fcntl.h>
#include <jni.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

JNIEXPORT jbyteArray JNICALL Java_io_github_jimbambuli_ahl_files_Pa_fread(JNIEnv* env, jclass c, jstring path, jintArray err) {
    (void)c;
    const char* p = (*env)->GetStringUTFChars(env, path, NULL);
    FILE* f = fopen(p, "rb");
    jint e = f == NULL ? errno : 0;
    (*env)->ReleaseStringUTFChars(env, path, p);
    if (f == NULL) { (*env)->SetIntArrayRegion(env, err, 0, 1, &e); return NULL; }
    size_t n = 0, cap = 65536;
    char* b = malloc(cap);
    for (size_t k; b != NULL && (k = fread(b + n, 1, cap - n, f)) > 0; ) {
        n += k;
        if (n == cap) { char* g = realloc(b, cap *= 2); if (g == NULL) { free(b); b = NULL; } else b = g; }
    }
    fclose(f);
    if (b == NULL) return NULL;
    jbyteArray r = (*env)->NewByteArray(env, (jsize)n);
    (*env)->SetByteArrayRegion(env, r, 0, (jsize)n, (const jbyte*)b);
    free(b);
    return r;
}

/* the child only calls stat, open and write: async-signal-safe after a fork of a threaded process */
JNIEXPORT jintArray JNICALL Java_io_github_jimbambuli_ahl_files_Pa_forkStat(JNIEnv* env, jclass c, jstring path) {
    (void)c;
    const char* p = (*env)->GetStringUTFChars(env, path, NULL);
    int fds[2];
    jint r[2] = {-1, -1};
    if (pipe(fds) == 0) {
        const pid_t pid = fork();
        if (pid == 0) {
            struct stat s;
            int32_t v[2];
            v[0] = stat(p, &s) == 0 ? 0 : errno;
            const int fd = open(p, O_RDONLY);
            v[1] = fd >= 0 ? 0 : errno;
            (void)!write(fds[1], v, sizeof(v));
            _exit(0);
        }
        close(fds[1]);
        int32_t v[2];
        if (pid > 0 && read(fds[0], v, sizeof(v)) == (ssize_t)sizeof(v)) { r[0] = v[0]; r[1] = v[1]; }
        close(fds[0]);
        if (pid > 0) waitpid(pid, NULL, 0);
    }
    (*env)->ReleaseStringUTFChars(env, path, p);
    jintArray a = (*env)->NewIntArray(env, 2);
    (*env)->SetIntArrayRegion(env, a, 0, 2, r);
    return a;
}

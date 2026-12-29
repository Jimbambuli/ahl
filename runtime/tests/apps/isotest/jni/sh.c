// libisosh: what the calls on a missing path answer (missing.h), and a command through bionic's popen, the shell an app's native code gets (/bin/sh or /system/bin/sh): its output, then "status exit N" or "status signal N" (pidns.sh)
#include <jni.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include "../../missing.h"

JNIEXPORT jstring JNICALL Java_io_github_jimbambuli_ahl_isotest_NsProbe_popen(JNIEnv* env, jclass c, jstring cmd) {
    const char* s = (*env)->GetStringUTFChars(env, cmd, NULL);
    char out[8192];
    size_t n = 0;
    FILE* f = popen(s, "r");
    (*env)->ReleaseStringUTFChars(env, cmd, s);
    if (f == NULL) return (*env)->NewStringUTF(env, "status popen failed");
    for (size_t r; n < sizeof out - 64 && (r = fread(out + n, 1, sizeof out - 64 - n, f)) > 0;) n += r;
    const int32_t st = pclose(f);
    if (st == -1) snprintf(out + n, sizeof out - n, "status pclose failed");
    else if (WIFSIGNALED(st)) snprintf(out + n, sizeof out - n, "status signal %d", WTERMSIG(st));
    else snprintf(out + n, sizeof out - n, "status exit %d", WEXITSTATUS(st));
    return (*env)->NewStringUTF(env, out);
}

JNIEXPORT jstring JNICALL Java_io_github_jimbambuli_ahl_isotest_Try_missing(JNIEnv* env, jclass c) {
    (void)c;
    char out[2048];
    missing(out, sizeof(out));
    return (*env)->NewStringUTF(env, out);
}

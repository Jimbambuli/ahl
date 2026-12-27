// libahl_d_seal (bionic, the broker): what confines an isolated process with this kernel (jni/seal.h seal_report, AHL
// and an app's sandbox: /sys, abstract sockets (seal_sys_report), for the self-test (ahl.SystemZygote:
// ro.ahl.isolated_protection, ro.ahl.sys_view)
#include <jni.h>

#include "seal.h"

JNIEXPORT jstring JNICALL Java_ahl_SystemZygote_nIsolatedProtection(JNIEnv* env, jclass c) {
    char r[150];
    seal_report(r, sizeof(r));
    return (*env)->NewStringUTF(env, r);
}

JNIEXPORT jstring JNICALL Java_ahl_SystemZygote_nSysView(JNIEnv* env, jclass c) {
    char r[350];
    seal_sys_report(r, sizeof(r));
    return (*env)->NewStringUTF(env, r);
}

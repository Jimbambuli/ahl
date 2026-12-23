// The NDK's AMidi on an opened device: a note to its first input, the answer from its first output.
#include <amidi/AMidi.h>
#include <jni.h>
#include <stdio.h>
#include <time.h>
#include <unistd.h>

static int64_t now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1000000000LL + t.tv_nsec; }

JNIEXPORT jstring JNICALL Java_io_github_jimbambuli_ahl_music_Main_amidi(JNIEnv* env, jclass c, jobject java) {
    (void)c;
    char s[256];
    AMidiDevice* d = NULL;
    AMidiInputPort* in = NULL;
    AMidiOutputPort* out = NULL;
    const media_status_t a = AMidiDevice_fromJava(env, java, &d), b = AMidiInputPort_open(d, 0, &in), o = AMidiOutputPort_open(d, 0, &out);
    if (a != AMEDIA_OK || b != AMEDIA_OK || o != AMEDIA_OK) {
        snprintf(s, sizeof s, "failed %d %d %d", a, b, o);
        return (*env)->NewStringUTF(env, s);
    }
    usleep(300000);
    const uint8_t note[] = {0x91, 0x40, 0x50};
    const int64_t sent = now();
    AMidiInputPort_send(in, note, sizeof note);
    snprintf(s, sizeof s, "no answer");
    for (int32_t i = 0; i < 1000; i++) {
        int32_t op; uint8_t m[64]; size_t n; int64_t t;
        if (AMidiOutputPort_receive(out, &op, m, sizeof m, &n, &t) > 0 && op == AMIDI_OPCODE_DATA && n == 3) {
            snprintf(s, sizeof s, "type %d in %zd out %zd got %02x %02x %02x after_us %lld age_us %lld", AMidiDevice_getType(d), AMidiDevice_getNumInputPorts(d),
                    AMidiDevice_getNumOutputPorts(d), m[0], m[1], m[2], (long long)(now() - sent) / 1000, (long long)(now() - t) / 1000);
            break;
        }
        usleep(1000);
    }
    AMidiInputPort_close(in); AMidiOutputPort_close(out); AMidiDevice_release(d);
    return (*env)->NewStringUTF(env, s);
}

// libaudtest: sound output of an app's native code, built as x86_64 and as arm64 code (tests/smoke/audiotrack.sh). One case
// is a way of output and a load, run for some seconds; it returns one line "ok ..." or "FAIL ..." with what it measured.
// Ways of output, each ending in an AudioTrack of the app's process (libaudioclient, host code also in an arm64 app):
//   callback  AAudio with a data callback (AudioTrack's callback thread calls it: what Unity and other engines use)
//   write     AAudio, blocking writes with a time limit (AAudioStream_write) from the case's thread
//   opensl    OpenSL ES, a buffer queue player (its callback on AudioTrack's callback thread)
//   track     android.media.AudioTrack in streaming mode, blocking writes from a Java thread (Main.java; this library only
//             loads it, setTarget names that thread)
// Loads:
//   none      nothing besides the sound
//   cpu       a busy thread per processor
//   gc        the stop-the-world of a garbage collector as Boehm's (IL2CPP, Mono: Unity) does it on Android, every 2 ms on the
//             thread that moves the sound: SIGPWR, whose handler acknowledges and waits in sigsuspend until SIGXCPU resumes it
//             (the handler keeps errno, as a handler has to)
// The sound is a sine of 440 Hz at a fifth of full scale, stereo, 48000 Hz.
#define _GNU_SOURCE
#include <SLES/OpenSLES.h>
#include <SLES/OpenSLES_Android.h>
#include <aaudio/AAudio.h>
#include <errno.h>
#include <jni.h>
#include <math.h>
#include <pthread.h>
#include <semaphore.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/syscall.h>
#include <time.h>
#include <unistd.h>

#define RATE 48000
#define BURST 480u   // frames a write or a buffer of the queue has (10 ms)

static _Atomic int32_t target;    // the thread that moves the sound (0: none yet)
static atomic_bool stopping;      // the load ends
static atomic_uint_fast64_t frames, calls, last_ns, max_gap_ns;   // frames moved, callbacks, the longest pause between them
static atomic_uint_fast32_t rounds, missed;                        // suspensions of the target, unacknowledged ones
static double phase;

static uint64_t now_ns(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint64_t)t.tv_sec * 1000000000u + (uint64_t)t.tv_nsec;
}

static int32_t my_tid(void) { return (int32_t)syscall(SYS_gettid); }

// a moving step: the frames, the pause since the last one
static void moved(uint32_t n) {
    const uint64_t t = now_ns(), l = atomic_exchange(&last_ns, t);
    if (l != 0 && t - l > atomic_load(&max_gap_ns)) atomic_store(&max_gap_ns, t - l);
    atomic_fetch_add(&frames, n);
    atomic_fetch_add(&calls, 1);
}

static void sine_f(float* f, uint32_t n) {
    for (uint32_t i = 0; i < n; i++) {
        const float v = (float)(0.2 * sin(phase));
        f[2 * i] = v; f[2 * i + 1] = v;
        phase += 2.0 * M_PI * 440.0 / RATE;
    }
    phase = fmod(phase, 2.0 * M_PI);
}

static void sine_s(int16_t* s, uint32_t n) {
    for (uint32_t i = 0; i < n; i++) {
        const int16_t v = (int16_t)(0.2 * 32767.0 * sin(phase));
        s[2 * i] = v; s[2 * i + 1] = v;
        phase += 2.0 * M_PI * 440.0 / RATE;
    }
    phase = fmod(phase, 2.0 * M_PI);
}

// --- loads
static sem_t acked;
static _Atomic uint32_t stop_count, resumed_count;   // rounds begun, rounds the world was resumed after (Boehm's GC_stop_count)

static void on_suspend(int32_t sig) {
    (void)sig;
    const int32_t e = errno;
    const uint32_t mine = atomic_load(&stop_count);
    sem_post(&acked);
    sigset_t m;
    sigfillset(&m); sigdelset(&m, SIGXCPU);   // SIGXCPU is blocked in the handler (sa_mask): only sigsuspend takes it
    while (atomic_load(&resumed_count) < mine) sigsuspend(&m);
    errno = e;
}

static void on_resume(int32_t sig) { (void)sig; }

static void* collector(void* a) {
    (void)a;
    while (!atomic_load(&stopping)) {
        const int32_t t = atomic_load(&target);
        if (t != 0) {
            while (sem_trywait(&acked) == 0) {}
            const uint32_t round = atomic_fetch_add(&stop_count, 1) + 1;
            if (syscall(SYS_tgkill, getpid(), t, SIGPWR) == 0) {
                struct timespec d;
                clock_gettime(CLOCK_REALTIME, &d);
                d.tv_nsec += 200000000; if (d.tv_nsec >= 1000000000) { d.tv_nsec -= 1000000000; d.tv_sec++; }
                if (sem_timedwait(&acked, &d) == 0) atomic_fetch_add(&rounds, 1); else atomic_fetch_add(&missed, 1);
                usleep(100);   // the world stays stopped a moment (marking)
                atomic_store(&resumed_count, round);
                syscall(SYS_tgkill, getpid(), t, SIGXCPU);
            } else {
                atomic_store(&resumed_count, round);
            }
        }
        usleep(2000);
    }
    return NULL;
}

static void* busy(void* a) {
    volatile double x = 1.0;
    (void)a;
    while (!atomic_load(&stopping)) for (uint32_t i = 0; i < 100000u; i++) x = x * 1.0000001 + 1e-9;
    return NULL;
}

static pthread_t load_threads[64];
static uint32_t load_count;

static bool load_start(const char* load) {
    atomic_store(&stopping, false); load_count = 0;
    if (strcmp(load, "gc") == 0) {
        static bool installed;
        if (!installed) {
            struct sigaction s, r;
            memset(&s, 0, sizeof s); memset(&r, 0, sizeof r);
            s.sa_handler = (void (*)(int))on_suspend; s.sa_flags = SA_RESTART; sigfillset(&s.sa_mask);
            r.sa_handler = (void (*)(int))on_resume; r.sa_flags = SA_RESTART; sigemptyset(&r.sa_mask);
            if (sigaction(SIGPWR, &s, NULL) != 0 || sigaction(SIGXCPU, &r, NULL) != 0) return false;
            sem_init(&acked, 0, 0);
            installed = true;
        }
        return pthread_create(&load_threads[load_count++], NULL, collector, NULL) == 0;
    }
    if (strcmp(load, "cpu") == 0) {
        const int64_t n = sysconf(_SC_NPROCESSORS_ONLN);
        for (int64_t i = 0; i < n && load_count < 64u; i++)
            if (pthread_create(&load_threads[load_count++], NULL, busy, NULL) != 0) return false;
        return true;
    }
    return strcmp(load, "none") == 0;
}

static void load_stop(void) {
    atomic_store(&stopping, true);
    for (uint32_t i = 0; i < load_count; i++) pthread_join(load_threads[i], NULL);
    load_count = 0;
}

// --- ways of output
static aaudio_data_callback_result_t on_data(AAudioStream* s, void* u, void* data, int32_t n) {
    (void)s; (void)u;
    atomic_store(&target, my_tid());
    sine_f(data, (uint32_t)n);
    moved((uint32_t)n);
    return AAUDIO_CALLBACK_RESULT_CONTINUE;
}

static _Atomic int32_t stream_error;
static void on_error(AAudioStream* s, void* u, aaudio_result_t e) { (void)s; (void)u; atomic_store(&stream_error, e); }

static AAudioStream* aaudio_open(bool callback) {
    AAudioStreamBuilder* b = NULL;
    AAudioStream* s = NULL;
    if (AAudio_createStreamBuilder(&b) != AAUDIO_OK) return NULL;
    AAudioStreamBuilder_setDirection(b, AAUDIO_DIRECTION_OUTPUT);
    AAudioStreamBuilder_setFormat(b, callback ? AAUDIO_FORMAT_PCM_FLOAT : AAUDIO_FORMAT_PCM_I16);
    AAudioStreamBuilder_setChannelCount(b, 2);
    AAudioStreamBuilder_setSampleRate(b, RATE);
    AAudioStreamBuilder_setUsage(b, AAUDIO_USAGE_GAME);
    AAudioStreamBuilder_setErrorCallback(b, on_error, NULL);
    if (callback) AAudioStreamBuilder_setDataCallback(b, on_data, NULL);
    const aaudio_result_t r = AAudioStreamBuilder_openStream(b, &s);
    AAudioStreamBuilder_delete(b);
    return r == AAUDIO_OK ? s : NULL;
}

static _Atomic uint32_t errors;   // failed calls of the way of output

static void run_callback(uint32_t seconds) {
    AAudioStream* s = aaudio_open(true);
    if (s == NULL || AAudioStream_requestStart(s) != AAUDIO_OK) { errors++; if (s) AAudioStream_close(s); return; }
    usleep(seconds * 1000000u);
    if (AAudioStream_requestStop(s) != AAUDIO_OK) errors++;
    AAudioStream_close(s);
}

static void run_write(uint32_t seconds) {
    AAudioStream* s = aaudio_open(false);
    if (s == NULL || AAudioStream_requestStart(s) != AAUDIO_OK) { errors++; if (s) AAudioStream_close(s); return; }
    atomic_store(&target, my_tid());
    int16_t buf[BURST * 2];
    const uint64_t total = (uint64_t)seconds * RATE;
    while (atomic_load(&frames) < total && errors < 10u) {
        sine_s(buf, BURST);
        const aaudio_result_t r = AAudioStream_write(s, buf, BURST, 500000000);   // at most 500 ms
        if (r < 0) errors++;
        else moved((uint32_t)r);
    }
    atomic_store(&target, 0);
    if (AAudioStream_requestStop(s) != AAUDIO_OK) errors++;
    AAudioStream_close(s);
}

static int16_t sl_buf[2][BURST * 2];
static uint32_t sl_next;
static void on_queue(SLAndroidSimpleBufferQueueItf q, void* u) {
    (void)u;
    atomic_store(&target, my_tid());
    moved(BURST);
    sine_s(sl_buf[sl_next], BURST);
    if ((*q)->Enqueue(q, sl_buf[sl_next], sizeof sl_buf[0]) != SL_RESULT_SUCCESS) errors++;
    sl_next ^= 1u;
}

static void run_opensl(uint32_t seconds) {
    SLObjectItf engine = NULL, mix = NULL, player = NULL;
    SLEngineItf e; SLPlayItf play; SLAndroidSimpleBufferQueueItf q;
    SLDataLocator_AndroidSimpleBufferQueue loc = {SL_DATALOCATOR_ANDROIDSIMPLEBUFFERQUEUE, 2};
    SLDataFormat_PCM pcm = {SL_DATAFORMAT_PCM, 2, SL_SAMPLINGRATE_48, SL_PCMSAMPLEFORMAT_FIXED_16, SL_PCMSAMPLEFORMAT_FIXED_16,
                            SL_SPEAKER_FRONT_LEFT | SL_SPEAKER_FRONT_RIGHT, SL_BYTEORDER_LITTLEENDIAN};
    SLDataSource src = {&loc, &pcm};
    const SLInterfaceID ids[1] = {SL_IID_ANDROIDSIMPLEBUFFERQUEUE};
    const SLboolean req[1] = {SL_BOOLEAN_TRUE};
    if (slCreateEngine(&engine, 0, NULL, 0, NULL, NULL) != SL_RESULT_SUCCESS || (*engine)->Realize(engine, SL_BOOLEAN_FALSE) != SL_RESULT_SUCCESS
        || (*engine)->GetInterface(engine, SL_IID_ENGINE, &e) != SL_RESULT_SUCCESS
        || (*e)->CreateOutputMix(e, &mix, 0, NULL, NULL) != SL_RESULT_SUCCESS || (*mix)->Realize(mix, SL_BOOLEAN_FALSE) != SL_RESULT_SUCCESS) { errors++; goto end; }
    SLDataLocator_OutputMix out = {SL_DATALOCATOR_OUTPUTMIX, mix};
    SLDataSink sink = {&out, NULL};
    if ((*e)->CreateAudioPlayer(e, &player, &src, &sink, 1, ids, req) != SL_RESULT_SUCCESS || (*player)->Realize(player, SL_BOOLEAN_FALSE) != SL_RESULT_SUCCESS
        || (*player)->GetInterface(player, SL_IID_PLAY, &play) != SL_RESULT_SUCCESS
        || (*player)->GetInterface(player, SL_IID_ANDROIDSIMPLEBUFFERQUEUE, &q) != SL_RESULT_SUCCESS
        || (*q)->RegisterCallback(q, on_queue, NULL) != SL_RESULT_SUCCESS) { errors++; goto end; }
    sl_next = 0;
    for (uint32_t i = 0; i < 2u; i++) { sine_s(sl_buf[i], BURST); if ((*q)->Enqueue(q, sl_buf[i], sizeof sl_buf[0]) != SL_RESULT_SUCCESS) errors++; }
    if ((*play)->SetPlayState(play, SL_PLAYSTATE_PLAYING) != SL_RESULT_SUCCESS) { errors++; goto end; }
    usleep(seconds * 1000000u);
    (*play)->SetPlayState(play, SL_PLAYSTATE_STOPPED);
end:
    if (player) (*player)->Destroy(player);
    if (mix) (*mix)->Destroy(mix);
    if (engine) (*engine)->Destroy(engine);
}

// --- JNI
static void reset(void) {
    atomic_store(&target, 0); atomic_store(&frames, 0); atomic_store(&calls, 0); atomic_store(&last_ns, 0); atomic_store(&max_gap_ns, 0);
    atomic_store(&rounds, 0); atomic_store(&missed, 0); atomic_store(&stream_error, 0); atomic_store(&errors, 0); phase = 0.0;
}

static jstring report(JNIEnv* env, uint32_t seconds, uint64_t t0) {
    char out[256];
    const uint64_t expected = (uint64_t)seconds * RATE, f = atomic_load(&frames), ms = (now_ns() - t0) / 1000000u;
    // the longest pause, the one after the last step up to now too (no step at all: the whole case)
    const uint64_t l = atomic_load(&last_ns), tail = now_ns() - (l != 0 ? l : t0);
    const uint64_t gap = (tail > atomic_load(&max_gap_ns) ? tail : atomic_load(&max_gap_ns)) / 1000000u;
    const bool good = atomic_load(&errors) == 0 && atomic_load(&stream_error) == 0 && f * 10u >= expected * 9u && gap < 500u;
    snprintf(out, sizeof out, "%s frames %llu of %llu in %llu ms, steps %llu, longest pause %llu ms, errors %u, stream error %d, suspended %u (unacknowledged %u)",
             good ? "ok" : "FAIL", (unsigned long long)f, (unsigned long long)expected, (unsigned long long)ms,
             (unsigned long long)atomic_load(&calls), (unsigned long long)gap, (uint32_t)atomic_load(&errors), (int32_t)atomic_load(&stream_error),
             (uint32_t)atomic_load(&rounds), (uint32_t)atomic_load(&missed));
    return (*env)->NewStringUTF(env, out);
}

JNIEXPORT jstring JNICALL Java_io_github_jimbambuli_ahl_audtest_Main_abi(JNIEnv* env, jclass c) {
    (void)c;
#if defined(__aarch64__)
    return (*env)->NewStringUTF(env, "arm64");
#else
    return (*env)->NewStringUTF(env, "x86_64");
#endif
}

// run(WAY, LOAD, SECONDS): the case for the native ways (callback, write, opensl)
JNIEXPORT jstring JNICALL Java_io_github_jimbambuli_ahl_audtest_Main_run(JNIEnv* env, jclass c, jstring way, jstring load, jint seconds) {
    (void)c;
    const char* w = (*env)->GetStringUTFChars(env, way, NULL);
    const char* l = (*env)->GetStringUTFChars(env, load, NULL);
    const uint32_t sec = (uint32_t)seconds;
    jstring r;
    reset();
    if (!load_start(l)) { load_stop(); r = (*env)->NewStringUTF(env, "FAIL the load did not start"); goto end; }
    const uint64_t t0 = now_ns();
    if (strcmp(w, "callback") == 0) run_callback(sec);
    else if (strcmp(w, "write") == 0) run_write(sec);
    else if (strcmp(w, "opensl") == 0) run_opensl(sec);
    else errors++;
    atomic_store(&target, 0);
    load_stop();
    r = report(env, sec, t0);
end:
    (*env)->ReleaseStringUTFChars(env, way, w);
    (*env)->ReleaseStringUTFChars(env, load, l);
    return r;
}

// for the Java way (track): the load on the writing thread TID, the frames it wrote counted here
JNIEXPORT jboolean JNICALL Java_io_github_jimbambuli_ahl_audtest_Main_loadOn(JNIEnv* env, jclass c, jstring load, jint tid) {
    (void)c;
    const char* l = (*env)->GetStringUTFChars(env, load, NULL);
    reset();
    const bool ok = load_start(l);
    atomic_store(&target, (int32_t)tid);
    (*env)->ReleaseStringUTFChars(env, load, l);
    return ok ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT void JNICALL Java_io_github_jimbambuli_ahl_audtest_Main_wrote(JNIEnv* env, jclass c, jint n) {
    (void)env; (void)c;
    if (n < 0) errors++; else moved((uint32_t)n);
}

JNIEXPORT jstring JNICALL Java_io_github_jimbambuli_ahl_audtest_Main_loadOff(JNIEnv* env, jclass c, jint seconds, jlong elapsedMs) {
    (void)c;
    atomic_store(&target, 0);
    load_stop();
    return report(env, (uint32_t)seconds, now_ns() - (uint64_t)elapsedMs * 1000000u);
}

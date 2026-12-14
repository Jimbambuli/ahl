// libnbtest: what native code of an app does besides computing, built as x86_64 and as arm64 code (which runs translated,
// through the device's native bridge); every check returns "ok ..." with values that are the same for both, or "FAIL what".
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <jni.h>
#include <libgen.h>
#include <pthread.h>
#include <setjmp.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <poll.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <unistd.h>

#include "reach.h"

#define FAIL(...) do { snprintf(out, sizeof out, "FAIL " __VA_ARGS__); goto end; } while (0)
static JavaVM* vm;

// a direct system call: the instruction itself, no libc in between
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

static jstring abi(JNIEnv* env, jclass c) {
#if defined(__aarch64__)
    return (*env)->NewStringUTF(env, "arm64");
#else
    return (*env)->NewStringUTF(env, "x86_64");
#endif
}

// JNI from native code into Java, on this thread and on a native thread that attaches itself
static void* attached(void* arg) {
    JNIEnv* env;
    intptr_t r = -1;
    if ((*vm)->AttachCurrentThread(vm, &env, NULL) != JNI_OK) return (void*)r;
    jclass k = (*env)->GetObjectClass(env, (jobject)arg);
    jmethodID twice = (*env)->GetMethodID(env, k, "twice", "(I)I");
    r = (*env)->CallIntMethod(env, (jobject)arg, twice, 50);
    (*vm)->DetachCurrentThread(vm);
    return (void*)r;
}

static jstring jni(JNIEnv* env, jclass c, jobject self) {
    static char out[256];
    jmethodID twice = (*env)->GetMethodID(env, c, "twice", "(I)I");
    jmethodID upper = (*env)->GetStaticMethodID(env, c, "upper", "(Ljava/lang/String;)Ljava/lang/String;");
    jmethodID fail = (*env)->GetStaticMethodID(env, c, "fail", "()V");
    jmethodID sum = (*env)->GetStaticMethodID(env, c, "sum", "(IJFDBCSZJD)D");
    if (!twice || !upper || !fail || !sum) FAIL("method ids");
    jint t = (*env)->CallIntMethod(env, self, twice, 21);
    jstring u = (*env)->CallStaticObjectMethod(env, c, upper, (*env)->NewStringUTF(env, "bridge"));
    const char* us = (*env)->GetStringUTFChars(env, u, NULL);
    char ub[16];
    snprintf(ub, sizeof ub, "%s", us);
    (*env)->ReleaseStringUTFChars(env, u, us);
    (*env)->CallStaticVoidMethod(env, c, fail);
    jthrowable ex = (*env)->ExceptionOccurred(env);
    (*env)->ExceptionClear(env);
    if (!ex) FAIL("no exception");
    jdouble s = (*env)->CallStaticDoubleMethod(env, c, sum, (jint)1, (jlong)2 << 40, (jdouble)3.5f, (jdouble)4.25, (jint)-5, (jint)'A', (jint)-7, (jint)JNI_TRUE, (jlong)-9, (jdouble)10.125);
    jvalue a[10] = {{.i = 1}, {.j = (jlong)2 << 40}, {.f = 3.5f}, {.d = 4.25}, {.b = -5}, {.c = 'A'}, {.s = -7}, {.z = JNI_TRUE}, {.j = -9}, {.d = 10.125}};
    jdouble sa = (*env)->CallStaticDoubleMethodA(env, c, sum, a);
    jintArray arr = (*env)->NewIntArray(env, 100);
    jint v[100], total = 0;
    for (jint i = 0; i < 100; i++) v[i] = i + 1;
    (*env)->SetIntArrayRegion(env, arr, 0, 100, v);
    jint* p = (*env)->GetIntArrayElements(env, arr, NULL);
    for (jint i = 0; i < 100; i++) total += p[i];
    (*env)->ReleaseIntArrayElements(env, arr, p, JNI_ABORT);
    jobject g = (*env)->NewGlobalRef(env, self);
    pthread_t th;
    void* tr = NULL;
    if (pthread_create(&th, NULL, attached, g) != 0 || pthread_join(th, &tr) != 0) FAIL("native thread");
    (*env)->DeleteGlobalRef(env, g);
    snprintf(out, sizeof out, "ok twice %d upper %s exception %d sum %.3f sumA %.3f array %d attached %ld", t, ub,
             (*env)->IsInstanceOf(env, ex, (*env)->FindClass(env, "java/lang/IllegalStateException")), s, sa, total, (long)(intptr_t)tr);
end:
    return (*env)->NewStringUTF(env, out);
}

// more arguments than the registers of either architecture hold: integers and floating point, on the stack too
static jdouble mixed(JNIEnv* env, jclass cl, jint a, jlong b, jfloat c, jdouble d, jbyte e, jchar f, jshort g, jboolean h, jlong i, jdouble j,
                     jint k, jint l, jint m, jfloat n, jfloat o, jfloat p, jfloat q, jfloat r, jfloat s, jdouble t) {
    return a + b + c + d + e + f + g + (h ? 1 : 0) + i + j + k + l + m + n + o + p + q + r + s + t;
}

// thread-local storage: the library's own (ELF TLS), pthread keys with a destructor, bionic's per-thread buffers
static __thread int32_t tv = 7;
static pthread_key_t key;
static volatile int32_t destroyed;
static void destroy(void* p) { destroyed += (int32_t)(intptr_t)p; }
static void make_key(void) { pthread_key_create(&key, destroy); }
static void* tls_thread(void* arg) {
    int32_t* seen = arg;
    *seen = tv;   // the initial value, not the creating thread's
    tv = 99;
    pthread_setspecific(key, (void*)(intptr_t)5);
    errno = ERANGE;
    return (void*)(intptr_t)(pthread_getspecific(key) == (void*)(intptr_t)5);
}
static jstring tls(JNIEnv* env, jclass c) {
    static char out[256];
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    char p1[] = "/data/app/x/c.txt", p2[] = "/data/app/x/c.txt";
    tv = 11; destroyed = 0; errno = ENOENT;
    if (pthread_once(&once, make_key) != 0) FAIL("key");
    pthread_setspecific(key, NULL);
    int32_t seen = 0;
    pthread_t th;
    void* r = NULL;
    if (pthread_create(&th, NULL, tls_thread, &seen) != 0 || pthread_join(th, &r) != 0) FAIL("thread");
    int32_t e = errno;
    snprintf(out, sizeof out, "ok own %d other %d key %d destroyed %d errno %d base %s dir %s strerror %s signal %s", tv, seen, r != NULL && pthread_getspecific(key) == NULL,
             destroyed, e, basename(p1), dirname(p2), strerror(ENOENT), strsignal(SIGSEGV));
end:
    return (*env)->NewStringUTF(env, out);
}

// signals (not SIGUSR1: ART blocks it in every thread, its signal catcher waits for it): a handler with its information, one sent to another thread, a blocked one, a timer's, a fault recovered
// from on an alternate stack
static volatile int32_t got, got_tid, on_alt;
static volatile uintptr_t fault_addr;
static sigjmp_buf jb;
static char alt[65536];
static void on_usr(int s, siginfo_t* i, void* u) { got = i->si_signo; got_tid = gettid(); }
static void on_alrm(int s) { got = s; }
static void on_segv(int s, siginfo_t* i, void* u) {
    char here;
    on_alt = &here >= alt && &here < alt + sizeof alt;
    fault_addr = (uintptr_t)i->si_addr;
    siglongjmp(jb, 1);
}
static void* sig_thread(void* arg) {
    int32_t* tid = arg;
    *tid = gettid();
    for (int32_t i = 0; i < 2000 && got != SIGUSR2; i++) usleep(1000);
    return NULL;
}
static jstring signals(JNIEnv* env, jclass c) {
    static char out[256];
    struct sigaction sa = {.sa_sigaction = on_usr, .sa_flags = SA_SIGINFO}, old1, old2, olda, olds;
    sigemptyset(&sa.sa_mask);
    if (sigaction(SIGUSR2, &sa, &old1) != 0 || sigaction(SIGWINCH, &sa, &old2) != 0) FAIL("sigaction");
    got = 0; got_tid = 0;
    raise(SIGUSR2);
    int32_t self = got == SIGUSR2 && got_tid == gettid();
    got = 0;
    int32_t tid = 0;
    pthread_t th;
    if (pthread_create(&th, NULL, sig_thread, &tid) != 0) FAIL("thread");
    for (int32_t i = 0; i < 2000 && tid == 0; i++) usleep(1000);
    pthread_kill(th, SIGUSR2);
    pthread_join(th, NULL);
    int32_t other = got == SIGUSR2 && got_tid == tid && tid != gettid();
    sigset_t set, pend, prev;
    sigemptyset(&set); sigaddset(&set, SIGWINCH);
    got = 0;
    pthread_sigmask(SIG_BLOCK, &set, &prev);
    raise(SIGWINCH);
    sigpending(&pend);
    int32_t blocked = got == 0 && sigismember(&pend, SIGWINCH);
    pthread_sigmask(SIG_SETMASK, &prev, NULL);
    blocked = blocked && got == SIGWINCH;
    struct sigaction al = {.sa_handler = on_alrm};
    sigemptyset(&al.sa_mask);
    sigaction(SIGALRM, &al, &olda);
    got = 0;
    struct itimerval it = {.it_value = {.tv_usec = 20000}};
    setitimer(ITIMER_REAL, &it, NULL);
    for (int32_t i = 0; i < 2000 && got != SIGALRM; i++) usleep(1000);
    int32_t timer = got == SIGALRM;
    sigaction(SIGALRM, &olda, NULL);
    stack_t ss = {.ss_sp = alt, .ss_size = sizeof alt}, oss;
    struct sigaction sg = {.sa_sigaction = on_segv, .sa_flags = SA_SIGINFO | SA_ONSTACK};
    sigemptyset(&sg.sa_mask);
    if (sigaltstack(&ss, &oss) != 0 || sigaction(SIGSEGV, &sg, &olds) != 0) FAIL("fault handler");
    on_alt = 0; fault_addr = 1;
    int32_t recovered = 0;
    if (sigsetjmp(jb, 1) == 0) { *(volatile int32_t*)(uintptr_t)0x40 = 1; } else recovered = 1;
    sigaction(SIGSEGV, &olds, NULL);
    sigaltstack(&oss, NULL);
    sigaction(SIGUSR2, &old1, NULL); sigaction(SIGWINCH, &old2, NULL);
    snprintf(out, sizeof out, "ok self %d other %d blocked %d timer %d fault recovered %d at 0x%lx on the alternate stack %d", self, other, blocked, timer, recovered,
             (unsigned long)fault_addr, on_alt);
end:
    return (*env)->NewStringUTF(env, out);
}

// direct system calls: the kernel's answers are the same as libc's, an error is the kernel's (a call the kernel does not
// have is not among them: the seccomp filter of apps ends the process for every number it does not list, see forbidden)
static jstring syscalls(JNIEnv* env, jclass c) {
    static char out[256];
    int32_t fds[2];
    char buf[8] = {0};
    int64_t pid = sys(SYS_getpid, 0, 0, 0, 0, 0, 0), tid = sys(SYS_gettid, 0, 0, 0, 0, 0, 0);
    if (sys(SYS_pipe2, (int64_t)(intptr_t)fds, O_CLOEXEC, 0, 0, 0, 0) != 0) FAIL("pipe2");
    int64_t w = sys(SYS_write, fds[1], (int64_t)(intptr_t)"bridge", 6, 0, 0, 0), r = sys(SYS_read, fds[0], (int64_t)(intptr_t)buf, 7, 0, 0, 0);
    sys(SYS_close, fds[0], 0, 0, 0, 0, 0); sys(SYS_close, fds[1], 0, 0, 0, 0, 0);
    int64_t fd = sys(SYS_openat, AT_FDCWD, (int64_t)(intptr_t)"/proc/self/status", O_RDONLY | O_CLOEXEC, 0, 0, 0);
    if (fd >= 0) sys(SYS_close, fd, 0, 0, 0, 0, 0);
    int64_t m = sys(SYS_mmap, 0, 65536, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    int32_t mapped = m > 0 && (*(volatile int32_t*)(intptr_t)m = 5) == 5 && sys(SYS_munmap, m, 65536, 0, 0, 0, 0) == 0;
    snprintf(out, sizeof out, "ok pid %d tid %d pipe %ld %ld %s status %d mmap %d bad fd %ld", pid == getpid(), tid == gettid(),
             (long)w, (long)r, buf, fd >= 0, mapped, (long)sys(SYS_close, 1000000, 0, 0, 0, 0, 0));
end:
    return (*env)->NewStringUTF(env, out);
}

// code written at run time, run, changed and run again (a JIT compiler's steps: map writable, write, make executable,
// and on arm64 tell the processor, as the compiler's __clear_cache does: the library links no compiler runtime)
static void written(uint8_t* from, uint8_t* to) {
#if defined(__aarch64__)
    uint64_t ctr;
    __asm__("mrs %0, ctr_el0" : "=r"(ctr));
    const uintptr_t d = (uintptr_t)4 << ((ctr >> 16) & 15), i = (uintptr_t)4 << (ctr & 15);
    for (uintptr_t a = (uintptr_t)from & ~(d - 1); a < (uintptr_t)to; a += d) __asm__ volatile("dc cvau, %0" : : "r"(a));
    __asm__ volatile("dsb ish");
    for (uintptr_t a = (uintptr_t)from & ~(i - 1); a < (uintptr_t)to; a += i) __asm__ volatile("ic ivau, %0" : : "r"(a));
    __asm__ volatile("dsb ish\n isb");
#endif
}
static jstring code(JNIEnv* env, jclass c) {
    static char out[256];
#if defined(__aarch64__)
    uint32_t f42[] = {0x52800540 /* mov w0, #42 */, 0xd65f03c0 /* ret */}, f43[] = {0x52800560 /* mov w0, #43 */, 0xd65f03c0};
#else
    uint8_t f42[] = {0xb8, 42, 0, 0, 0, 0xc3 /* mov eax, 42; ret */}, f43[] = {0xb8, 43, 0, 0, 0, 0xc3};
#endif
    void* m = mmap(NULL, 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (m == MAP_FAILED) FAIL("mmap %d", errno);
    memcpy(m, f42, sizeof f42);
    if (mprotect(m, 4096, PROT_READ | PROT_EXEC) != 0) FAIL("mprotect exec %d", errno);
    written(m, (uint8_t*)m + sizeof f42);
    int32_t a = ((int32_t (*)(void))m)();
    if (mprotect(m, 4096, PROT_READ | PROT_WRITE) != 0) FAIL("mprotect write %d", errno);
    memcpy(m, f43, sizeof f43);
    if (mprotect(m, 4096, PROT_READ | PROT_EXEC) != 0) FAIL("mprotect exec again %d", errno);
    written(m, (uint8_t*)m + sizeof f43);
    int32_t b = ((int32_t (*)(void))m)();
    munmap(m, 4096);
    snprintf(out, sizeof out, "ok first %d changed %d", a, b);
end:
    return (*env)->NewStringUTF(env, out);
}

// A program run by this process. run: fork and execve(path, {arg0, "one", "two"}) with NB_MARK in its environment; what it
// wrote (text: its output and error output), its exit status, and execve's errno if it failed (0 otherwise).
extern char** environ;
static int32_t run(const char* path, const char* arg0, char* text, size_t size, int32_t* status) {
    int out[2], err[2];
    int32_t failed = 0;
    size_t got = 0;
    text[0] = '\0';
    *status = -1;
    if (pipe2(out, O_CLOEXEC) != 0 || pipe2(err, O_CLOEXEC) != 0) return errno;
    setenv("NB_MARK", "set", 1);
    const pid_t pid = fork();
    if (pid == 0) {
        char* const argv[] = {(char*)arg0, "one", "two", NULL};
        dup2(out[1], 1);
        dup2(out[1], 2);   // what a failed start says (the linker, the bridge's program runner)
        execve(path, argv, environ);
        failed = errno;
        if (write(err[1], &failed, sizeof failed) < 0) _exit(126);
        _exit(127);
    }
    close(out[1]);
    close(err[1]);
    struct pollfd p = {.fd = out[0], .events = POLLIN};
    while (pid > 0 && got + 1 < size && poll(&p, 1, 20000) > 0) {
        const ssize_t n = read(out[0], text + got, size - 1 - got);
        if (n <= 0) break;
        got += (size_t)n;
    }
    text[got] = '\0';
    if (pid > 0 && read(err[0], &failed, sizeof failed) < 0) failed = errno;
    close(out[0]);
    close(err[0]);
    if (pid < 0) return errno;
    int st = 0;
    if (waitpid(pid, &st, 0) == pid && WIFEXITED(st)) *status = WEXITSTATUS(st);
    return failed;
}
// a file of the app's own: the program's head (BYTES of it; 0: all), with MACHINE as its ELF machine if not 0
static int32_t put(const char* from, const char* to, size_t bytes, uint16_t machine, mode_t mode) {
    uint8_t buf[4096];
    const int32_t in = open(from, O_RDONLY | O_CLOEXEC), o = open(to, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
    int32_t rc = in >= 0 && o >= 0 ? 0 : -1;
    size_t done = 0;
    for (ssize_t n; rc == 0 && (n = read(in, buf, sizeof buf)) > 0; done += (size_t)n) {
        if (done == 0 && machine != 0 && n >= 20) memcpy(buf + 18, &machine, 2);   // e_machine
        if (bytes != 0 && done + (size_t)n > bytes) n = (ssize_t)(bytes - done);
        if (n == 0) break;
        if (write(o, buf, (size_t)n) != n) rc = -1;
    }
    if (o >= 0 && fchmod(o, mode) != 0) rc = -1;
    if (in >= 0) close(in);
    if (o >= 0) close(o);
    return rc;
}
static char exec_ids[96] = "none";
static char exec_reach[160] = "none";   // line 3 of what the program wrote: what it reaches (reach.h)
// The program of the native library directory run with execve (line 1 of what it writes, its exit status 7); refused as
// the kernel refuses them: a copy without the right to execute it (EACCES) and an ELF file of a machine nobody runs (ENOEXEC)
static jstring exec(JNIEnv* env, jclass c, jstring jlib, jstring jfiles) {
    char out[512], prog[512], copy[512], text[256];
    const char* lib = (*env)->GetStringUTFChars(env, jlib, NULL);
    const char* files = (*env)->GetStringUTFChars(env, jfiles, NULL);
    int32_t status;
    snprintf(prog, sizeof prog, "%s/libnbexec.so", lib);
    int32_t e = run(prog, "nbexec", text, sizeof text, &status);
    char* line2 = strchr(text, '\n');
    if (e != 0 || line2 == NULL) FAIL("execve %s: errno %d status %d text %s", prog, e, status, text);
    *line2++ = '\0';
    char* line3 = strchr(line2, '\n');
    if (line3 != NULL) *line3++ = '\0';
    if (line3 != NULL && strncmp(line3, "reach ", 6) == 0) snprintf(exec_reach, sizeof exec_reach, "%.*s", (int)strcspn(line3 + 6, "\n"), line3 + 6);
    snprintf(exec_ids, sizeof exec_ids, "%s", line2);
    snprintf(copy, sizeof copy, "%s/nbexec-noexec", files);
    if (put(prog, copy, 0, 0, 0600) != 0) FAIL("copy %s: %s", copy, strerror(errno));
    int32_t st2, st3;
    char none[16];
    const int32_t noexec = run(copy, "nbexec", none, sizeof none, &st2);
    snprintf(copy, sizeof copy, "%s/nbexec-machine", files);
    if (put(prog, copy, 4096, 0xfffe, 0700) != 0) FAIL("copy %s: %s", copy, strerror(errno));
    const int32_t machine = run(copy, "nbexec", none, sizeof none, &st3);
    if (status != 7 || noexec != EACCES || machine != ENOEXEC) FAIL("status %d, not executable: errno %d, unknown machine: errno %d (%s)", status, noexec, machine, text);
    snprintf(out, sizeof out, "ok %s status %d, not executable EACCES, unknown machine ENOEXEC", text, status);
end:
    (*env)->ReleaseStringUTFChars(env, jlib, lib);
    (*env)->ReleaseStringUTFChars(env, jfiles, files);
    return (*env)->NewStringUTF(env, out);
}

// The ids as libc reports them (the Android uid, where the kernel has another: a sandbox that maps no uid), the uid as a
// direct system call answers (x86_64 code: the kernel; arm64 code: the translator, which asks the host's libc), and the
// ids of the program exec ran
static jstring ids(JNIEnv* env, jclass c) {
    char out[256];
    snprintf(out, sizeof out, "libc %u %u %u %u call %ld exec %s", (uint32_t)getuid(), (uint32_t)geteuid(), (uint32_t)getgid(), (uint32_t)getegid(),
             (long)sys(SYS_getuid, 0, 0, 0, 0, 0, 0), exec_ids);
    return (*env)->NewStringUTF(env, out);
}

// What the app reaches (reach.h) and what the program exec ran reaches: "same ..." where they are the same
static jstring reached(JNIEnv* env, jclass c) {
    char own[160], out[400];
    reach(own, sizeof own);
    if (strcmp(own, exec_reach) == 0) snprintf(out, sizeof out, "same %s", own);
    else snprintf(out, sizeof out, "FAIL app %s program %s", own, exec_reach);
    return (*env)->NewStringUTF(env, out);
}

// swapoff: not on the list of AOSP's seccomp filter of apps (bionic/libc/SECCOMP_*.TXT); the kernel ends the process
static jlong forbidden(JNIEnv* env, jclass c) { return sys(SYS_swapoff, (int64_t)(intptr_t)"/nonexistent", 0, 0, 0, 0, 0); }

JNIEXPORT jint JNI_OnLoad(JavaVM* v, void* reserved) {
    JNIEnv* env;
    vm = v;
    if ((*v)->GetEnv(v, (void**)&env, JNI_VERSION_1_6) != JNI_OK) return JNI_ERR;
    jclass k = (*env)->FindClass(env, "io/github/jimbambuli/ahl/nbtest/Main");
    static const JNINativeMethod m[] = {
        {"abi", "()Ljava/lang/String;", (void*)abi}, {"jni", "(Lio/github/jimbambuli/ahl/nbtest/Main;)Ljava/lang/String;", (void*)jni},
        {"mixed", "(IJFDBCSZJDIIIFFFFFFD)D", (void*)mixed}, {"tls", "()Ljava/lang/String;", (void*)tls}, {"signals", "()Ljava/lang/String;", (void*)signals},
        {"syscalls", "()Ljava/lang/String;", (void*)syscalls}, {"code", "()Ljava/lang/String;", (void*)code}, {"ids", "()Ljava/lang/String;", (void*)ids}, {"reach", "()Ljava/lang/String;", (void*)reached}, {"exec", "(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;", (void*)exec}, {"forbidden", "()J", (void*)forbidden}};
    if (!k || (*env)->RegisterNatives(env, k, m, sizeof m / sizeof m[0])) return JNI_ERR;
    return JNI_VERSION_1_6;
}

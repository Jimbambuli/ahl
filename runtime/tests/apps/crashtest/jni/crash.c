// Native crashes of an app (libcrash.so): with the platform's handler alone, and with a handler of the app's in front of it.
#include <jni.h>
#include <signal.h>
#include <stdint.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

static struct sigaction before;

// as Unity: the platform's handler is called from the app's
static void chain(int sig, siginfo_t* i, void* uc) { before.sa_sigaction(sig, i, uc); }
// as Breakpad and Crashpad: the platform's handler is put back, the instruction faults again
static void restore(int sig, siginfo_t* i, void* uc) { (void)i; (void)uc; sigaction(sig, &before, NULL); }

JNIEXPORT void JNICALL Java_io_github_jimbambuli_ahl_crash_Main_handler(JNIEnv* e, jclass c, jboolean chained) {
    (void)e; (void)c;
    struct sigaction a;
    memset(&a, 0, sizeof(a));
    a.sa_sigaction = chained ? chain : restore;
    a.sa_flags = SA_SIGINFO | SA_ONSTACK;
    sigaction(SIGSEGV, &a, &before);
}

__attribute__((noinline)) JNIEXPORT void JNICALL Java_io_github_jimbambuli_ahl_crash_Main_fault(JNIEnv* e, jclass c) {
    (void)e; (void)c;
    *(volatile int32_t*)(uintptr_t)0x10 = 1;
}

// A crash report in another process' name: the pid in the request, pid and uid in the tombstone. "sent" where it was taken
JNIEXPORT jstring JNICALL Java_io_github_jimbambuli_ahl_crash_Main_forge(JNIEnv* e, jclass c, jint pid, jint uid) {
    (void)c;
    struct sockaddr_un a = {.sun_family = AF_UNIX, .sun_path = "/dev/socket/tombstoned_crash"};
    const int32_t s = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0);
    if (connect(s, (struct sockaddr*)&a, sizeof(a)) != 0) return (*e)->NewStringUTF(e, "no connection");
    uint8_t p[12] = {0, 0, 0, 0, 4};
    memcpy(p + 8, &pid, sizeof(pid));
    int32_t fds[2] = {-1, -1};
    uint8_t in[12];
    union { struct cmsghdr h; char b[CMSG_SPACE(sizeof(fds))]; } u;
    struct iovec v = {in, sizeof(in)};
    struct msghdr m = {.msg_iov = &v, .msg_iovlen = 1, .msg_control = &u, .msg_controllen = sizeof(u)};
    if (write(s, p, sizeof(p)) != (ssize_t)sizeof(p) || recvmsg(s, &m, 0) != (ssize_t)sizeof(in) || CMSG_FIRSTHDR(&m) == NULL) return (*e)->NewStringUTF(e, "refused");
    memcpy(fds, CMSG_DATA(CMSG_FIRSTHDR(&m)), sizeof(fds));
    uint8_t t[32]; int32_t n = 0;
    t[n++] = 5 << 3; for (uint32_t x = (uint32_t)pid; ; x >>= 7) { t[n++] = (uint8_t)(x > 0x7f ? (x & 0x7f) | 0x80 : x); if (x <= 0x7f) break; }
    t[n++] = 7 << 3; for (uint32_t x = (uint32_t)uid; ; x >>= 7) { t[n++] = (uint8_t)(x > 0x7f ? (x & 0x7f) | 0x80 : x); if (x <= 0x7f) break; }
    const uint8_t sig[] = {10 << 3 | 2, 2, 1 << 3, 11};
    memcpy(t + n, sig, sizeof(sig)); n += (int32_t)sizeof(sig);
    write(fds[1], t, (size_t)n);
    write(fds[0], "forged\n", 7);
    uint8_t d[12] = {1};
    write(s, d, sizeof(d));
    return (*e)->NewStringUTF(e, "sent");
}

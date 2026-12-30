/* Processes held by a pidfd (ahl.Pid). The broker's end: SIGTERM (ahl.SessionEnd), and its command lock (libahl_d_lock, components/device.sh; ahl.DeviceLife): a shell command holds cmd.lock shared
 * while it runs (ahl sandbox am, flock), the broker ends only when it gets the lock exclusively. */
#include <errno.h>
#include <fcntl.h>
#include <jni.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <sys/file.h>
#include <sys/syscall.h>
#include <unistd.h>

/* the process' pidfd (close-on-exec), or -1 */
JNIEXPORT jint JNICALL Java_ahl_Pid_nOpen(JNIEnv* env, jclass c, jint pid) {
    (void)env; (void)c;
    return (jint)syscall(SYS_pidfd_open, pid, 0);
}
/* a pidfd is readable once its process has ended, a zombie too */
JNIEXPORT jboolean JNICALL Java_ahl_Pid_nRuns(JNIEnv* env, jclass c, jint fd) {
    (void)env; (void)c;
    struct pollfd p = {.fd = fd, .events = POLLIN};
    int32_t n;
    do n = poll(&p, 1, 0); while (n < 0 && errno == EINTR);
    return n == 0;
}
JNIEXPORT void JNICALL Java_ahl_Pid_nKill(JNIEnv* env, jclass c, jint fd) {
    (void)env; (void)c;
    syscall(SYS_pidfd_send_signal, fd, SIGKILL, NULL, 0);
}
JNIEXPORT void JNICALL Java_ahl_Pid_nClose(JNIEnv* env, jclass c, jint fd) {
    (void)env; (void)c;
    close(fd);
}

/* flock(LOCK_EX | LOCK_NB) on the file, which ahl has made and the world only reads: its descriptor, or -1 */
JNIEXPORT jint JNICALL Java_ahl_DeviceLife_nLock(JNIEnv* env, jclass c, jstring path) {
    (void)c;
    const char* p = (*env)->GetStringUTFChars(env, path, NULL);
    if (p == NULL) return -1;
    int32_t fd = open(p, O_RDONLY | O_CLOEXEC);
    (*env)->ReleaseStringUTFChars(env, path, p);
    if (fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) != 0) { close(fd); fd = -1; }
    return fd;
}

static int32_t term[2];

static void on_term(int s) {
    (void)s;
    const int32_t e = errno;
    (void)!write(term[1], "", 1);
    errno = e;
}

/* returns at the first SIGTERM */
JNIEXPORT void JNICALL Java_ahl_SessionEnd_nTerminated(JNIEnv* env, jclass c) {
    (void)env; (void)c;
    struct sigaction a = {.sa_handler = on_term, .sa_flags = SA_RESTART};
    char b;
    if (pipe2(term, O_CLOEXEC) != 0 || sigaction(SIGTERM, &a, NULL) != 0) for (;;) pause();
    while (read(term[0], &b, 1) < 0 && errno == EINTR) { }
}

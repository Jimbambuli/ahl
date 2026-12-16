/*
 * ahl_vaapi FD PROGRAM ARG...: the VA-API helper of AHL's Codec2 HAL (aosp/vendor/ahl/hal/codec2, protocol ahl_vaapi.h).
 * It makes the control socket pair, runs PROGRAM (the HAL's sandbox, box.sh hal) with one end at fd FD and keeps the other
 * in a child that ends with it. The child links nothing of the GPU's side: the messages are served by the codec process
 * (ahl_vaapi_codec beside this program, vaapi.c: FFmpeg, libva and the GPU's driver), which the child starts when a message
 * waits on the control socket and which ends when it had no session for a while. A message is never lost between two codec
 * processes: only a codec process reads the control socket, and it ends only between two messages; what arrives then stays
 * in the socket for the next one. A codec process that fails ends the helper, and with it the control socket: the HAL's
 * calls fail, as they do without a helper.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

#define LOG(...) fprintf(stderr, "ahl_vaapi: " __VA_ARGS__)

/* waits for a message on control and runs codec for it, again and again; returns when the HAL closed its end (0) or the
 * codec process failed (1) */
static int32_t hold(int32_t control, const char* codec) {
    char fd[12], self[12];
    snprintf(fd, sizeof fd, "%d", (int)control);
    snprintf(self, sizeof self, "%d", (int)getpid());
    for (;;) {
        struct pollfd p = {.fd = control, .events = POLLIN};
        if (poll(&p, 1, -1) < 0) { if (errno == EINTR) continue; return 1; }
        if (p.revents & ~POLLIN) return 0;   /* the HAL is gone */
        const pid_t pid = fork();
        if (pid < 0) { LOG("fork: %s\n", strerror(errno)); return 1; }
        if (pid == 0) {
            fcntl(control, F_SETFD, 0);   /* the codec process inherits it */
            execl(codec, "ahl_vaapi_codec", fd, self, (char*)NULL);
            LOG("%s: %s\n", codec, strerror(errno));
            _exit(127);
        }
        int status = 0;
        while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
        if (!WIFEXITED(status) || WEXITSTATUS(status) != 0) {
            LOG("the codec process failed (status 0x%x)\n", (unsigned)status);
            return 1;
        }
    }
}

int main(int argc, char** argv) {
    if (argc < 3) { fprintf(stderr, "usage: ahl_vaapi FD PROGRAM ARG...\n"); return 2; }
    const int32_t fd = atoi(argv[1]);
    /* the codec process' program: beside this one */
    char codec[PATH_MAX];
    const ssize_t n = readlink("/proc/self/exe", codec, sizeof codec - sizeof "_codec");
    if (n <= 0) { perror("ahl_vaapi: /proc/self/exe"); return 1; }
    memcpy(codec + n, "_codec", sizeof "_codec");
    int32_t sv[2];
    if (fd < 3 || socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, sv) != 0) { perror("ahl_vaapi"); return 1; }
    const pid_t hal = getpid(), child = fork();
    if (child < 0) { perror("ahl_vaapi: fork"); return 1; }
    if (child == 0) {   /* the helper: ends with the HAL (the process that goes on as PROGRAM) */
        close(sv[0]);
        prctl(PR_SET_PDEATHSIG, SIGKILL);
        if (getppid() != hal) _exit(0);
        _exit(hold(sv[1], codec));
    }
    close(sv[1]);
    if (dup2(sv[0], fd) < 0) { perror("ahl_vaapi: dup2"); return 1; }   /* the copy at FD is not close-on-exec */
    if (sv[0] != fd) close(sv[0]);
    else fcntl(fd, F_SETFD, 0);
    execvp(argv[2], argv + 2);
    perror("ahl_vaapi: exec");
    return 127;
}

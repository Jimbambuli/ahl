#!/bin/bash
# resolv.sh: ahl_resolv's server for bionic's netd client (broker/jni/resolv_device.c, its code as it is, with this machine's C library): clients that leave before their
# answer, send too much or nothing, and one after them that gets its answer. Needs a C compiler
R=$(cd "$(dirname "$0")/.." && pwd -P); D=$(mktemp -d); trap 'rm -rf --one-file-system $D' EXIT; cd $D
mkdir android; echo 'typedef struct AIBinder AIBinder; typedef int32_t binder_status_t; static inline unsigned AIBinder_getCallingUid(void) { return 0; }' > android/binder_ibinder.h
printf '#include <stdarg.h>\nenum { ANDROID_LOG_INFO = 4, ANDROID_LOG_WARN, ANDROID_LOG_ERROR };\nstatic inline int __android_log_print(int p, const char* t, const char* f, ...) { (void)p; (void)t; (void)f; return 0; }\nstatic inline int __android_log_write(int p, const char* t, const char* m) { (void)p; (void)t; (void)m; return 0; }\n' > android/log.h
cat > t.c <<C
#define _GNU_SOURCE
#include <stdint.h>
#define main ahl_main
#include "$R/broker/jni/resolv_device.c"
#undef main
#include <signal.h>
#include <sys/wait.h>
static struct sockaddr_un at = {.sun_family = AF_UNIX, .sun_path = "fwmarkd"};
static int32_t client(void) {
    const int32_t c = socket(AF_UNIX, SOCK_STREAM, 0);
    const struct timeval wait = {.tv_sec = 5};
    setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &wait, sizeof(wait));
    return connect(c, (struct sockaddr*)&at, sizeof(at)) == 0 ? c : -1;
}
int main(void) {
    signal(SIGPIPE, SIG_DFL);
    const int32_t s = socket(AF_UNIX, SOCK_STREAM, 0);
    bind(s, (struct sockaddr*)&at, sizeof(at));
    const pid_t p = fork();
    if (p == 0) { fwmark_server((void*)(intptr_t)s); _exit(0); }
    struct fwmark_command cmd = {.cmd = FWMARK_ON_CONNECT};
    char more[2 * sizeof(cmd)] = {0};
    for (int32_t i = 0; i < 2000; i++) {
        int32_t c = -1;
        for (int32_t t = 0; c < 0 && t < 200; t++) if ((c = client()) < 0) usleep(5000);
        if (i % 3 == 0) (void)!send(c, more, sizeof(more), MSG_NOSIGNAL);
        else if (i % 3 == 1) (void)!send(c, &cmd, sizeof(cmd), MSG_NOSIGNAL);
        close(c);
        int32_t st;
        if (waitpid(p, &st, WNOHANG) == p) { printf("FAIL the server ended after %d clients that left, signal %d\n", i + 1, WTERMSIG(st)); return 1; }
    }
    int32_t answer = 1;
    const int32_t c = client();
    const _Bool ok = send(c, &cmd, sizeof(cmd), MSG_NOSIGNAL) == sizeof(cmd) && recv(c, &answer, sizeof(answer), 0) == sizeof(answer) && answer == 0;
    kill(p, SIGKILL);
    printf("%s after 2000 clients that left the next has its answer\n", ok ? "ok  " : "FAIL");
    return ok ? 0 : 1;
}
C
${CC:-cc} -std=gnu23 -w -I. -o t t.c -lpthread -ldl 2> cc.txt || { head -5 cc.txt; exit 1; }
timeout 60 ./t

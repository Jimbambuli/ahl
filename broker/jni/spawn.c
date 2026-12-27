// spawn SOCK|- CTL|- CMD... : (box.sh) runs CMD (bwrap) with an O_PATH descriptor of SOCK on fd 5 (the app uid's broker socket, /run/ahl/broker.sock in its sandbox) and, for an app's zygote, its control connection to CTL on fd 6 (-: neither). CMD dies with the broker thread that started it (bwrap's --die-with-parent does not reach this outer process).
#define _GNU_SOURCE
#include <fcntl.h>
#include <signal.h>
#include <stdlib.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

static int fail(const char* what) { fprintf(stderr, "spawn: "); perror(what); return 127; }

static int32_t run(char** cmd) {
    execvp(cmd[0], cmd);
    return fail(cmd[0]);
}

int main(int argc, char** argv) {
    if (argc < 4) { fprintf(stderr, "usage: spawn SOCK|- CTL|- CMD...\n"); return 2; }
    prctl(PR_SET_PDEATHSIG, SIGKILL, 0, 0, 0);
    if (argv[1][0] == '-') return run(argv + 3);
    int32_t s = -1, p = open(argv[1], O_PATH | O_CLOEXEC);
    if (p < 0) return fail(argv[1]);
    if (argv[2][0] != '-') {
        struct sockaddr_un a = {.sun_family = AF_UNIX};
        snprintf(a.sun_path, sizeof a.sun_path, "%s", argv[2]);
        if ((s = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0)) < 0 || connect(s, (struct sockaddr*)&a, sizeof a) != 0) return fail(argv[2]);
    }
    if ((p = fcntl(p, F_DUPFD_CLOEXEC, 7)) < 0 || dup2(p, 5) != 5) return fail("fd 5");
    if (s >= 0 && ((s = fcntl(s, F_DUPFD_CLOEXEC, 7)) < 0 || dup2(s, 6) != 6)) return fail("fd 6");
    return run(argv + 3);
}

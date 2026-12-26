// ask SOCKET COMMAND... : (ahl) a command of the running broker (ahl.Commands): its arguments and AHL_START_* in one packet; the answers' text to the standard output, the command's exit status; 68: no broker took it, 69: it ended meanwhile.
// AHL_WAIT: the broker is just being started; its socket is waited for until AHL_SHELL/failed says that it does not come (1), at most AHL_WAIT seconds.
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

static char buf[1 << 17];
static size_t len;

static void add(const char* name, const char* value) {
    size_t left = sizeof buf - len;
    int32_t n = snprintf(buf + len, left, "%s%s", name, value);
    if (n < 0 || (size_t)n >= left) { fprintf(stderr, "ask: the command is too long\n"); exit(2); }
    len += (size_t)n + 1;
}

int main(int argc, char** argv) {
    struct sockaddr_un a = {.sun_family = AF_UNIX};
    if (argc < 3 || strlen(argv[1]) >= sizeof a.sun_path) { fprintf(stderr, "usage: ask SOCKET COMMAND...\n"); return 2; }
    strcpy(a.sun_path, argv[1]);
    static const char* const vars[] = {"AHL_START_SIZE", "AHL_START_DEBUG", "AHL_START_ACTIVATION"};
    for (size_t i = 0; i < sizeof vars / sizeof *vars; i++) {
        const char* v = getenv(vars[i]);
        char name[32];
        if (v == NULL || *v == 0) continue;
        snprintf(name, sizeof name, "%s=", vars[i]);
        add(name, v);
    }
    for (int32_t i = 2; i < argc; i++) add("", argv[i]);

    int32_t s = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0);
    const char* shell = getenv("AHL_SHELL");
    char failed[4096];
    snprintf(failed, sizeof failed, "%s/failed", shell == NULL ? "" : shell);
    const char* limit = getenv("AHL_WAIT");
    const int32_t tries = limit == NULL ? 0 : atoi(limit) * 200;   /* of 5 ms */
    for (int32_t i = 0; connect(s, (struct sockaddr*)&a, sizeof a) != 0; i++) {
        if (i >= tries) { fprintf(stderr, "ask: %s: %s\n", a.sun_path, strerror(errno)); return 68; }
        if (access(failed, F_OK) == 0) return 1;
        usleep(5000);
    }
    if (send(s, buf, len, MSG_NOSIGNAL) != (ssize_t)len) { perror("ask: send"); return 68; }
    for (ssize_t n; (n = recv(s, buf, sizeof buf - 1, 0)) != 0; ) {
        if (n < 0) { if (errno == EINTR) continue; break; }
        buf[n] = 0;
        if (buf[0] == 'r') return atoi(buf + 1);
        fwrite(buf + 1, 1, (size_t)n - 1, stdout);
        fflush(stdout);
    }
    return 69;
}

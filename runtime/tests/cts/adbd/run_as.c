/* run-as PACKAGE [--user USER] [COMMAND ARGS...]: AOSP's run-as (system/core/run-as) for a CTS test world's adb shell (test part only).
 * The shell's sandbox has no way into an app's, so the broker (ahl.RunAs) checks the package and has the app's zygote fork this program in
 * the app's sandbox (-serve SOCKET); the shell's connection with the command and its standard streams goes there, the wait status back. */
#define _GNU_SOURCE
#include <errno.h>
#include <paths.h>
#include <poll.h>
#include <pwd.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

enum { MAX = 128 * 1024, SHELL = 2000 };   // MAX: a command, one packet
static char text[MAX];

static int32_t fail(const char* what, const char* arg, int32_t err) {
    fprintf(stderr, "run-as: %s%s%s%s\n", what, arg, err != 0 ? ": " : "", err != 0 ? strerror(err) : "");
    return 1;
}
/* one packet of n bytes with nf descriptors */
static int32_t give(int s, const void* b, size_t n, const int* fds, size_t nf) {
    union { struct cmsghdr h; char b[CMSG_SPACE(3 * sizeof(int))]; } c = {0};
    struct iovec v = {(void*)b, n};
    struct msghdr m = {.msg_iov = &v, .msg_iovlen = 1};
    if (nf > 0) {
        m.msg_control = &c;
        m.msg_controllen = CMSG_SPACE(nf * sizeof(int));
        c.h = (struct cmsghdr){.cmsg_level = SOL_SOCKET, .cmsg_type = SCM_RIGHTS, .cmsg_len = CMSG_LEN(nf * sizeof(int))};
        memcpy(CMSG_DATA(&c.h), fds, nf * sizeof(int));
    }
    return sendmsg(s, &m, MSG_NOSIGNAL) == (ssize_t)n;
}
/* a packet into text, ended by a NUL, with exactly nf descriptors; its length, -1 if there is none such */
static ssize_t take(int s, int* fds, size_t nf) {
    union { struct cmsghdr h; char b[CMSG_SPACE(3 * sizeof(int))]; } c = {0};
    struct iovec v = {text, sizeof(text) - 1};
    struct msghdr m = {.msg_iov = &v, .msg_iovlen = 1, .msg_control = &c, .msg_controllen = sizeof(c)};
    const ssize_t n = TEMP_FAILURE_RETRY(recvmsg(s, &m, MSG_CMSG_CLOEXEC));
    if (n <= 0) return -1;
    text[n] = '\0';
    if (nf == 0) return n;
    const struct cmsghdr* h = CMSG_FIRSTHDR(&m);
    if (h == NULL || h->cmsg_type != SCM_RIGHTS || h->cmsg_len != CMSG_LEN(nf * sizeof(int))) return -1;
    memcpy(fds, CMSG_DATA(h), nf * sizeof(int));
    return n;
}
static struct sockaddr_un at(const char* path) {
    struct sockaddr_un u = {.sun_family = AF_UNIX};
    strlcpy(u.sun_path, path, sizeof(u.sun_path));
    return u;
}

/* in the app's sandbox, as the app: the command, in the environment AOSP's run-as gives it */
static void command(const char* pkg, ssize_t n, const int* io) {
    static char* argv[MAX / 2 + 2];
    static char dir[512];
    size_t k = 0;
    for (char* p = text + 1; p < text + n; p += strlen(p) + 1) argv[k++] = p;
    for (int i = 0; i < 3; i++) if (dup2(io[i], i) < 0) _exit(1);
    sigset_t none;
    sigemptyset(&none);
    sigprocmask(SIG_SETMASK, &none, NULL);
    for (int i = 1; i < NSIG; i++) signal(i, SIG_DFL);   // the runtime ignores SIGPIPE
    snprintf(dir, sizeof(dir), "/data/user/0/%s", pkg);
    if (chdir(dir) != 0) _exit(fail("couldn't chdir to package's data directory ", dir, errno));
    setenv("HOME", dir, 1);
    setenv("PATH", _PATH_DEFPATH, 1);
    unsetenv("IFS");
    const struct passwd* pw = getpwuid(getuid());
    if (pw != NULL) { setenv("LOGNAME", pw->pw_name, 1); setenv("SHELL", pw->pw_shell, 1); setenv("USER", pw->pw_name, 1); }
    if (k > 0) {
        execvp(argv[0], argv);
        _exit(fail("exec failed for ", argv[0], errno));
    }
    execlp(_PATH_BSHELL, "sh", NULL);
    _exit(fail("exec failed", "", errno));
}
static void ended(int sig) { (void)sig; }
static int32_t serve(const char* path) {
    close_range(3, ~0U, 0);   // the zygote waits for the end of its pipe
    const struct sockaddr_un u = at(path);
    const int l = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (bind(l, (const struct sockaddr*)&u, sizeof(u)) != 0 || listen(l, 1) != 0) return 1;
    struct pollfd p = {l, POLLIN, 0};
    const int b = TEMP_FAILURE_RETRY(poll(&p, 1, 10000)) == 1 ? accept4(l, NULL, NULL, SOCK_CLOEXEC) : -1;
    unlink(path);
    int c, io[3];
    if (b < 0 || take(b, &c, 1) < 0) return 1;
    close(b);
    close(l);
    char pkg[256];
    strlcpy(pkg, text, sizeof(pkg));
    const ssize_t n = take(c, io, 3);
    if (n < 0) return 1;
    sigset_t chld, now;
    sigemptyset(&chld);
    sigaddset(&chld, SIGCHLD);
    sigprocmask(SIG_BLOCK, &chld, &now);
    sigdelset(&now, SIGCHLD);
    signal(SIGCHLD, ended);
    const pid_t child = fork();
    if (child == 0) { setpgid(0, 0); command(pkg, n, io); }
    for (int i = 0; i < 3; i++) close(io[i]);
    char answer[1 + sizeof(int)] = "S";
    int status = 0;
    p = (struct pollfd){c, POLLIN, 0};
    while (child > 0 && waitpid(child, &status, WNOHANG) == 0)
        if (ppoll(&p, 1, NULL, &now) == 1) { kill(-child, SIGKILL); return 1; }   // the shell's side ended
    memcpy(answer + 1, &status, sizeof(status));
    return child > 0 && give(c, answer, sizeof(answer), NULL, 0) ? 0 : 1;
}

int main(int argc, char** argv) {
    if (argc >= 3 && strcmp(argv[1], "-serve") == 0) return serve(argv[2]);
    if (argc < 2) return fail("usage: run-as <package-name> [--user <uid>] <command> [<args>]\n", "", 0);
    if (getuid() != SHELL && getuid() != 0) return fail("only 'shell' or 'root' users can run this program", "", 0);
    int32_t user = 0, first = 2;
    if (argc >= 4 && strcmp(argv[2], "--user") == 0) {
        user = atoi(argv[3]);
        if (user < 0) return fail("negative user id: ", argv[3], 0);
        first = 4;
    }
    const struct sockaddr_un u = at("/dev/socket/ahl_runas");
    const int s = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0);
    if (connect(s, (const struct sockaddr*)&u, sizeof(u)) != 0) return fail("no broker", "", errno);
    int32_t n = snprintf(text, sizeof(text), "%s%c%d", argv[1], 0, user);
    if (!give(s, text, (size_t)n, NULL, 0) || take(s, NULL, 0) < 1) return fail("no broker", "", errno);
    if (text[0] == 'E') return fail(text + 1, "", 0);   // refused, else 'G'
    size_t k = 0;
    text[k++] = 'A';
    for (int32_t i = first; i < argc; i++) {
        const size_t z = strlen(argv[i]) + 1;
        if (k + z >= sizeof(text)) return fail("exec failed for ", argv[first], E2BIG);
        memcpy(text + k, argv[i], z);
        k += z;
    }
    const int io[3] = {0, 1, 2};
    if (!give(s, text, k, io, 3)) return fail("no process in the app's sandbox", "", errno);
    const ssize_t r = take(s, NULL, 0);
    if (r > 0 && text[0] == 'E') return fail(text + 1, "", 0);
    if (r != 1 + (ssize_t)sizeof(int)) return fail("the command ended with its sandbox", "", 0);
    int status;
    memcpy(&status, text + 1, sizeof(status));
    if (WIFSIGNALED(status)) { signal(WTERMSIG(status), SIG_DFL); raise(WTERMSIG(status)); return 128 + WTERMSIG(status); }
    return WEXITSTATUS(status);
}

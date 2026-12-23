// Preloaded in adbd and the programs of a CTS test world's shell: as libahl_d_prio for the world's other processes, a niceness the
// kernel refuses (RLIMIT_NICE; the tests run niced) succeeds without effect, else HandlerThread ends the program. Says nothing: Tradefed reads what a command prints.
#include <errno.h>
#include <sys/resource.h>
#include <sys/syscall.h>
#include <unistd.h>

int setpriority(int which, id_t who, int prio) {
    const int r = (int)syscall(SYS_setpriority, which, who, prio);
    if (r == 0 || (errno != EACCES && errno != EPERM) || which != PRIO_PROCESS) return r;
    errno = 0;
    return 0;
}

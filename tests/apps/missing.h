// missing(): the calls that take a path, on one that is not there: "NAME=ERRNO,LATER" lines, ERRNO as the call left it, LATER after so many
// malloc() of one small size that Scudo takes new memory from the kernel for them (256 KiB at a time; a large block's way keeps errno anyhow). The two are the same on a device, and ENOENT where the call only looks.
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/openat2.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <sys/stat.h>
#include <sys/statfs.h>
#include <sys/syscall.h>
#include <sys/xattr.h>
#include <unistd.h>

static void missing(char* to, size_t size) {
    static const char* const p = "/nonexistent-ahl/file";
    char b[4096];
    struct stat st;
    struct statx sx;
    struct statfs sf;
    struct open_how how;
    struct dirent** list;
    enum { CALLS = 32, BLOCKS = 64, BLOCK = 8000 };
    static void* held[CALLS * BLOCKS];
    size_t n = 0, k = 0;
    memset(&how, 0, sizeof(how));   // O_RDONLY
    to[0] = 0;
    // (held until the end: memory that is there already would be taken again)
#define MISSING(name, call) do { errno = 0; (void)!(call); const int32_t now = errno; for (size_t i = 0; i < BLOCKS; i++) held[k++] = malloc(BLOCK); const int32_t later = errno; \
        const int32_t w = snprintf(to + n, size - n, "%s=%d,%d\n", name, now, later); if (w > 0 && (size_t)w < size - n) n += (size_t)w; } while (0)
    MISSING("open", open(p, O_RDONLY | O_CLOEXEC));
    MISSING("openat2", syscall(SYS_openat2, AT_FDCWD, p, &how, sizeof(how)));
    MISSING("creat", open(p, O_CREAT | O_WRONLY | O_CLOEXEC, 0600));
    MISSING("fopen", fopen(p, "re"));
    MISSING("opendir", opendir(p));
    MISSING("scandir", scandir(p, &list, NULL, NULL));
    MISSING("stat", stat(p, &st));
    MISSING("lstat", lstat(p, &st));
    MISSING("statx", syscall(SYS_statx, AT_FDCWD, p, 0, STATX_BASIC_STATS, &sx));
    MISSING("statfs", statfs(p, &sf));
    MISSING("access", access(p, R_OK));
    MISSING("faccessat2", syscall(SYS_faccessat2, AT_FDCWD, p, R_OK, AT_EACCESS));
    MISSING("readlink", readlink(p, b, sizeof(b)));
    MISSING("realpath", realpath(p, b));
    MISSING("chdir", chdir(p));
    MISSING("getxattr", getxattr(p, "user.ahl", b, sizeof(b)));
    MISSING("inotify", inotify_add_watch(inotify_init1(IN_CLOEXEC), p, IN_CREATE));
    MISSING("execve", execl(p, p, (char*)NULL));
    MISSING("unlink", unlink(p));
    MISSING("rmdir", rmdir(p));
    MISSING("mkdir", mkdir(p, 0700));
    MISSING("rename", rename(p, "/nonexistent-ahl/other"));
    MISSING("link", link(p, "/nonexistent-ahl/other"));
    MISSING("symlink", symlink("x", p));
    MISSING("chmod", chmod(p, 0600));
    MISSING("truncate", truncate(p, 0));
    MISSING("utimensat", utimensat(AT_FDCWD, p, NULL, 0));
#undef MISSING
    while (k > 0) free(held[--k]);
}

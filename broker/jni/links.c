// links TARGET PATH [TARGET PATH]... : (device-world.sh, ahl sandbox) each PATH a symbolic link to TARGET as `ln -sfn` makes it, the directories above it too, all in one process: a world's start needs hundreds of them.
#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static void parents(const char* path) {
    char d[PATH_MAX];
    if ((size_t)snprintf(d, sizeof d, "%s", path) >= sizeof d) return;   // symlink says so
    for (char* s = strchr(d + 1, '/'); s != NULL; s = strchr(s + 1, '/')) { *s = 0; mkdir(d, 0777); *s = '/'; }
}

int main(int argc, char** argv) {
    if (argc < 3 || argc % 2 == 0) { fprintf(stderr, "usage: links TARGET PATH [TARGET PATH]...\n"); return 2; }
    int32_t rc = 0;
    for (int32_t i = 1; i < argc; i += 2) {
        const char *target = argv[i], *path = argv[i + 1];
        if (symlink(target, path) == 0) continue;
        if (errno == ENOENT) parents(path);
        else if (errno == EEXIST) unlink(path);   // a directory stays, and symlink says so
        if (symlink(target, path) != 0) { fprintf(stderr, "links: %s: %s\n", path, strerror(errno)); rc = 1; }
    }
    return rc;
}

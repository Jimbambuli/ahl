/* Mount points for processes that cannot bind (LD_PRELOAD in libahlprio.so, in libahl_d_prio.so for the broker and the
 * native services, libahl_d_path.so after libahl_d_appzygote.so and libahl_d_storage.so for the system's packages in a portal sub-sandbox). Android's shared storage is /storage/emulated/0 with its folders; here it is a directory of the runtime
 * and, in it, the desktop's folders (Download, Documents, Pictures, Music, Movies), which the sandboxes (bwrap natively, the portal in a Flatpak)
 * can only show at their own paths. /storage/emulated and those folders are therefore symlinks (device-world.sh), as are the device
 * world's partitions and /data in the broker's sandbox (device-world.sh: /system, /vendor, /product, /apex, ...). AOSP code
 * that checks paths (MediaProvider: only /storage/...; ExternalStorageProvider, StorageManager, the PackageManager:
 * canonical paths) expects mount points: AHL_PATHS ("ANDROID=REAL:..."; set by box.sh and device-world.sh, at most MAXMAP,
 * more are reported on stderr and ignored) makes them look like that to this process:
 *   - realpath() of a path under REAL names it under ANDROID (the longest REAL that matches; of two mount points of one REAL
 *     the one the path named),
 *   - lstat()/fstatat(AT_SYMLINK_NOFOLLOW)/statx(AT_SYMLINK_NOFOLLOW) of ANDROID itself report the directory,
 *   - readlink() of ANDROID itself: EINVAL (not a symlink).
 * The directories of the shared storage of an app's packages (those of its uid) are such mount points as well, made while the
 * process runs: box.sh appzygote keeps them in one directory per uid, USER/Android/.uid-UID/TYPE/PKG, so that a portal
 * sub-sandbox shows them as one path, with USER/Android/TYPE/PKG a symbolic link there. On a device that path is the
 * directory itself (in the app's mount namespace a mount of it: Zygote BindMountStorageDirs), and the system checks an
 * app's paths by it (StorageManagerService.mkdirs: KNOWN_APP_DIR_PATHS of the canonical path; DownloadProvider). So
 *   - realpath() of a path in USER/Android/.uid-UID/TYPE/PKG under a mount point names it in USER/Android/TYPE/PKG.
 *   - lstat()/fstatat(AT_SYMLINK_NOFOLLOW)/statx(AT_SYMLINK_NOFOLLOW) of USER/Android/TYPE/PKG, where it is such a link
 *     (its target ../.uid-UID/TYPE/PKG, as box.sh makes it), report the directory, and its readlink() is EINVAL, as
 *     for a mount point above (a scan that does not follow links, MediaProvider's, goes into it as on a device).
 *   - readdir() reports such a link as a directory (d_type): MediaProvider lists the lower file system's directories by it,
 *     so that another app sees Android/media/PKG as on a device.
 * Everything else is the C library's. Only absolute paths; a process without AHL_PATHS is not affected. */
#define _GNU_SOURCE
#include <dirent.h>
#include <dlfcn.h>
#include <stdio.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

#define MAXMAP 32   /* the broker: 13 service mount points and the desktop's five folders */
static struct { char* android; size_t al; char* real; size_t rl; } map[MAXMAP];
static int32_t nmap = 0;
static char* (*libc_realpath)(const char*, char*);   /* the C library's, resolved at load (no dlsym later: libahl_d_appzygote) */
static struct dirent* (*libc_readdir)(DIR*);
static int (*libc_readdir_r)(DIR*, struct dirent*, struct dirent**);

/* at load time, before any thread of the process (LD_PRELOAD): no locking needed later */
__attribute__((constructor)) static void load(void) {
    libc_realpath = (char* (*)(const char*, char*)) dlsym(RTLD_NEXT, "realpath");
    libc_readdir = (struct dirent* (*)(DIR*)) dlsym(RTLD_NEXT, "readdir");
    libc_readdir_r = (int (*)(DIR*, struct dirent*, struct dirent**)) dlsym(RTLD_NEXT, "readdir_r");
    int32_t n = 0;
    const char* e = getenv("AHL_PATHS");
    if (e != NULL) {
        char* s = strdup(e);
        char* save = NULL;
        for (char* tok = strtok_r(s, ":", &save); tok != NULL; tok = strtok_r(NULL, ":", &save)) {
            char* eq = strchr(tok, '=');
            if (eq == NULL || tok[0] != '/' || eq[1] != '/') continue;
            if (n == MAXMAP) {
                static const char m[] = "ahlpath: AHL_PATHS has more mount points than the table's 32, ignored: ";
                (void) !write(2, m, sizeof m - 1); (void) !write(2, tok, strlen(tok)); (void) !write(2, "\n", 1);
                continue;
            }
            *eq = 0;
            map[n].android = tok; map[n].al = strlen(tok); map[n].real = eq + 1; map[n].rl = strlen(eq + 1);
            n++;
        }
    }
    nmap = n;
}

/* is p (absolute) exactly one of the mount points (trailing slashes ignored)? */
static int32_t is_mount_point(const char* p) {
    if (p == NULL || p[0] != '/') return 0;
    size_t l = strlen(p);
    while (l > 1 && p[l - 1] == '/') l--;
    for (int32_t i = 0; i < nmap; i++) if (l == map[i].al && memcmp(p, map[i].android, l) == 0) return 1;
    return 0;
}

/* is p (absolute) a or below it? */
static int32_t below(const char* p, const char* a, size_t l) { return strncmp(p, a, l) == 0 && (p[l] == 0 || p[l] == '/'); }

/* a resolved path under a REAL: the same under its ANDROID (r has room for PATH_MAX bytes); of two mount points of the same
 * REAL the one the path named (given: realpath's argument), as /data/media and /storage/emulated on a device */
static void to_android(char* r, const char* given) {
    int32_t best = -1;
    for (int32_t i = 0; i < nmap; i++) {
        size_t l = map[i].rl;
        if (!below(r, map[i].real, l)) continue;
        if (best < 0 || l > map[best].rl || (l == map[best].rl && given != NULL && below(given, map[i].android, map[i].al))) best = i;
    }
    if (best < 0) return;
    size_t rest = strlen(r + map[best].rl);
    if (map[best].al + rest + 1 > PATH_MAX) return;
    memmove(r + map[best].al, r + map[best].rl, rest + 1);
    memcpy(r, map[best].android, map[best].al);
    /* below the mount point: /USER/Android/.uid-UID/TYPE/PKG[/...] is /USER/Android/TYPE/PKG[/...] (above) */
    char* p = r + map[best].al;
    if (*p++ != '/' || *p < '0' || *p > '9') return;
    while (*p >= '0' && *p <= '9') p++;
    if (strncmp(p, "/Android/.uid-", 14) != 0) return;
    char* g = p + 9;   /* the group directory's name */
    p += 14;
    if (*p < '0' || *p > '9') return;
    while (*p >= '0' && *p <= '9') p++;
    if (*p++ != '/') return;
    const char* type = p;
    while (*p != 0 && *p != '/') p++;
    if (p == type || *p != '/' || p[1] == 0 || p[1] == '/') return;   /* TYPE and a package's name in it */
    memmove(g, type, strlen(type) + 1);
}

char* realpath(const char* path, char* resolved) {
    char* r = libc_realpath(path, resolved);
    if (r == NULL || nmap == 0) return r;
    if (resolved == NULL) {   /* the C library's buffer is as long as the path: room for the longer name */
        char* b = malloc(PATH_MAX);
        if (b == NULL) return r;
        strncpy(b, r, PATH_MAX - 1); b[PATH_MAX - 1] = 0; free(r); r = b;
    }
    to_android(r, path);
    return r;
}
char* __realpath_chk(const char* path, char* resolved, size_t len) {
    (void) len;
    return realpath(path, resolved);
}
char* canonicalize_file_name(const char* path) { return realpath(path, NULL); }

/* is p (absolute) .../Android/TYPE/PKG and a link to ../.uid-UID/TYPE/PKG (box.sh appzygote: an app's uid's directory
 * of the shared storage)? Only with mount points (AHL_PATHS) and only for a path of that form is the link read */
static int32_t is_uid_group_link(const char* p) {
    if (nmap == 0 || p == NULL || p[0] != '/') return 0;
    size_t l = strlen(p);
    while (l > 1 && p[l - 1] == '/') l--;
    const char* end = p + l;
    const char* name = end;
    while (name > p && name[-1] != '/') name--;                 /* PKG */
    if (name == end || name - p < 2) return 0;
    const char* type = name - 1;
    while (type > p && type[-1] != '/') type--;                 /* TYPE */
    size_t tl = (size_t) (name - 1 - type);
    if (!((tl == 4 && memcmp(type, "data", 4) == 0) || (tl == 5 && memcmp(type, "media", 5) == 0) || (tl == 3 && memcmp(type, "obb", 3) == 0))) return 0;
    if (type - p < 9 || memcmp(type - 9, "/Android/", 9) != 0) return 0;
    char path[PATH_MAX], t[PATH_MAX];
    if (l >= sizeof(path)) return 0;
    memcpy(path, p, l); path[l] = 0;
    ssize_t n = syscall(SYS_readlinkat, AT_FDCWD, path, t, sizeof(t) - 1);
    if (n <= 0) return 0;
    t[n] = 0;
    if (strncmp(t, "../.uid-", 8) != 0) return 0;
    const char* q = t + 8;
    if (*q < '0' || *q > '9') return 0;
    while (*q >= '0' && *q <= '9') q++;
    size_t nl = (size_t) (end - name);
    return *q == '/' && strncmp(q + 1, type, tl) == 0 && q[1 + tl] == '/' && strlen(q + 2 + tl) == nl && memcmp(q + 2 + tl, name, nl) == 0;
}

static int32_t at(int dirfd, const char* p, struct stat* b, int flags) {
    if ((flags & AT_SYMLINK_NOFOLLOW) && (dirfd == AT_FDCWD || p[0] == '/') && (is_mount_point(p) || is_uid_group_link(p))) flags &= ~AT_SYMLINK_NOFOLLOW;
    return (int32_t) syscall(SYS_newfstatat, dirfd, p, b, flags);
}
int lstat(const char* p, struct stat* b) { return at(AT_FDCWD, p, b, AT_SYMLINK_NOFOLLOW); }
int lstat64(const char* p, struct stat64* b) { return at(AT_FDCWD, p, (struct stat*) b, AT_SYMLINK_NOFOLLOW); }
int fstatat(int d, const char* p, struct stat* b, int f) { return at(d, p, b, f); }
int fstatat64(int d, const char* p, struct stat64* b, int f) { return at(d, p, (struct stat*) b, f); }
/* the C library's old entry points (the AOSP host libraries are built against glibc 2.17: lstat64 -> __lxstat64);
 * on x86_64 the version argument changes nothing, struct stat is the kernel's */
int __lxstat(int v, const char* p, struct stat* b) { (void) v; return at(AT_FDCWD, p, b, AT_SYMLINK_NOFOLLOW); }
int __lxstat64(int v, const char* p, struct stat64* b) { (void) v; return at(AT_FDCWD, p, (struct stat*) b, AT_SYMLINK_NOFOLLOW); }
int __fxstatat(int v, int d, const char* p, struct stat* b, int f) { (void) v; return at(d, p, b, f); }
int __fxstatat64(int v, int d, const char* p, struct stat64* b, int f) { (void) v; return at(d, p, (struct stat*) b, f); }
int statx(int d, const char* p, int f, unsigned int mask, struct statx* b) {
    if ((f & AT_SYMLINK_NOFOLLOW) && (d == AT_FDCWD || p[0] == '/') && (is_mount_point(p) || is_uid_group_link(p))) f &= ~AT_SYMLINK_NOFOLLOW;
    return (int) syscall(SYS_statx, d, p, f, mask, b);
}
ssize_t readlink(const char* p, char* buf, size_t n) {
    if (is_mount_point(p) || is_uid_group_link(p)) { errno = EINVAL; return -1; }
    return syscall(SYS_readlinkat, AT_FDCWD, p, buf, n);
}
ssize_t readlinkat(int d, const char* p, char* buf, size_t n) {
    if ((d == AT_FDCWD || p[0] == '/') && (is_mount_point(p) || is_uid_group_link(p))) { errno = EINVAL; return -1; }
    return syscall(SYS_readlinkat, d, p, buf, n);
}

/* an entry of d that is such a link: DT_DIR (the directory's path from /proc, only for a link) */
static void as_dir(DIR* d, struct dirent* e) {
    if (e == NULL || e->d_type != DT_LNK || nmap == 0) return;
    char fd[32], p[PATH_MAX];
    snprintf(fd, sizeof(fd), "/proc/self/fd/%d", dirfd(d));
    const ssize_t n = syscall(SYS_readlinkat, AT_FDCWD, fd, p, sizeof(p) - 1);
    if (n <= 0 || (size_t) n + 1 + strlen(e->d_name) >= sizeof(p)) return;
    p[n] = '/';
    strcpy(p + n + 1, e->d_name);
    if (is_uid_group_link(p)) e->d_type = DT_DIR;
}
struct dirent* readdir(DIR* d) {
    struct dirent* e = libc_readdir(d);
    as_dir(d, e);
    return e;
}
struct dirent64* readdir64(DIR* d) { return (struct dirent64*) readdir(d); }
int readdir_r(DIR* d, struct dirent* e, struct dirent** r) {
    const int v = libc_readdir_r(d, e, r);
    if (v == 0 && *r != NULL) as_dir(d, *r);
    return v;
}
int readdir64_r(DIR* d, struct dirent64* e, struct dirent64** r) { return readdir_r(d, (struct dirent*) e, (struct dirent**) r); }

/* Mount points for processes that cannot bind (LD_PRELOAD): the sandboxes can only show the shared storage, the desktop's
 * folders, the world's partitions and /data at their own paths, so those are symlinks, while AOSP code that checks paths
 * (MediaProvider, StorageManager, the PackageManager) expects mount points. AHL_PATHS ("ANDROID=REAL:...", at most MAXMAP)
 * makes them look like that to this process: realpath() of a path under REAL names it under ANDROID (the longest REAL; of two
 * mount points of one REAL the one the path named), lstat/fstatat/statx(AT_SYMLINK_NOFOLLOW) of ANDROID report a directory,
 * readlink() of it is EINVAL. So does a link below a mount point to what has its own name (is_view_link). The same holds for an app's USER/Android/TYPE/PKG, a link to the hidden directory
 * USER/Android/.uid-UID/TYPE/PKG (ahl sandbox appzygote), which a device has as a mount (BindMountStorageDirs). Everything else is the C library's; absolute paths only. */
#define _GNU_SOURCE
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

#define MAXMAP 32   /* the broker: 13 service mount points and the desktop's five folders */
static struct { char* android; size_t al; char* real; size_t rl; } map[MAXMAP];
static int32_t nmap = 0;
static struct dirent* (*next_readdir)(DIR*);
static int (*next_readdir_r)(DIR*, struct dirent*, struct dirent**);
static char* (*libc_realpath)(const char*, char*);   /* the C library's, resolved at load (no dlsym later: libahl_d_appzygote) */

static void next_functions(void) {
    next_readdir = (struct dirent* (*)(DIR*)) dlsym(RTLD_NEXT, "readdir");
    next_readdir_r = (int (*)(DIR*, struct dirent*, struct dirent**)) dlsym(RTLD_NEXT, "readdir_r");
}

/* at load time, before any thread of the process (LD_PRELOAD): no locking needed later */
__attribute__((constructor)) static void load(void) {
    libc_realpath = (char* (*)(const char*, char*)) dlsym(RTLD_NEXT, "realpath");
    next_functions();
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

static int32_t is_mount_point(const char* p) {
    if (p == NULL || p[0] != '/') return 0;
    size_t l = strlen(p);
    while (l > 1 && p[l - 1] == '/') l--;
    for (int32_t i = 0; i < nmap; i++) if (l == map[i].al && memcmp(p, map[i].android, l) == 0) return 1;
    return 0;
}

static int32_t below(const char* p, const char* a, size_t l) { return strncmp(p, a, l) == 0 && (p[l] == 0 || p[l] == '/'); }

/* a resolved path under a REAL as under its ANDROID; of two mount points of one REAL the one given named it (/data/media, /storage/emulated) */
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

/* is p .../Android/TYPE/PKG and a link to ../.uid-UID/TYPE/PKG? Only then is the link read, so only with AHL_PATHS */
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

/* such a link in a directory's stream: MediaProvider lists the lower file system's directories by d_type */
static void as_dir(DIR* d, struct dirent* e) {
    if (nmap == 0 || e == NULL || e->d_type != DT_LNK) return;
    char self[32], p[PATH_MAX];
    snprintf(self, sizeof(self), "/proc/self/fd/%d", dirfd(d));
    const ssize_t n = syscall(SYS_readlinkat, AT_FDCWD, self, p, sizeof(p) - 1);
    if (n <= 0 || (size_t)n + 1 + strlen(e->d_name) >= sizeof(p)) return;
    p[n] = '/'; strcpy(p + n + 1, e->d_name);
    if (is_uid_group_link(p)) e->d_type = DT_DIR;
}
#ifdef __BIONIC__   /* (next: an earlier library's constructor may list before load) */
struct dirent* readdir(DIR* d) { if (next_readdir == NULL) next_functions(); struct dirent* e = next_readdir(d); as_dir(d, e); return e; }
struct dirent64* readdir64(DIR* d) { return (struct dirent64*)readdir(d); }
int readdir_r(DIR* d, struct dirent* e, struct dirent** r) { if (next_readdir_r == NULL) next_functions(); const int v = next_readdir_r(d, e, r); if (v == 0) as_dir(d, *r); return v; }
int readdir64_r(DIR* d, struct dirent64* e, struct dirent64** r) { return readdir_r(d, (struct dirent*)e, (struct dirent**)r); }
#endif

/* is the link p, below a mount point, what has that very name on a device (/product/X, a link to /system/product/X: device-world.sh)? */
static int32_t is_view_link(const char* p) {
    char r[PATH_MAX];
    int32_t i = 0;
    while (i < nmap && !below(p, map[i].android, map[i].al)) i++;
    if (i == nmap || libc_realpath(p, r) == NULL) return 0;
    to_android(r, p);
    return strcmp(r, p) == 0;
}

static int32_t at(int dirfd, const char* p, struct stat* b, int flags) {
    const int32_t here = (flags & AT_SYMLINK_NOFOLLOW) && (dirfd == AT_FDCWD || p[0] == '/');
    if (here && (is_mount_point(p) || is_uid_group_link(p))) flags &= ~AT_SYMLINK_NOFOLLOW;
    const int32_t r = (int32_t) syscall(SYS_newfstatat, dirfd, p, b, flags);
    if (r != 0 || !here || !(flags & AT_SYMLINK_NOFOLLOW) || !S_ISLNK(b->st_mode) || !is_view_link(p)) return r;
    return (int32_t) syscall(SYS_newfstatat, dirfd, p, b, flags & ~AT_SYMLINK_NOFOLLOW);
}
int lstat(const char* p, struct stat* b) { return at(AT_FDCWD, p, b, AT_SYMLINK_NOFOLLOW); }
int lstat64(const char* p, struct stat64* b) { return at(AT_FDCWD, p, (struct stat*) b, AT_SYMLINK_NOFOLLOW); }
int fstatat(int d, const char* p, struct stat* b, int f) { return at(d, p, b, f); }
int fstatat64(int d, const char* p, struct stat64* b, int f) { return at(d, p, (struct stat*) b, f); }
/* the C library's old entry points (the AOSP host libraries are built against glibc 2.17: lstat64 -> __lxstat64) */
int __lxstat(int v, const char* p, struct stat* b) { (void) v; return at(AT_FDCWD, p, b, AT_SYMLINK_NOFOLLOW); }
int __lxstat64(int v, const char* p, struct stat64* b) { (void) v; return at(AT_FDCWD, p, (struct stat*) b, AT_SYMLINK_NOFOLLOW); }
int __fxstatat(int v, int d, const char* p, struct stat* b, int f) { (void) v; return at(d, p, b, f); }
int __fxstatat64(int v, int d, const char* p, struct stat64* b, int f) { (void) v; return at(d, p, (struct stat*) b, f); }
int statx(int d, const char* p, int f, unsigned int mask, struct statx* b) {
    const int32_t here = (f & AT_SYMLINK_NOFOLLOW) && (d == AT_FDCWD || p[0] == '/');
    if (here && (is_mount_point(p) || is_uid_group_link(p))) f &= ~AT_SYMLINK_NOFOLLOW;
    const int32_t r = (int32_t) syscall(SYS_statx, d, p, f, mask, b);
    if (r != 0 || !here || !(f & AT_SYMLINK_NOFOLLOW) || !S_ISLNK(b->stx_mode) || !is_view_link(p)) return r;
    return (int32_t) syscall(SYS_statx, d, p, f & ~AT_SYMLINK_NOFOLLOW, mask, b);
}
ssize_t readlink(const char* p, char* buf, size_t n) {
    if (is_mount_point(p) || is_uid_group_link(p)) { errno = EINVAL; return -1; }
    const ssize_t r = syscall(SYS_readlinkat, AT_FDCWD, p, buf, n);
    if (r >= 0 && is_view_link(p)) { errno = EINVAL; return -1; }
    return r;
}
ssize_t readlinkat(int d, const char* p, char* buf, size_t n) {
    if ((d == AT_FDCWD || p[0] == '/') && (is_mount_point(p) || is_uid_group_link(p))) { errno = EINVAL; return -1; }
    const ssize_t r = syscall(SYS_readlinkat, d, p, buf, n);
    if (r >= 0 && (d == AT_FDCWD || p[0] == '/') && is_view_link(p)) { errno = EINVAL; return -1; }
    return r;
}

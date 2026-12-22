/* The NDK's C library on the shared storage by path (tests/apps/filetest Pa.java): fopen, a child forked without exec, the
 * ways through a directory tree (nftw, fts, a directory's descriptor, the working directory) */
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <fts.h>
#include <ftw.h>
#include <string.h>
#include <jni.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

JNIEXPORT jbyteArray JNICALL Java_io_github_jimbambuli_ahl_files_Pa_fread(JNIEnv* env, jclass c, jstring path, jintArray err) {
    (void)c;
    const char* p = (*env)->GetStringUTFChars(env, path, NULL);
    FILE* f = fopen(p, "rb");
    jint e = f == NULL ? errno : 0;
    (*env)->ReleaseStringUTFChars(env, path, p);
    if (f == NULL) { (*env)->SetIntArrayRegion(env, err, 0, 1, &e); return NULL; }
    size_t n = 0, cap = 65536;
    char* b = malloc(cap);
    for (size_t k; b != NULL && (k = fread(b + n, 1, cap - n, f)) > 0; ) {
        n += k;
        if (n == cap) { char* g = realloc(b, cap *= 2); if (g == NULL) { free(b); b = NULL; } else b = g; }
    }
    fclose(f);
    if (b == NULL) return NULL;
    jbyteArray r = (*env)->NewByteArray(env, (jsize)n);
    (*env)->SetByteArrayRegion(env, r, 0, (jsize)n, (const jbyte*)b);
    free(b);
    return r;
}

/* the child only calls stat, open and write: async-signal-safe after a fork of a threaded process */
JNIEXPORT jintArray JNICALL Java_io_github_jimbambuli_ahl_files_Pa_forkStat(JNIEnv* env, jclass c, jstring path) {
    (void)c;
    const char* p = (*env)->GetStringUTFChars(env, path, NULL);
    int fds[2];
    jint r[2] = {-1, -1};
    if (pipe(fds) == 0) {
        const pid_t pid = fork();
        if (pid == 0) {
            struct stat s;
            int32_t v[2];
            v[0] = stat(p, &s) == 0 ? 0 : errno;
            const int fd = open(p, O_RDONLY);
            v[1] = fd >= 0 ? 0 : errno;
            (void)!write(fds[1], v, sizeof(v));
            _exit(0);
        }
        close(fds[1]);
        int32_t v[2];
        if (pid > 0 && read(fds[0], v, sizeof(v)) == (ssize_t)sizeof(v)) { r[0] = v[0]; r[1] = v[1]; }
        close(fds[0]);
        if (pid > 0) waitpid(pid, NULL, 0);
    }
    (*env)->ReleaseStringUTFChars(env, path, p);
    jintArray a = (*env)->NewIntArray(env, 2);
    (*env)->SetIntArrayRegion(env, a, 0, 2, r);
    return a;
}

/* the result of a walk: "ok N [name ...]" (names relative to the root, sorted by the caller) or "err ERRNO" */
static char out[8192];
static size_t at, root;
static int32_t count;
static void add(const char* path) {
    const char* r = strlen(path) > root ? path + root + 1 : ".";
    if (at + strlen(r) + 2 < sizeof(out)) at += (size_t)snprintf(out + at, sizeof(out) - at, " %s", r);
    count++;
}
static jstring result(JNIEnv* env, int32_t e) {
    char b[8300];
    if (e != 0) snprintf(b, sizeof(b), "err %d", e);
    else snprintf(b, sizeof(b), "ok %d%s", count, out);
    return (*env)->NewStringUTF(env, b);
}
static int32_t stats_missing;
static int on_entry(const char* path, const struct stat* st, int type, struct FTW* f) {
    (void)st; (void)f;
    if (type == FTW_NS) stats_missing++;
    add(path);
    return 0;
}

/* nftw (bionic: fts without chdir), fts without and with chdir, opendir + dirfd + fstatat, openat(O_DIRECTORY) + fdopendir,
 * chdir + relative stat + getcwd: the entries and how many had no stat */
JNIEXPORT jstring JNICALL Java_io_github_jimbambuli_ahl_files_Pa_walk(JNIEnv* env, jclass c, jstring path, jstring how) {
    (void)c;
    const char* p = (*env)->GetStringUTFChars(env, path, NULL);
    const char* h = (*env)->GetStringUTFChars(env, how, NULL);
    at = 0; out[0] = '\0'; count = 0; stats_missing = 0; root = strlen(p);
    int32_t e = 0;
    if (strcmp(h, "nftw") == 0) {
        if (nftw(p, on_entry, 16, FTW_PHYS) != 0) e = errno;
    } else if (strcmp(h, "fts") == 0 || strcmp(h, "ftschdir") == 0) {
        char* paths[] = {(char*)p, NULL};
        FTS* t = fts_open(paths, FTS_PHYSICAL | (strcmp(h, "fts") == 0 ? FTS_NOCHDIR : 0), NULL);
        if (t == NULL) e = errno;
        for (FTSENT* x; t != NULL && (x = fts_read(t)) != NULL; ) {
            if (x->fts_info == FTS_DP) continue;
            if (x->fts_info == FTS_NS || x->fts_info == FTS_DNR || x->fts_info == FTS_ERR) stats_missing++;
            add(x->fts_path);
        }
        if (t != NULL) fts_close(t);
    } else if (strcmp(h, "dirfd") == 0) {
        DIR* d = opendir(p);
        if (d == NULL) e = errno;
        const int fd = d != NULL ? dirfd(d) : -1;
        if (d != NULL && fd < 0) e = errno;
        for (struct dirent* x; e == 0 && (x = readdir(d)) != NULL; ) {
            struct stat st;
            if (strcmp(x->d_name, ".") == 0 || strcmp(x->d_name, "..") == 0) continue;
            if (fstatat(fd, x->d_name, &st, AT_SYMLINK_NOFOLLOW) != 0) stats_missing++;
            char b[4096];
            snprintf(b, sizeof(b), "%s/%s", p, x->d_name);
            add(b);
        }
        if (d != NULL) closedir(d);
    } else if (strcmp(h, "fdopendir") == 0) {
        const int fd = open(p, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
        struct stat st;
        DIR* d = fd >= 0 ? fdopendir(fd) : NULL;
        if (d == NULL) e = errno;
        else if (fstat(fd, &st) != 0 || !S_ISDIR(st.st_mode)) e = EBADF;
        for (struct dirent* x; e == 0 && (x = readdir(d)) != NULL; ) {
            struct stat t;
            if (strcmp(x->d_name, ".") == 0 || strcmp(x->d_name, "..") == 0) continue;
            if (fstatat(fd, x->d_name, &t, 0) != 0) stats_missing++;
            char b[4096];
            snprintf(b, sizeof(b), "%s/%s", p, x->d_name);
            add(b);
        }
        if (d != NULL) closedir(d);
        else if (fd >= 0) close(fd);
    } else if (strcmp(h, "chdir") == 0) {
        char was[4096], cwd[4096];
        if (getcwd(was, sizeof(was)) == NULL || chdir(p) != 0) e = errno;
        DIR* d = e == 0 ? opendir(".") : NULL;
        if (e == 0 && d == NULL) e = errno;
        for (struct dirent* x; d != NULL && (x = readdir(d)) != NULL; ) {
            struct stat st;
            if (strcmp(x->d_name, ".") == 0 || strcmp(x->d_name, "..") == 0) continue;
            if (stat(x->d_name, &st) != 0) stats_missing++;
            char b[4096];
            snprintf(b, sizeof(b), "%s/%s", p, x->d_name);
            add(b);
        }
        if (d != NULL) closedir(d);
        if (e == 0 && getcwd(cwd, sizeof(cwd)) != NULL && at + strlen(cwd) + 8 < sizeof(out)) at += (size_t)snprintf(out + at, sizeof(out) - at, " cwd %s", cwd);
        if (e == 0) (void)!chdir(was);
    } else e = EINVAL;
    if (e == 0 && at + 32 < sizeof(out)) at += (size_t)snprintf(out + at, sizeof(out) - at, " nostat %d", stats_missing);
    (*env)->ReleaseStringUTFChars(env, path, p);
    (*env)->ReleaseStringUTFChars(env, how, h);
    return result(env, e);
}

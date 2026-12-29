/* what is there works (Works.java); NDK functions by dlopen/dlsym, so that a missing one is a failed check */
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <jni.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

#define F(lib, ret, name, ...) ret (*name)(__VA_ARGS__) = (ret (*)(__VA_ARGS__))dlsym(dlopen(lib, RTLD_NOW), #name); if (!name) return "no " #name
static char out[300];

static const char *fonts(void)
{
	F("libandroid.so", void *, ASystemFontIterator_open, void);
	F("libandroid.so", void *, ASystemFontIterator_next, void *);
	F("libandroid.so", void, ASystemFontIterator_close, void *);
	F("libandroid.so", const char *, AFont_getFontFilePath, const void *);
	F("libandroid.so", uint16_t, AFont_getWeight, const void *);
	F("libandroid.so", void, AFont_close, void *);
	F("libandroid.so", void *, AFontMatcher_create, void);
	F("libandroid.so", void *, AFontMatcher_match, const void *, const char *, const uint16_t *, uint32_t, uint32_t *);
	F("libandroid.so", void, AFontMatcher_destroy, void *);
	void *it = ASystemFontIterator_open(), *f;
	uint32_t n = 0, roboto = 0, readable = 0;
	while (it && (f = ASystemFontIterator_next(it))) {
		const char *p = AFont_getFontFilePath(f);
		n++;
		roboto |= strstr(p, "Roboto") != NULL && AFont_getWeight(f) == 400;
		readable += access(p, R_OK) == 0;
		AFont_close(f);
	}
	ASystemFontIterator_close(it);
	ASystemFontIterator_close(NULL);   /* allowed */
	void *m = AFontMatcher_create();
	const uint16_t cjk[] = {0x6f22};
	uint32_t run = 0;
	f = AFontMatcher_match(m, "sans-serif", cjk, 1, &run);
	snprintf(out, sizeof out, "%u fonts, %u readable, Roboto %u, U+6F22 %s run %u", n > 50 ? 50 : n, n && readable == n, roboto,
		 f && strstr(AFont_getFontFilePath(f), "CJK") ? "CJK" : "?", run);
	if (f)
		AFont_close(f);
	AFontMatcher_destroy(m);
	return out;
}

static const char *decode(JNIEnv *e, jbyteArray png)
{
	F("libjnigraphics.so", int, AImageDecoder_createFromBuffer, const void *, size_t, void **);
	F("libjnigraphics.so", const void *, AImageDecoder_getHeaderInfo, const void *);
	F("libjnigraphics.so", int32_t, AImageDecoderHeaderInfo_getWidth, const void *);
	F("libjnigraphics.so", int32_t, AImageDecoderHeaderInfo_getHeight, const void *);
	F("libjnigraphics.so", const char *, AImageDecoderHeaderInfo_getMimeType, const void *);
	F("libjnigraphics.so", int, AImageDecoder_decodeImage, void *, void *, size_t, size_t);
	F("libjnigraphics.so", void, AImageDecoder_delete, void *);
	jsize n = (*e)->GetArrayLength(e, png);
	jbyte *b = (*e)->GetByteArrayElements(e, png, NULL);
	void *d = NULL;
	uint8_t px[8] = {0};
	int r = AImageDecoder_createFromBuffer(b, (size_t)n, &d), r2 = -1;
	const void *i = r == 0 ? AImageDecoder_getHeaderInfo(d) : NULL;
	if (i)
		r2 = AImageDecoder_decodeImage(d, px, 8, sizeof px);
	snprintf(out, sizeof out, "create %d decode %d %dx%d %s %u,%u,%u,%u %u,%u,%u,%u", r, r2, i ? AImageDecoderHeaderInfo_getWidth(i) : 0,
		 i ? AImageDecoderHeaderInfo_getHeight(i) : 0, i ? AImageDecoderHeaderInfo_getMimeType(i) : "", px[0], px[1], px[2], px[3], px[4], px[5], px[6], px[7]);
	AImageDecoder_delete(d);
	(*e)->ReleaseByteArrayElements(e, png, b, JNI_ABORT);
	return out;
}

static const char *bitmap(JNIEnv *e, jobject bmp)
{
	struct { uint32_t width, height, stride; int32_t format; uint32_t flags; } info = {0};
	F("libjnigraphics.so", int, AndroidBitmap_getInfo, JNIEnv *, jobject, void *);
	F("libjnigraphics.so", int, AndroidBitmap_lockPixels, JNIEnv *, jobject, void **);
	F("libjnigraphics.so", int, AndroidBitmap_unlockPixels, JNIEnv *, jobject);
	F("libjnigraphics.so", int32_t, AndroidBitmap_getDataSpace, JNIEnv *, jobject);
	uint8_t *a = NULL, *b = NULL;
	AndroidBitmap_getInfo(e, bmp, &info);
	AndroidBitmap_lockPixels(e, bmp, (void **)&a);
	AndroidBitmap_lockPixels(e, bmp, (void **)&b);
	if (!a)
		return "no pixels";
	snprintf(out, sizeof out, "%ux%u format %d flags %u same %d pixel %u,%u,%u,%u dataspace %d", info.width, info.height, info.format, info.flags, a == b,
		 a[0], a[1], a[2], a[3], AndroidBitmap_getDataSpace(e, bmp));
	a[4] = 1; a[5] = 2; a[6] = 3; a[7] = 255;
	AndroidBitmap_unlockPixels(e, bmp);
	AndroidBitmap_unlockPixels(e, bmp);
	return out;
}

static const char *sharedmem(void)
{
	F("libandroid.so", int, ASharedMemory_create, const char *, size_t);
	F("libandroid.so", size_t, ASharedMemory_getSize, int);
	F("libandroid.so", int, ASharedMemory_setProt, int, int);
	int fd = ASharedMemory_create("ndktest", 8192);
	char *p = mmap(NULL, 8192, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
	p[0] = 'x';
	int prot = ASharedMemory_setProt(fd, PROT_READ);
	bool ro = mmap(NULL, 8192, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0) == MAP_FAILED;
	char *q = mmap(NULL, 8192, PROT_READ, MAP_SHARED, fd, 0);
	snprintf(out, sizeof out, "size %zu setProt %d read-only %d content %c, cut %d", ASharedMemory_getSize(fd), prot, ro, q[0], ftruncate(fd, 1));
	close(fd);
	return out;
}

static const char *binder(JNIEnv *e, jobject jbinder, uid_t uid)
{
	F("libbinder_ndk.so", void *, AServiceManager_checkService, const char *);
	F("libbinder_ndk.so", void *, AServiceManager_waitForService, const char *);
	F("libbinder_ndk.so", int32_t, AIBinder_ping, void *);
	F("libbinder_ndk.so", bool, AIBinder_isRemote, const void *);
	F("libbinder_ndk.so", void, AIBinder_decStrong, void *);
	F("libbinder_ndk.so", void *, AIBinder_fromJavaBinder, JNIEnv *, jobject);
	F("libbinder_ndk.so", jobject, AIBinder_toJavaBinder, JNIEnv *, void *);
	F("libandroid.so", void *, AThermal_acquireManager, void);
	F("libandroid.so", int, AThermal_getCurrentThermalStatus, void *);
	F("libandroid.so", void, AThermal_releaseManager, void *);
	F("libandroid.so", int32_t, APermissionManager_checkPermission, const char *, pid_t, uid_t, int32_t *);
	void *a = AServiceManager_checkService("activity"), *none = AServiceManager_checkService("io.github.jimbambuli.ahl.none"), *w = AServiceManager_waitForService("package");
	void *j = AIBinder_fromJavaBinder(e, jbinder);
	jobject back = j ? AIBinder_toJavaBinder(e, j) : NULL;
	void *t = AThermal_acquireManager();
	int32_t granted = 5, denied = 5;
	int r1 = APermissionManager_checkPermission("android.permission.INTERNET", getpid(), uid, &granted);
	int r2 = APermissionManager_checkPermission("android.permission.CAMERA", getpid(), uid, &denied);
	snprintf(out, sizeof out, "activity %s ping %d, none %s, wait %s, java %s, thermal %s status %d, INTERNET %d %d CAMERA %d %d",
		 a && AIBinder_isRemote(a) ? "remote" : "?", a ? AIBinder_ping(a) : -1, none ? "?" : "null", w ? "found" : "?",
		 back && (*e)->IsSameObject(e, back, jbinder) ? "same" : "?", t ? "yes" : "no", t ? AThermal_getCurrentThermalStatus(t) : -1, r1, granted, r2, denied);
	if (a) AIBinder_decStrong(a);
	if (w) AIBinder_decStrong(w);
	if (j) AIBinder_decStrong(j);
	if (t) AThermal_releaseManager(t);
	return out;
}

static const char *input(JNIEnv *e, jobject motion, jobject key)
{
	F("libandroid.so", const void *, AMotionEvent_fromJava, JNIEnv *, jobject);
	F("libandroid.so", const void *, AKeyEvent_fromJava, JNIEnv *, jobject);
	F("libandroid.so", int32_t, AInputEvent_getType, const void *);
	F("libandroid.so", void, AInputEvent_release, const void *);
	F("libandroid.so", float, AMotionEvent_getX, const void *, size_t);
	F("libandroid.so", int32_t, AKeyEvent_getKeyCode, const void *);
	const void *m = AMotionEvent_fromJava(e, motion), *k = AKeyEvent_fromJava(e, key);
	snprintf(out, sizeof out, "motion type %d x %d, key type %d code %d", AInputEvent_getType(m), (int)AMotionEvent_getX(m, 0), AInputEvent_getType(k), AKeyEvent_getKeyCode(k));
	AInputEvent_release(m); AInputEvent_release(k);
	return out;
}

#include <signal.h>
static const char *signals(void)
{
	F("libc.so", int, android_get_device_api_level, void);
	F("libc.so", int, sigaction64, int, const void *, void *);
	F("libc.so", int, sigemptyset64, void *);
	struct { uint64_t set, next; } s = {1, 2}, o = {1, 2};
	int r = sigemptyset((sigset_t *)&s) | sigemptyset64(&o) | sigaddset((sigset_t *)&s, SIGUSR2);
	int r2 = pthread_sigmask(SIG_BLOCK, (sigset_t *)&s, (sigset_t *)&o) | sigprocmask(SIG_BLOCK, NULL, (sigset_t *)&o);
	int blocked = sigismember((sigset_t *)&o, SIGUSR2);
	sigprocmask(SIG_UNBLOCK, (sigset_t *)&s, NULL);
	snprintf(out, sizeof out, "%d %d next %d %d blocked %d level %d sigaction64 %d", r, r2, (int)s.next, (int)o.next, blocked, android_get_device_api_level() >= 29,
		 sigaction64(SIGUSR2, NULL, &(struct { uint64_t x[8]; }){0}));
	return out;
}

#include <math.h>
#include <poll.h>
#include <pthread.h>
#include <semaphore.h>
#include <spawn.h>
#include <sys/epoll.h>
#include <sys/wait.h>
#include <time.h>
static ssize_t fr_pos;
static void noop(void) {}
static int fr_read(void *c, char *b, int n) { int k = 0; for (; k < n && fr_pos < 3; k++) b[k] = "abc"[fr_pos++]; return k; }
static const char *libc(void)
{
	F("libc.so", int, pthread_mutex_timedlock_monotonic_np, pthread_mutex_t *, const struct timespec *);
	F("libc.so", int, pthread_rwlock_timedwrlock_monotonic_np, pthread_rwlock_t *, const struct timespec *);
	F("libc.so", int, sem_timedwait_monotonic_np, sem_t *, const struct timespec *);
	F("libc.so", int, sig2str, int, char *);
	F("libc.so", int, str2sig, const char *, int *);
	F("libc.so", int, isfinitel, long double);
	F("libc.so", int, isnormall, long double);
	F("libc.so", int, __isfinite, double);
	F("libc.so", void *, funopen64, const void *, int (*)(void *, char *, int), void *, void *, void *);
	F("libc.so", int, tcgetwinsize, int, void *);
	F("libc.so", int, at_quick_exit, void (*)(void));
	F("libc.so", int, epoll_pwait2, int, struct epoll_event *, int, const struct timespec *, const sigset_t *);
	F("libc.so", int, res_init, void);
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	t.tv_nsec += 20000000;
	if (t.tv_nsec >= 1000000000) { t.tv_sec++; t.tv_nsec -= 1000000000; }
	pthread_mutex_t m = PTHREAD_MUTEX_INITIALIZER;
	pthread_mutex_lock(&m);
	int ml = pthread_mutex_timedlock_monotonic_np(&m, &t);
	pthread_mutex_unlock(&m);
	pthread_rwlock_t l = PTHREAD_RWLOCK_INITIALIZER;
	pthread_rwlock_rdlock(&l);
	int lt = pthread_rwlock_trywrlock(&l), lw = pthread_rwlock_timedwrlock_monotonic_np(&l, &t);
	pthread_rwlock_unlock(&l);
	sem_t s;
	int v = -1;
	sem_init(&s, 0, 2);
	sem_wait(&s); sem_wait(&s);
	sem_getvalue(&s, &v);
	int sw = sem_timedwait_monotonic_np(&s, &t) == -1 ? errno : 0;
	sem_destroy(&s);
	errno = 0;
	int so = sem_open("/x", 0) == SEM_FAILED ? errno : 0;
	posix_spawnattr_t a;
	posix_spawn_file_actions_t f;
	sigset_t mask;
	short fl = 0;
	pid_t pid = 0;
	int st = -1;
	sigemptyset(&mask);
	sigaddset(&mask, SIGUSR1);
	posix_spawnattr_init(&a);
	posix_spawnattr_setsigmask(&a, &mask);
	posix_spawnattr_setflags(&a, POSIX_SPAWN_SETSIGMASK);
	posix_spawnattr_getflags(&a, &fl);
	posix_spawn_file_actions_init(&f);
	posix_spawn_file_actions_addopen(&f, 1, "/dev/null", O_WRONLY, 0);
	char *argv[] = {"sh", "-c", "exit 7", NULL};
	int sp = posix_spawnp(&pid, "sh", &f, &a, argv, NULL);
	if (!sp) waitpid(pid, &st, 0);
	posix_spawn_file_actions_destroy(&f);
	posix_spawnattr_destroy(&a);
	char n1[16] = "", n2[16] = "";
	int rt = 0, segv = 0;
	sig2str(SIGSEGV, n1); sig2str(SIGRTMIN + 2, n2); str2sig("RTMIN+2", &rt); str2sig("11", &segv);
	fr_pos = 0;
	char b[8] = "";
	FILE *fp = funopen64(NULL, fr_read, NULL, NULL, NULL);
	size_t got = fp ? fread(b, 1, sizeof b - 1, fp) : 0;
	if (fp) fclose(fp);
	int ep = epoll_create1(0), pw = epoll_pwait2(ep, &(struct epoll_event){0}, 1, &(struct timespec){0}, NULL);
	close(ep);
	snprintf(out, sizeof out, "mutex %d rwlock %d %d sem %d %d open %d spawn %d flags %d exit %d names %s %s %d %d long %d %d %d finite %d funopen %zu %s winsize %d quick %d pwait2 %d res %d",
		 ml, lt, lw, v, sw, so, sp, fl, WIFEXITED(st) ? WEXITSTATUS(st) : -1, n1, n2, rt == SIGRTMIN + 2, segv,
		 isfinitel(1e4000L), isnormall(1e-4940L), isfinitel(1.0L / 0.0L), __isfinite(1e300), got, b,
		 tcgetwinsize(-1, &(char[16]){0}) == -1 ? errno : 0, at_quick_exit(noop) == 0, pw, res_init());
	return out;
}

static const char *rest(void)
{
	F("libandroid.so", bool, ATrace_isEnabled, void);
	F("libandroid.so", void, ATrace_beginSection, const char *);
	F("libandroid.so", void, ATrace_endSection, void);
	F("libandroid.so", void *, AObbScanner_getObbInfo, const char *);
	F("libmediandk.so", bool, AMediaDrm_isCryptoSchemeSupported, const uint8_t *, const char *);
	F("libmediandk.so", void *, AMediaDrm_createByUUID, const uint8_t *);
	F("libmediandk.so", int, AMediaDrm_openSession, void *, void *);
	F("libmediandk.so", bool, AMediaCrypto_isCryptoSchemeSupported, const uint8_t *);
	F("libmediandk.so", void *, AMediaCrypto_new, const uint8_t *, const void *, size_t);
	F("libz.so", unsigned long, crc32, unsigned long, const unsigned char *, unsigned);
	F("libsync.so", int32_t, sync_merge, const char *, int32_t, int32_t);
	static const uint8_t widevine[16] = {0xed, 0xef, 0x8b, 0xa9, 0x79, 0xd6, 0x4a, 0xce, 0xa3, 0xc8, 0x27, 0xdc, 0xd5, 0x1d, 0x21, 0xed};
	ATrace_beginSection("x"); ATrace_endSection();
	snprintf(out, sizeof out, "trace %d obb %s drm %d %s %d crypto %d %s crc %lx sync %d", ATrace_isEnabled(), AObbScanner_getObbInfo("/none") ? "?" : "null",
		 AMediaDrm_isCryptoSchemeSupported(widevine, "video/mp4"), AMediaDrm_createByUUID(widevine) ? "?" : "null", AMediaDrm_openSession(NULL, NULL),
		 AMediaCrypto_isCryptoSchemeSupported(widevine), AMediaCrypto_new(widevine, NULL, 0) ? "?" : "null", crc32(0, (const unsigned char *)"123456789", 9),
		 sync_merge("x", -1, -1));
	return out;
}

static const char *hints(JNIEnv *e, jobject token)
{
	F("libandroid.so", void *, APerformanceHint_getManager, void);
	F("libandroid.so", void *, APerformanceHint_createSession, void *, const int32_t *, size_t, int64_t);
	F("libandroid.so", int64_t, APerformanceHint_getPreferredUpdateRateNanos, void *);
	F("libandroid.so", int, ASystemHealth_getCpuHeadroom, const void *, float *);
	F("libandroid.so", int, ASystemHealth_getGpuHeadroomMinIntervalMillis, int64_t *);
	F("libandroid.so", void *, ACpuHeadroomParams_create, void);
	F("libandroid.so", void, ACpuHeadroomParams_setCalculationWindowMillis, void *, int);
	F("libandroid.so", int, ACpuHeadroomParams_getCalculationWindowMillis, void *);
	F("libandroid.so", void, ACpuHeadroomParams_destroy, void *);
	F("libandroid.so", void *, AInputTransferToken_fromJava, JNIEnv *, jobject);
	F("libandroid.so", jobject, AInputTransferToken_toJava, JNIEnv *, const void *);
	F("libandroid.so", void, AInputTransferToken_release, void *);
	int32_t tid = gettid();
	float f = 0;
	int64_t ms = 0;
	void *m = APerformanceHint_getManager(), *p = ACpuHeadroomParams_create(), *t = AInputTransferToken_fromJava(e, token);
	int w = ACpuHeadroomParams_getCalculationWindowMillis(p);
	ACpuHeadroomParams_setCalculationWindowMillis(p, 500);
	jobject back = AInputTransferToken_toJava(e, t);
	jboolean same = (*e)->CallBooleanMethod(e, token, (*e)->GetMethodID(e, (*e)->GetObjectClass(e, token), "equals", "(Ljava/lang/Object;)Z"), back);
	snprintf(out, sizeof out, "manager %d session %s rate %lld headroom %d %d window %d %d token %d", m != NULL, APerformanceHint_createSession(m, &tid, 1, 16666667) ? "?" : "null",
		 (long long)APerformanceHint_getPreferredUpdateRateNanos(m), ASystemHealth_getCpuHeadroom(p, &f), ASystemHealth_getGpuHeadroomMinIntervalMillis(&ms), w,
		 ACpuHeadroomParams_getCalculationWindowMillis(p), same);
	ACpuHeadroomParams_destroy(p);
	AInputTransferToken_release(t);
	return out;
}

#include <sys/socket.h>
#include <sys/syscall.h>
struct hwdesc { uint32_t width, height, layers, format; uint64_t usage; uint32_t stride, rfu0; uint64_t rfu1; };
static int forged(int (*recvHandle)(int, void **), const int *ints, int n, const int *fds, int nfds)
{
	int s[2];
	if (socketpair(AF_UNIX, SOCK_STREAM, 0, s)) return -1;
	char ctl[CMSG_SPACE(sizeof(int) * 8)] = {0};
	struct iovec v = {(void *)ints, sizeof(int) * (size_t)n};
	struct msghdr m = {0};
	m.msg_iov = &v; m.msg_iovlen = 1; m.msg_control = ctl; m.msg_controllen = CMSG_SPACE(sizeof(int) * (size_t)nfds);
	struct cmsghdr *c = CMSG_FIRSTHDR(&m);
	c->cmsg_level = SOL_SOCKET; c->cmsg_type = SCM_RIGHTS; c->cmsg_len = CMSG_LEN(sizeof(int) * (size_t)nfds);
	memcpy(CMSG_DATA(c), fds, sizeof(int) * (size_t)nfds);
	void *b = NULL;
	int r = sendmsg(s[0], &m, 0) < 0 ? -2 : recvHandle(s[1], &b);
	close(s[0]); close(s[1]);
	return r == 0 && b ? 1 : 0;
}
/* A buffer as it goes to another process (GraphicBuffer::flatten), then handles an app makes up of it: gralloc has to refuse
   each whose memory can end before the size it names (minigbm, cros_gralloc_handle.h). */
enum { G_WIDTH = 1, G_HEIGHT, G_STRIDE, HANDLE = 13, H_STRIDE0 = HANDLE + 3, H_OFFSET0 = HANDLE + 7, H_ID = HANDLE + 15, H_WIDTH, H_HEIGHT,
	H_PIXEL_STRIDE = HANDLE + 25, H_REGION = HANDLE + 30, H_INTS = HANDLE + 34 };   /* one plane, the reserved region: 2 descriptors */
static const char *buffers(void)
{
	F("libnativewindow.so", int, AHardwareBuffer_allocate, const struct hwdesc *, void **);
	F("libnativewindow.so", void, AHardwareBuffer_release, void *);
	F("libnativewindow.so", void, AHardwareBuffer_describe, const void *, struct hwdesc *);
	F("libnativewindow.so", int, AHardwareBuffer_lock, void *, uint64_t, int32_t, const void *, void **);
	F("libnativewindow.so", int, AHardwareBuffer_unlock, void *, int32_t *);
	F("libnativewindow.so", int, AHardwareBuffer_sendHandleToUnixSocket, const void *, int);
	F("libnativewindow.so", int, AHardwareBuffer_recvHandleFromUnixSocket, int, void **);
	struct hwdesc d = {64, 32, 1, 1 /* RGBA_8888 */, 3 | 3 << 4 /* CPU */, 0, 0, 0};
	void *a = NULL, *b = NULL, *px = NULL;
	int s[2], same = 0, cut = 0;
	if (AHardwareBuffer_allocate(&d, &a) || AHardwareBuffer_lock(a, 3 << 4, -1, NULL, &px)) return "no buffer";
	AHardwareBuffer_describe(a, &d);
	for (uint32_t i = 0; i < d.stride * d.height; i++) ((uint32_t *)px)[i] = i;
	AHardwareBuffer_unlock(a, NULL);
	socketpair(AF_UNIX, SOCK_STREAM, 0, s);
	int r1 = AHardwareBuffer_sendHandleToUnixSocket(a, s[0]), r2 = AHardwareBuffer_recvHandleFromUnixSocket(s[1], &b);
	if (!r1 && !r2 && !AHardwareBuffer_lock(b, 3, -1, NULL, &px)) { same = ((uint32_t *)px)[100] == 100; AHardwareBuffer_unlock(b, NULL); }
	int msg[256], fds[8], nfds = 0;
	char ctl[CMSG_SPACE(sizeof fds)] = {0};
	struct iovec v = {msg, sizeof msg};
	struct msghdr m = {0};
	m.msg_iov = &v; m.msg_iovlen = 1; m.msg_control = ctl; m.msg_controllen = sizeof ctl;
	AHardwareBuffer_sendHandleToUnixSocket(a, s[0]);
	const int n = (int)(recvmsg(s[1], &m, 0) / (ssize_t)sizeof(int));
	for (struct cmsghdr *c = CMSG_FIRSTHDR(&m); c; c = CMSG_NXTHDR(&m, c)) if (c->cmsg_type == SCM_RIGHTS) { nfds = (int)((c->cmsg_len - CMSG_LEN(0)) / sizeof(int)); memcpy(fds, CMSG_DATA(c), sizeof(int) * (size_t)nfds); }
	if (n < H_INTS || nfds != 2 || msg[H_WIDTH] != (int)d.width || msg[H_HEIGHT] != (int)d.height) return "not a handle of minigbm";
	/* an id of its own per handle: the process imports it anew. own: the id of the buffer it has already */
	int id = 0x40000000;
	int x[256];
	memcpy(x, msg, sizeof x);
	x[H_ID] = id++;
	const int unchanged = forged(AHardwareBuffer_recvHandleFromUnixSocket, x, n, fds, nfds);
	static const struct { const char *what; int own, i, value, i2, value2; } change[] = {
		{"width", 0, G_WIDTH, 1 << 14, H_WIDTH, 1 << 14}, {"height", 0, G_HEIGHT, 1 << 14, H_HEIGHT, 1 << 14},
		{"own-height", 1, G_HEIGHT, 1 << 14, H_HEIGHT, 1 << 14}, {"stride", 0, H_STRIDE0, 1 << 20, H_STRIDE0, 1 << 20},
		{"offset", 0, H_OFFSET0, 4096, H_OFFSET0, 4096}, {"region-large", 0, H_REGION, 1 << 20, H_REGION, 1 << 20},
		{"region-small", 0, H_REGION, 16, H_REGION, 16}};
	char took[256] = "";
	for (size_t k = 0; k < sizeof change / sizeof *change; k++) {
		memcpy(x, msg, sizeof x);
		if (!change[k].own) x[H_ID] = id++;
		x[change[k].i] = change[k].value;
		x[change[k].i2] = change[k].value2;
		if (forged(AHardwareBuffer_recvHandleFromUnixSocket, x, n, fds, nfds)) { strcat(took, " "); strcat(took, change[k].what); }
	}
	for (int k = 0; k < nfds; k++) {   /* memory that can still be cut */
		int f[8];
		memcpy(f, fds, sizeof f);
#ifdef __aarch64__
		f[k] = (int)syscall(279 /* memfd_create */, "x", 2 /* MFD_ALLOW_SEALING */);
#else
		f[k] = (int)syscall(319, "x", 2);
#endif
		ftruncate(f[k], 1 << 20);
		memcpy(x, msg, sizeof x);
		x[H_ID] = id++;
		if (forged(AHardwareBuffer_recvHandleFromUnixSocket, x, n, f, nfds)) strcat(took, k ? " region-memfd" : " plane-memfd");
		if (!k) {   /* it keeps its size now, but a seal against writing may still come, and then has */
			fcntl(f[k], 1033 /* F_ADD_SEALS */, 2 /* SHRINK */);
			x[H_ID] = id++;
			if (forged(AHardwareBuffer_recvHandleFromUnixSocket, x, n, f, nfds)) strcat(took, " plane-to-be-sealed");
			fcntl(f[k], 1033, 1 | 16 /* SEAL, FUTURE_WRITE */);
			x[H_ID] = id++;
			if (forged(AHardwareBuffer_recvHandleFromUnixSocket, x, n, f, nfds)) strcat(took, " plane-read-only");
		}
		close(f[k]);
	}
	for (int k = 0; k < nfds; k++) cut |= ftruncate(fds[k], 0) == 0;
	snprintf(out, sizeof out, "send %d recv %d %s unchanged %d taken:%s cut %d", r1, r2, same ? "same" : "other", unchanged, *took ? took : " none", cut);
	if (b) AHardwareBuffer_release(b);
	AHardwareBuffer_release(a);
	return out;
}

/* A window's layers as the desktop's composer gets them: WHAT small (part of a buffer described as one of 100x30), same
   (then the whole of it as well), slow (frames whose GPU work takes 200 ms each, as fences; 3 s), quick (10 ms each;
   from its end to SurfaceFlinger's word that the frame is done, in us), many (40 layers), manyblue (in another colour), manyglass (in that, transparent but for
   their left eighth), manylater (as many, wider, in green after 16 s), odd (as
   small, with rows of 404 bytes, which not every GPU driver takes), short (with rows of 396, less than its pixels) */
struct rect { int32_t left, top, right, bottom; };
static int forge(int (*recvHandle)(int, void **), const int *ints, int n, const int *fds, int nfds, void **b)
{
	int s[2];
	if (socketpair(AF_UNIX, SOCK_STREAM, 0, s)) return -1;
	char ctl[CMSG_SPACE(sizeof(int) * 8)] = {0};
	struct iovec v = {(void *)ints, sizeof(int) * (size_t)n};
	struct msghdr m = {0};
	m.msg_iov = &v; m.msg_iovlen = 1; m.msg_control = ctl; m.msg_controllen = CMSG_SPACE(sizeof(int) * (size_t)nfds);
	struct cmsghdr *c = CMSG_FIRSTHDR(&m);
	c->cmsg_level = SOL_SOCKET; c->cmsg_type = SCM_RIGHTS; c->cmsg_len = CMSG_LEN(sizeof(int) * (size_t)nfds);
	memcpy(CMSG_DATA(c), fds, sizeof(int) * (size_t)nfds);
	int r = sendmsg(s[0], &m, 0) < 0 ? -2 : recvHandle(s[1], b);
	close(s[0]); close(s[1]);
	return r;
}
static int64_t signalled, took[60];
static int ntook;
static int64_t now_us(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1000000LL + t.tv_nsec / 1000; }
static void complete(void *ctx, void *stats) { if (ntook < 60) took[ntook++] = now_us() - signalled; }
static int less(const void *a, const void *b) { int64_t x = *(const int64_t *)a, y = *(const int64_t *)b; return x < y ? -1 : x > y; }
static const char *layers(JNIEnv *e, const char *what, jobject surface)
{
	F("libnativewindow.so", int, AHardwareBuffer_allocate, const struct hwdesc *, void **);
	F("libnativewindow.so", void, AHardwareBuffer_describe, const void *, struct hwdesc *);
	F("libnativewindow.so", int, AHardwareBuffer_lock, void *, uint64_t, int32_t, const void *, void **);
	F("libnativewindow.so", int, AHardwareBuffer_unlock, void *, int32_t *);
	F("libnativewindow.so", int, AHardwareBuffer_sendHandleToUnixSocket, const void *, int);
	F("libnativewindow.so", int, AHardwareBuffer_recvHandleFromUnixSocket, int, void **);
	F("libandroid.so", void *, ANativeWindow_fromSurface, JNIEnv *, jobject);
	F("libandroid.so", void *, ASurfaceControl_createFromWindow, void *, const char *);
	F("libandroid.so", void *, ASurfaceTransaction_create, void);
	F("libandroid.so", void, ASurfaceTransaction_setBuffer, void *, void *, void *, int);
	F("libandroid.so", void, ASurfaceTransaction_setGeometry, void *, void *, const struct rect *, const struct rect *, int32_t);
	F("libandroid.so", void, ASurfaceTransaction_setZOrder, void *, void *, int32_t);
	F("libandroid.so", void, ASurfaceTransaction_apply, void *);
	F("libandroid.so", void, ASurfaceTransaction_delete, void *);
	F("libandroid.so", void, ASurfaceTransaction_setOnComplete, void *, void *, void (*)(void *, void *));
	struct hwdesc d = {256, 64, 1, 1 /* RGBA_8888 */, 3 | 3 << 4 | 1 << 8 | 1 << 11 /* CPU, sampled, overlay */, 0, 0, 0};
	void *buf[2] = {NULL, NULL}, *px;
	for (int k = 0; k < 2; k++) {
		if (AHardwareBuffer_allocate(&d, &buf[k]) || AHardwareBuffer_lock(buf[k], 3 << 4, -1, NULL, &px)) return "no buffer";
		AHardwareBuffer_describe(buf[k], &d);
		for (uint32_t i = 0; i < d.stride * d.height; i++) ((uint32_t *)px)[i] = !strcmp(what, "manyblue") ? 0xffee5500 : !strcmp(what, "manyglass") ? (i % d.stride < 32 ? 0xffee5500 : 0) : !strcmp(what, "manylater") && k ? 0xff33cc22 : i % d.stride < 128 ? 0xff0055ee : 0xff2288aa;
		AHardwareBuffer_unlock(buf[k], NULL);
	}
	void *w = ANativeWindow_fromSurface(e, surface);
	const struct rect small = {0, 0, 100, 30}, all = {0, 0, 256, 64}, at = {0, 0, 256, 64};
	void *t = ASurfaceTransaction_create();
	int shown = 0;
	if (!strncmp(what, "many", 4)) {
		void *many[40];
		for (int k = 0; k < 40; k++) {
			void *c = ASurfaceControl_createFromWindow(w, "many");
			const int wide = !strcmp(what, "manylater") ? 50 : 32;
			const struct rect to = {(k % 8) * wide, k / 8 * 32, (k % 8) * wide + wide, k / 8 * 32 + 32};
			ASurfaceTransaction_setBuffer(t, c, buf[0], -1);
			ASurfaceTransaction_setGeometry(t, c, &all, &to, 0);
			ASurfaceTransaction_setZOrder(t, c, k + 1);
			many[k] = c;
			shown++;
		}
		ASurfaceTransaction_apply(t);
		if (!strcmp(what, "manylater")) {
			sleep(16);
			for (int k = 0; k < 40; k++) ASurfaceTransaction_setBuffer(t, many[k], buf[1], -1);
			ASurfaceTransaction_apply(t);
		}
	} else if (!strcmp(what, "slow") || !strcmp(what, "quick")) {
		const int quick = *what == 'q';
		void *c = ASurfaceControl_createFromWindow(w, "slow");
		for (int k = 0; k < (quick ? 60 : 15); k++) {
			int p[2];
			if (pipe(p)) return "no pipe";
			ASurfaceTransaction_setBuffer(t, c, buf[k % 2], p[0]);
			if (k == 0) ASurfaceTransaction_setGeometry(t, c, &all, &at, 0);
			if (quick) ASurfaceTransaction_setOnComplete(t, NULL, complete);
			ASurfaceTransaction_apply(t);
			usleep(quick ? 10000 : 200000);
			signalled = now_us();
			write(p[1], "x", 1);
			close(p[1]);
			if (quick) usleep(37000);
			shown++;
		}
	} else {
		int s[2], msg[256], fds[8], nfds = 0;
		char ctl[CMSG_SPACE(sizeof fds)] = {0};
		struct iovec v = {msg, sizeof msg};
		struct msghdr m = {0};
		m.msg_iov = &v; m.msg_iovlen = 1; m.msg_control = ctl; m.msg_controllen = sizeof ctl;
		socketpair(AF_UNIX, SOCK_STREAM, 0, s);
		AHardwareBuffer_sendHandleToUnixSocket(buf[0], s[0]);
		const int n = (int)(recvmsg(s[1], &m, 0) / (ssize_t)sizeof(int));
		for (struct cmsghdr *c = CMSG_FIRSTHDR(&m); c; c = CMSG_NXTHDR(&m, c)) if (c->cmsg_type == SCM_RIGHTS) { nfds = (int)((c->cmsg_len - CMSG_LEN(0)) / sizeof(int)); memcpy(fds, CMSG_DATA(c), sizeof(int) * (size_t)nfds); }
		if (n < H_INTS || nfds != 2) return "not a handle of minigbm";
		void *made = NULL, *c = ASurfaceControl_createFromWindow(w, what);
		msg[H_ID] = 0x41000000 + (int)(getpid() & 0xffff);
		msg[8] ^= 0x10000;   /* GraphicBuffer's id: another buffer for SurfaceFlinger's caches */
		msg[G_WIDTH] = msg[H_WIDTH] = 100; msg[G_HEIGHT] = msg[H_HEIGHT] = 30;
		if (!strcmp(what, "odd")) msg[H_STRIDE0] = 404, msg[G_STRIDE] = msg[H_PIXEL_STRIDE] = 101;
		if (!strcmp(what, "short")) msg[H_STRIDE0] = 396, msg[G_STRIDE] = msg[H_PIXEL_STRIDE] = 99;
		if (forge(AHardwareBuffer_recvHandleFromUnixSocket, msg, n, fds, nfds, &made) || !made) return "not taken by gralloc";
		ASurfaceTransaction_setBuffer(t, c, made, -1);
		ASurfaceTransaction_setGeometry(t, c, &small, &at, 0);
		ASurfaceTransaction_setZOrder(t, c, 1);
		ASurfaceTransaction_apply(t);
		shown++;
		usleep(500000);
		if (!strcmp(what, "same")) {
			ASurfaceTransaction_setBuffer(t, c, buf[0], -1);
			ASurfaceTransaction_setGeometry(t, c, &all, &at, 0);
			ASurfaceTransaction_apply(t);
			shown++;
		}
	}
	ASurfaceTransaction_delete(t);
	qsort(took, (size_t)ntook, sizeof *took, less);
	snprintf(out, sizeof out, "%s %d%s", what, shown, "");
	if (ntook) snprintf(out, sizeof out, "%s %d done after median %lld p90 %lld us", what, shown, (long long)took[ntook / 2], (long long)took[ntook * 9 / 10]);
	return out;
}
JNIEXPORT jstring JNICALL Java_io_github_jimbambuli_ahl_ndktest_Layers_show(JNIEnv *e, jclass c, jstring what, jobject surface)
{
	const char *w = (*e)->GetStringUTFChars(e, what, NULL), *r = layers(e, w, surface);
	return (*e)->NewStringUTF(e, r ? r : "?");
}

static const char *procnet(JNIEnv *e, jobject a)
{
	F("libandroid.so", int, android_getprocnetwork, uint64_t *);
	F("libandroid.so", int, android_setprocnetwork, uint64_t);
	const uint64_t java = (uint64_t)(*e)->CallLongMethod(e, a, (*e)->GetMethodID(e, (*e)->FindClass(e, "java/lang/Long"), "longValue", "()J"));
	uint64_t h = 1, h2 = 1;
	const int g = android_getprocnetwork(&h), s = android_setprocnetwork(0), g2 = android_getprocnetwork(&h2);
	snprintf(out, sizeof out, "ndk %d same %d, unbound %d %d %llu", g, java != 0 && h == java, s, g2, (unsigned long long)h2);
	return out;
}

JNIEXPORT jstring JNICALL Java_io_github_jimbambuli_ahl_ndktest_Works_nativeCheck(JNIEnv *e, jclass c, jstring what, jobject a, jobject b)
{
	const char *w = (*e)->GetStringUTFChars(e, what, NULL), *r = "?";
	if (!strcmp(w, "fonts")) r = fonts();
	else if (!strcmp(w, "decode")) r = decode(e, a);
	else if (!strcmp(w, "bitmap")) r = bitmap(e, a);
	else if (!strcmp(w, "sharedmem")) r = sharedmem();
	else if (!strcmp(w, "binder")) r = binder(e, a, (uid_t)(*e)->CallIntMethod(e, b, (*e)->GetMethodID(e, (*e)->FindClass(e, "java/lang/Integer"), "intValue", "()I")));
	else if (!strcmp(w, "input")) r = input(e, a, b);
	else if (!strcmp(w, "rest")) r = rest();
	else if (!strcmp(w, "procnet")) r = procnet(e, a);
	else if (!strcmp(w, "signals")) r = signals();
	else if (!strcmp(w, "libc")) r = libc();
	else if (!strcmp(w, "hints")) r = hints(e, a);
	else if (!strcmp(w, "buffers")) r = buffers();
	(*e)->ReleaseStringUTFChars(e, what, w);
	return (*e)->NewStringUTF(e, r);
}

JNIEXPORT jstring JNICALL Java_io_github_jimbambuli_ahl_ndktest_Works_writable(JNIEnv *e, jclass c, jint fd)
{
	char p[64];
	snprintf(p, sizeof p, "/proc/self/fd/%d", fd);
	const char *r = "refused";
	if (mmap(NULL, 4096, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0) != MAP_FAILED) r = "MAPPED";
	else if (pwrite(fd, "x", 1, 0) == 1) r = "WRITTEN";
	else {
		int w = open(p, 2 /* O_RDWR */);
		if (w >= 0 && mmap(NULL, 4096, PROT_READ | PROT_WRITE, MAP_SHARED, w, 0) != MAP_FAILED) r = "REOPENED AND MAPPED";
		else if (w >= 0 && pwrite(w, "x", 1, 0) == 1) r = "REOPENED AND WRITTEN";
		else if (w >= 0 && ftruncate(w, 1) == 0) r = "REOPENED AND CUT";
		if (w >= 0) close(w);
	}
	return (*e)->NewStringUTF(e, r);
}
JNIEXPORT jstring JNICALL Java_io_github_jimbambuli_ahl_ndktest_Works_mappedWritable(JNIEnv *e, jclass c, jlong from, jlong to, jstring file)
{
	const char *f = (*e)->GetStringUTFChars(e, file, NULL), *r = "refused";
	int w = open(f, 2 /* O_RDWR */);
	if (mprotect((void *)from, (size_t)(to - from), PROT_READ | PROT_WRITE) == 0) r = "WRITABLE";
	else if (w >= 0 && mmap(NULL, 4096, PROT_READ | PROT_WRITE, MAP_SHARED, w, 0) != MAP_FAILED) r = "REOPENED AND MAPPED";
	(*e)->ReleaseStringUTFChars(e, file, f);
	return (*e)->NewStringUTF(e, r);
}

#include <time.h>
static int64_t vsyncs[2000];
static int32_t vsyncN, vsyncMax;
static int64_t vsyncPeriod;
static void (*postFrame)(void *, void (*)(int64_t, void *), void *);
static void on_frame(int64_t t, void *chor)
{
	struct timespec now;
	clock_gettime(CLOCK_MONOTONIC, &now);
	vsyncs[2 * vsyncN] = t;
	vsyncs[2 * vsyncN + 1] = now.tv_sec * 1000000000LL + now.tv_nsec;
	if (++vsyncN < vsyncMax)
		postFrame(chor, on_frame, chor);
}
static void on_rate(int64_t period, void *d) { vsyncPeriod = period; }
JNIEXPORT jlongArray JNICALL Java_io_github_jimbambuli_ahl_ndktest_Vsync_frames(JNIEnv *e, jclass c, jint n)
{
	void *lib = dlopen("libandroid.so", RTLD_NOW);
	void *(*prepare)(int) = (void *(*)(int))dlsym(lib, "ALooper_prepare");
	int (*poll)(int, int *, int *, void **) = (int (*)(int, int *, int *, void **))dlsym(lib, "ALooper_pollOnce");
	void *(*get)(void) = (void *(*)(void))dlsym(lib, "AChoreographer_getInstance");
	void (*reg)(void *, void (*)(int64_t, void *), void *) = (void (*)(void *, void (*)(int64_t, void *), void *))dlsym(lib, "AChoreographer_registerRefreshRateCallback");
	postFrame = (void (*)(void *, void (*)(int64_t, void *), void *))dlsym(lib, "AChoreographer_postFrameCallback64");
	prepare(0);
	void *chor = get();
	vsyncN = 0;
	vsyncMax = n;
	reg(chor, on_rate, NULL);
	postFrame(chor, on_frame, chor);
	for (int i = 0; i < 5000 && vsyncN < vsyncMax; i++)
		poll(1000, NULL, NULL, NULL);
	vsyncs[2 * n] = vsyncPeriod;
	jlongArray a = (*e)->NewLongArray(e, 2 * n + 1);
	(*e)->SetLongArrayRegion(e, a, 0, 2 * n + 1, vsyncs);
	return a;
}

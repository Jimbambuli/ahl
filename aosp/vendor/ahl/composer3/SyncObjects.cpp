#include "SyncObjects.h"

#include <android-base/properties.h>
#include <errno.h>
#include <log/log.h>
#include <poll.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#include <algorithm>

namespace aidl::android::hardware::graphics::composer3::impl {

namespace {

// virglrenderer's vtest_protocol.h: a header of the length and the command, then its words
enum : uint32_t {
    kCreateRenderer = 8,
    kSyncCreate = 25,
    kSyncDestroy = 26,
    kSyncHandleToFd = 27,
    kSyncExportSyncFile = 30,
    kSyncTimelineSignal = 34,
    kSyncTimelineWait = 35,
    kSyncTransfer = 37,
};
constexpr uint32_t kWaitAll = 1 << 0, kWaitAvailable = 1 << 2, kWaitDescriptor = 1u << 31;   // DRM_SYNCOBJ_WAIT_FLAGS_*, the last vtest's own
constexpr int32_t kLateMs = 100;
constexpr timeval kAnswer{.tv_sec = 1, .tv_usec = 0};   // a server that does not answer does not stop the display

uint32_t low(uint64_t v) { return static_cast<uint32_t>(v); }
uint32_t high(uint64_t v) { return static_cast<uint32_t>(v >> 32); }

}  // namespace

std::unique_ptr<SyncObjects> SyncObjects::open() {
    auto s = std::make_unique<SyncObjects>();
    s->mSocket.reset(socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0));
    sockaddr_un at{.sun_family = AF_UNIX};
    const std::string path = ::android::base::GetProperty("debug.mesa.vtest.socket.name", "");
    if (path.empty() || strlcpy(at.sun_path, path.c_str(), sizeof(at.sun_path)) >= sizeof(at.sun_path)) return nullptr;
    if (connect(s->mSocket.get(), reinterpret_cast<const sockaddr*>(&at), sizeof(at)) != 0) return nullptr;
    setsockopt(s->mSocket.get(), SOL_SOCKET, SO_RCVTIMEO, &kAnswer, sizeof(kAnswer));
    static constexpr char kName[] = "sync objects";
    const uint32_t hello[] = {sizeof(kName), kCreateRenderer};
    std::scoped_lock l(s->mMu);
    if (!s->put(hello, sizeof(hello)) || !s->put(kName, sizeof(kName)) || !s->create(&s->mScratch)) return nullptr;
    return s;
}

bool SyncObjects::works() {
    std::scoped_lock l(mMu);
    return mSocket.ok();
}

bool SyncObjects::put(const void* p, size_t n) {
    if (!mSocket.ok()) return false;
    if (send(mSocket.get(), p, n, MSG_NOSIGNAL) == static_cast<ssize_t>(n)) return true;
    mSocket.reset();
    return false;
}

bool SyncObjects::get(void* p, size_t n) {
    if (!mSocket.ok()) return false;
    if (recv(mSocket.get(), p, n, MSG_WAITALL) == static_cast<ssize_t>(n)) return true;
    mSocket.reset();
    return false;
}

bool SyncObjects::descriptor(::android::base::unique_fd* fd) {
    uint32_t head[2];
    if (!get(head, sizeof(head))) return false;
    char byte;
    alignas(cmsghdr) char control[CMSG_SPACE(sizeof(int32_t))];
    iovec v{&byte, 1};
    msghdr m{.msg_iov = &v, .msg_iovlen = 1, .msg_control = control, .msg_controllen = sizeof(control)};
    const cmsghdr* c = recvmsg(mSocket.get(), &m, MSG_CMSG_CLOEXEC) == 1 ? CMSG_FIRSTHDR(&m) : nullptr;
    if (c == nullptr || c->cmsg_type != SCM_RIGHTS || c->cmsg_len != CMSG_LEN(sizeof(int32_t))) {
        mSocket.reset();
        return false;
    }
    int32_t got;
    memcpy(&got, CMSG_DATA(c), sizeof(got));
    fd->reset(got);
    return true;
}

bool SyncObjects::create(uint32_t* handle) {
    const uint32_t ask[] = {1, kSyncCreate, 0};
    uint32_t made[3];
    if (!put(ask, sizeof(ask)) || !get(made, sizeof(made))) return false;
    *handle = made[2];
    return true;
}

bool SyncObjects::make(uint32_t* handle, ::android::base::unique_fd* fd) {
    std::scoped_lock l(mMu);
    if (!create(handle)) return false;
    const uint32_t ask[] = {1, kSyncHandleToFd, *handle};
    return put(ask, sizeof(ask)) && descriptor(fd);
}

void SyncObjects::drop(uint32_t handle) {
    std::scoped_lock l(mMu);
    const uint32_t ask[] = {1, kSyncDestroy, handle};
    put(ask, sizeof(ask));
}

bool SyncObjects::signal(Point p) {
    std::scoped_lock l(mMu);
    const uint32_t ask[] = {4, kSyncTimelineSignal, 1, low(p.point), high(p.point), p.handle};
    return put(ask, sizeof(ask));
}

bool SyncObjects::wait(const std::vector<Point>& points, int64_t until) {
    const auto n = static_cast<uint32_t>(points.size()), words = 4 + 3 * n;
    const auto at = static_cast<uint64_t>(until);
    std::vector<uint32_t> ask{words, kSyncTimelineWait, n, low(at), high(at), kWaitAll | kWaitAvailable | kWaitDescriptor};
    for (const Point& p : points) ask.insert(ask.end(), {low(p.point), high(p.point)});
    for (const Point& p : points) ask.push_back(p.handle);
    // The answer comes on a descriptor of its own. Whoever makes a window's next frame meanwhile needs the connection, and the
    // compositor may give a buffer back only after that frame: a window that is resized
    ::android::base::unique_fd done;
    {
        std::scoped_lock l(mMu);
        if (!put(ask.data(), ask.size() * sizeof(uint32_t)) || !descriptor(&done)) return false;
    }
    timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    const int64_t left = until - (static_cast<int64_t>(now.tv_sec) * 1000000000 + now.tv_nsec);
    pollfd p{done.get(), POLLIN, 0};
    int32_t answer[2];   // the first one signaled, 0 or -errno; the server keeps the bound, this one is for a server that does not
    return poll(&p, 1, static_cast<int32_t>(std::max<int64_t>(left, 0) / 1000000) + kLateMs) == 1 &&
           read(done.get(), answer, sizeof(answer)) == sizeof(answer) && answer[1] == 0;
}

bool SyncObjects::fences(const std::vector<Point>& points, std::vector<::android::base::unique_fd>* out) {
    std::scoped_lock l(mMu);
    std::vector<uint32_t> ask;
    for (const Point& p : points)
        ask.insert(ask.end(), {7, kSyncTransfer, mScratch, 0, 0, p.handle, low(p.point), high(p.point), 0,
                               1, kSyncExportSyncFile, mScratch});
    if (!put(ask.data(), ask.size() * sizeof(uint32_t))) return false;
    for (size_t i = 0; i < points.size(); i++)
        if (!descriptor(&out->emplace_back())) return false;
    return true;
}

}  // namespace aidl::android::hardware::graphics::composer3::impl

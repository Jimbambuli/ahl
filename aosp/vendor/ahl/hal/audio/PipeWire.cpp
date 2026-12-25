#include <algorithm>
#include <cerrno>
#include <condition_variable>
#include <cstring>
#include <ctime>
#include <linux/futex.h>
#include <map>
#include <mutex>
#include <sched.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <thread>
#include <unistd.h>

#include "PipeWire.h"

namespace aidl::android::hardware::audio::core::ahl {

namespace {
constexpr int64_t kSecondNs = 1000000000;

int64_t monotonicNs() {
    timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * kSecondNs + t.tv_nsec;
}

// the socket to the helper: requests of any thread, answered in any order; one thread reads
class Helper {
  public:
    static Helper& get() {
        static Helper* const h = new Helper();   // never destroyed: its thread runs until the process ends
        return *h;
    }

    // the request m answered into m, a descriptor that came with it into *fd; false without a helper
    bool ask(ahl_audio_msg* m, int32_t* fd = nullptr) {
        std::unique_lock lock(mLock);
        if (!mThere) return false;
        const uint32_t id = m->id = ++mLastId;
        Answer& a = mAnswers[id];   // (a map's elements stay where they are)
        if (send(AHL_AUDIO_FD, m, sizeof(*m), MSG_NOSIGNAL) != static_cast<ssize_t>(sizeof(*m))) {
            mAnswers.erase(id);
            return false;
        }
        mCame.wait(lock, [&] { return a.came; });
        *m = a.msg;
        if (fd != nullptr) *fd = a.fd;
        else if (a.fd >= 0) close(a.fd);
        mAnswers.erase(id);
        return true;
    }

    std::vector<ahl_audio_device> waitForDevices() {
        std::unique_lock lock(mLock);
        mCame.wait(lock, [&] { return mNewDevices; });
        mNewDevices = false;
        return mDevices;
    }

  private:
    struct Answer {
        bool came = false;
        ahl_audio_msg msg{};
        int32_t fd = -1;
    };

    Helper() {
        int type = 0;
        socklen_t len = sizeof(type);
        mThere = getsockopt(AHL_AUDIO_FD, SOL_SOCKET, SO_TYPE, &type, &len) == 0 && type == SOCK_SEQPACKET;
        if (mThere) std::thread([this] { read(); }).detach();
    }

    void read() {
        union { ahl_audio_msg msg; ahl_audio_devices devices; } in;
        for (;;) {
            union { char buf[CMSG_SPACE(sizeof(int))]; cmsghdr align; } control;
            iovec v = {&in, sizeof(in)};
            msghdr h = {};
            h.msg_iov = &v;
            h.msg_iovlen = 1;
            h.msg_control = control.buf;
            h.msg_controllen = sizeof(control.buf);
            const ssize_t n = recvmsg(AHL_AUDIO_FD, &h, MSG_CMSG_CLOEXEC);
            if (n < 0 && errno == EINTR) continue;
            // the helper ended, and with it every stream: this process, too; the broker starts both again
            if (n <= 0) _exit(1);
            int fd = -1;
            if (const cmsghdr* c = CMSG_FIRSTHDR(&h); c != nullptr && c->cmsg_type == SCM_RIGHTS) memcpy(&fd, CMSG_DATA(c), sizeof(fd));
            std::lock_guard lock(mLock);
            if (n == sizeof(in.msg) && in.msg.type == AHL_AUDIO_REPLY) {
                if (auto a = mAnswers.find(in.msg.id); a != mAnswers.end()) {
                    a->second.msg = in.msg;
                    a->second.fd = fd;
                    a->second.came = true;
                    fd = -1;
                }
            } else if (n == sizeof(in.devices) && in.devices.type == AHL_AUDIO_DEVICES && in.devices.count <= AHL_AUDIO_MAX_DEVICES) {
                mDevices.assign(in.devices.device, in.devices.device + in.devices.count);
                mNewDevices = true;
            }
            if (fd >= 0) close(fd);
            mCame.notify_all();
        }
    }

    std::mutex mLock;
    std::condition_variable mCame;
    bool mThere = false;
    uint32_t mLastId = 0;
    std::map<uint32_t, Answer> mAnswers;
    std::vector<ahl_audio_device> mDevices;
    bool mNewDevices = false;
};

template <typename T>
T load(const T& v) {
    return __atomic_load_n(&v, __ATOMIC_ACQUIRE);
}
}  // namespace

std::unique_ptr<PipeWireStream> PipeWireStream::open(bool isInput, uint32_t rate, uint32_t channels, uint32_t format,
                                                     uint32_t bufferFrames, const std::string& app, const std::string& device) {
    ahl_audio_msg m{};
    m.type = AHL_AUDIO_OPEN;
    m.is_input = isInput;
    m.rate = rate;
    m.channels = channels;
    m.format = format;
    m.buffer_frames = bufferFrames;
    if (app.size() >= sizeof(m.app) || device.size() >= sizeof(m.device)) return nullptr;
    memcpy(m.app, app.c_str(), app.size() + 1);
    memcpy(m.device, device.c_str(), device.size() + 1);
    int32_t fd = -1;
    if (!Helper::get().ask(&m, &fd) || m.status != 0 || fd < 0) {
        if (fd >= 0) close(fd);
        return nullptr;
    }
    std::unique_ptr<PipeWireStream> s(new PipeWireStream());
    s->mId = m.stream;
    s->mIsInput = isInput;
    s->mRate = rate;
    s->mStride = channels * (format == AHL_AUDIO_S16 ? 2 : format == AHL_AUDIO_S24_PACKED ? 3 : 4);
    s->mSize = m.size;
    void* p = mmap(nullptr, AHL_AUDIO_DATA + m.size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    close(fd);
    if (p == MAP_FAILED) return nullptr;
    s->mShared = static_cast<ahl_audio_shared*>(p);
    s->mData = static_cast<uint8_t*>(p) + AHL_AUDIO_DATA;
    return s;
}

PipeWireStream::~PipeWireStream() {
    ahl_audio_msg m{};
    m.type = AHL_AUDIO_CLOSE;
    m.stream = mId;
    Helper::get().ask(&m);
    if (mShared != nullptr) munmap(mShared, AHL_AUDIO_DATA + mSize);
}

uint32_t PipeWireStream::filled() const {
    const uint32_t n = mIsInput ? load(mShared->write) - mIndex : mIndex - load(mShared->read);
    return n <= mSize ? n : 0;
}

// until the graph's next cycle after the count wake, at most ns
void PipeWireStream::sleep(uint32_t wake, int64_t ns) {
    __atomic_store_n(&mShared->waiting, 1, __ATOMIC_SEQ_CST);
    const timespec t = {static_cast<time_t>(ns / kSecondNs), static_cast<long>(ns % kSecondNs)};
    syscall(SYS_futex, &mShared->wake, FUTEX_WAIT, wake, &t, nullptr, 0);   // returns at once if the count moved on
}

int32_t PipeWireStream::transfer(void* buf, uint32_t frames) {
    const uint32_t bytes = frames * mStride;
    uint32_t done = 0;
    int64_t since = 0;   // the time without progress: a second without a cycle, the sound server is gone
    while (done < bytes) {
        const uint32_t wake = __atomic_load_n(&mShared->wake, __ATOMIC_SEQ_CST);
        const uint32_t state = load(mShared->state);
        uint32_t n = std::min(mIsInput ? filled() : mSize - filled(), bytes - done);
        n -= n % mStride;
        if (state == AHL_AUDIO_BROKEN) return done > 0 ? static_cast<int32_t>(done / mStride) : -EPIPE;
        if (n == 0) {
            const int64_t now = monotonicNs();
            if (state == AHL_AUDIO_QUIET) {
                // nothing to record from (no microphone): silence at the stream's rate
                if (mQuietNs == 0 || now - mQuietNs > kSecondNs) mQuietNs = now;
                const int64_t until = mQuietNs + static_cast<int64_t>((bytes - done) / mStride) * kSecondNs / mRate;
                if (until > now) {
                    sleep(wake, until - now);
                    continue;
                }
                memset(static_cast<uint8_t*>(buf) + done, 0, bytes - done);
                mQuietNs = until;
                return static_cast<int32_t>(frames);
            }
            if (since == 0) since = now;
            if (now - since >= kSecondNs) return done > 0 ? static_cast<int32_t>(done / mStride) : -ETIMEDOUT;
            sleep(wake, since + kSecondNs - now);
            continue;
        }
        since = 0;
        const uint32_t at = mIndex % mSize, first = std::min(n, mSize - at);
        uint8_t* const b = static_cast<uint8_t*>(buf) + done;
        if (mIsInput) {
            mQuietNs = 0;
            memcpy(b, mData + at, first);
            memcpy(b + first, mData, n - first);
        } else {
            memcpy(mData + at, b, first);
            memcpy(mData, b + first, n - first);
        }
        mIndex += n;
        __atomic_store_n(mIsInput ? &mShared->read : &mShared->write, mIndex, __ATOMIC_RELEASE);
        done += n;
    }
    return static_cast<int32_t>(frames);
}

bool PipeWireStream::lastCycle(Cycle* cycle) const {
    for (;;) {   // (the helper's real-time thread writes it, once per cycle)
        const uint32_t seq = load(mShared->seq);
        if (seq == 0) return false;
        if ((seq & 1) != 0) {
            sched_yield();
            continue;
        }
        cycle->index = __atomic_load_n(&mShared->index, __ATOMIC_RELAXED);
        cycle->nowNs = __atomic_load_n(&mShared->now_ns, __ATOMIC_RELAXED);
        cycle->delay = __atomic_load_n(&mShared->delay, __ATOMIC_RELAXED);
        cycle->queued = __atomic_load_n(&mShared->queued, __ATOMIC_RELAXED);
        __atomic_thread_fence(__ATOMIC_ACQUIRE);
        if (__atomic_load_n(&mShared->seq, __ATOMIC_RELAXED) == seq) return true;
    }
}

int64_t PipeWireStream::delay() const {
    Cycle c;
    return filled() / mStride + (lastCycle(&c) ? c.delay : 0);
}

int32_t PipeWireStream::position(int64_t* pending, int64_t* nowNs) const {
    Cycle c;
    if (!lastCycle(&c)) return -EAGAIN;
    // the ring at that cycle; signed: a capture stream may have read on since
    const int32_t ring = static_cast<int32_t>(mIsInput ? c.index - mIndex : mIndex - c.index);
    *pending = std::max(ring, 0) / static_cast<int64_t>(mStride) + c.queued + c.delay;
    *nowNs = c.nowNs;
    return 0;
}

int32_t PipeWireStream::setActive(bool active) {
    ahl_audio_msg m{};
    m.type = AHL_AUDIO_ACTIVE;
    m.stream = mId;
    m.value = active;
    return Helper::get().ask(&m) ? m.status : -EPIPE;
}

void PipeWireStream::flush() {
    ahl_audio_msg m{};
    m.type = AHL_AUDIO_FLUSH;
    m.stream = mId;
    Helper::get().ask(&m);
    if (mIsInput) {
        mIndex = load(mShared->write);
        __atomic_store_n(&mShared->read, mIndex, __ATOMIC_RELEASE);
    }
}

int32_t pipeWireClock(uint32_t* quantum, uint32_t* rate) {
    ahl_audio_msg m{};
    m.type = AHL_AUDIO_CLOCK;
    if (!Helper::get().ask(&m)) return -ECONNREFUSED;
    *quantum = m.buffer_frames;
    *rate = m.rate;
    return m.status;
}

std::vector<ahl_audio_device> waitForDevices() {
    return Helper::get().waitForDevices();
}

}  // namespace aidl::android::hardware::audio::core::ahl

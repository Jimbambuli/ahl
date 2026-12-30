#define LOG_TAG "ahl-c2-vaapi"
#include "Vaapi.h"

#include <errno.h>
#include <log/log.h>
#include <poll.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <unistd.h>

#include <chrono>
#include <thread>
#include <vector>

namespace ahl::codec2 {

namespace {

// An answer that takes longer does not come: the GPU's driver hangs. The codec process has time to start and to end itself (rust/vaapi_codec, LIMIT).
constexpr int32_t kControlLimitMs = 20000, kSessionLimitMs = 10000;

int32_t sendMsg(int32_t s, const ahl_vaapi_msg& m, int32_t fd) {
    iovec io = {const_cast<ahl_vaapi_msg*>(&m), sizeof m};
    union { char buf[CMSG_SPACE(sizeof(int32_t))]; cmsghdr align; } c = {};
    msghdr h = {};
    h.msg_iov = &io;
    h.msg_iovlen = 1;
    if (fd >= 0) {
        h.msg_control = c.buf;
        h.msg_controllen = sizeof c.buf;
        cmsghdr* cm = CMSG_FIRSTHDR(&h);
        cm->cmsg_level = SOL_SOCKET;
        cm->cmsg_type = SCM_RIGHTS;
        cm->cmsg_len = CMSG_LEN(sizeof(int32_t));
        memcpy(CMSG_DATA(cm), &fd, sizeof(int32_t));
    }
    return sendmsg(s, &h, MSG_NOSIGNAL) == static_cast<ssize_t>(sizeof m) ? 0 : -EPIPE;
}

// -ETIMEDOUT: none came within limitMs
int32_t recvMsg(int32_t s, ahl_vaapi_msg* m, int32_t* fd, int32_t limitMs) {
    if (fd != nullptr) *fd = -1;
    pollfd p = {.fd = s, .events = POLLIN, .revents = 0};
    const auto end = std::chrono::steady_clock::now() + std::chrono::milliseconds(limitMs);
    for (int32_t left = limitMs;;) {
        const int32_t n = poll(&p, 1, left);
        if (n > 0) break;
        if (n < 0 && errno != EINTR) return -EPIPE;
        left = static_cast<int32_t>(std::chrono::ceil<std::chrono::milliseconds>(end - std::chrono::steady_clock::now()).count());
        if (left <= 0) return -ETIMEDOUT;
    }
    iovec io = {m, sizeof *m};
    union { char buf[CMSG_SPACE(sizeof(int32_t))]; cmsghdr align; } c;
    msghdr h = {};
    h.msg_iov = &io;
    h.msg_iovlen = 1;
    h.msg_control = c.buf;
    h.msg_controllen = sizeof c.buf;
    const ssize_t n = recvmsg(s, &h, MSG_CMSG_CLOEXEC);
    for (cmsghdr* cm = CMSG_FIRSTHDR(&h); cm != nullptr; cm = CMSG_NXTHDR(&h, cm)) {
        if (cm->cmsg_level != SOL_SOCKET || cm->cmsg_type != SCM_RIGHTS) continue;
        int32_t got;
        memcpy(&got, CMSG_DATA(cm), sizeof(int32_t));
        if (fd != nullptr) *fd = got; else close(got);
    }
    return n == static_cast<ssize_t>(sizeof *m) ? 0 : -EPIPE;
}

}  // namespace

VaapiControl& VaapiControl::get() {
    static VaapiControl* c = new VaapiControl;
    return *c;
}

VaapiControl::VaapiControl() {
    ahl_vaapi_msg m = {};
    m.type = AHL_VAAPI_PROBE;
    if (ask(&m, nullptr) != 0) {
        ALOGE("no VA-API helper at fd %d: no hardware codecs", AHL_VAAPI_FD);
        return;
    }
    mKinds = static_cast<uint32_t>(m.status);
    ALOGI("VA-API helper: mask 0x%x", mKinds);
    // the helper's end is this process's at once, not at the next codec's request, which would fail with it
    if (mKinds != 0u) std::thread(watch).detach();
}

void VaapiControl::watch() {
    pollfd p = {.fd = AHL_VAAPI_FD, .events = 0, .revents = 0};   // (POLLHUP is always told)
    while (poll(&p, 1, -1) < 0 && errno == EINTR) {}
    ALOGE("the VA-API helper ended");
    _exit(1);
}

int32_t VaapiControl::ask(ahl_vaapi_msg* m, int32_t* fd) {
    const ahl_vaapi_msg request = *m;
    // twice: the codec process may have been lost before it took this request, or without one
    for (uint32_t i = 0; i < 2u; i++) {
        *m = request;
        m->tag = ++mTag;
        int32_t r = sendMsg(AHL_VAAPI_FD, *m, -1);
        while (r == 0 && (r = recvMsg(AHL_VAAPI_FD, m, fd, kControlLimitMs)) == 0) {
            if (m->type == AHL_VAAPI_LOST) break;
            if (m->type == AHL_VAAPI_DONE && m->tag == mTag) return 0;
            if (fd != nullptr && *fd >= 0) close(*fd);
        }
        if (r == -ETIMEDOUT) {
            ALOGE("the codec process does not answer");
            return r;
        }
        if (r != 0) {
            // the helper is gone after it offered codecs: this process, too; the broker starts both again
            if (mKinds != 0u) {
                ALOGE("the VA-API helper ended");
                _exit(1);
            }
            return r;
        }
        ALOGE("the codec process was lost");
    }
    return -EPIPE;
}

int32_t VaapiControl::open(uint32_t kind, bool encoder) {
    std::lock_guard<std::mutex> l(mLock);
    if (mOpen[encoder] >= (encoder ? AHL_VAAPI_MAX_ENCODERS : AHL_VAAPI_MAX_DECODERS)) return -ENOSPC;
    ahl_vaapi_msg m = {};
    m.type = AHL_VAAPI_OPEN;
    m.status = static_cast<int32_t>(kind);
    m.flags = encoder ? AHL_VAAPI_FLAG_OPEN_ENCODER : 0u;
    int32_t fd = -1;
    int32_t r = ask(&m, &fd);
    if (r == 0 && m.status < 0) r = m.status;
    if (r == 0 && fd < 0) r = -EPROTO;
    if (r != 0 && fd >= 0) close(fd);
    if (r == 0) mOpen[encoder]++;
    return r != 0 ? r : fd;
}

void VaapiControl::closed(bool encoder) {
    std::lock_guard<std::mutex> l(mLock);
    mOpen[encoder]--;
}

bool VaapiControl::encoderLimits(uint32_t kind, Limits* out) {
    if (kind >= AHL_VAAPI_KINDS || (mKinds >> (AHL_VAAPI_ENCODES + kind) & 1u) == 0u) return false;
    std::lock_guard<std::mutex> l(mLock);
    if (!mLimitsKnown[kind]) {
        ahl_vaapi_msg m = {};
        m.type = AHL_VAAPI_LIMITS;
        m.status = static_cast<int32_t>(kind);
        if (ask(&m, nullptr) == 0 && m.status == 0) {
            mLimitsKnown[kind] = true;
            mLimits[kind] = {m.width, m.height, m.max_width, m.max_height};
            ALOGI("encoder of kind %u: %ux%u to %ux%u", kind, m.width, m.height, m.max_width, m.max_height);
        } else {
            ALOGE("no picture sizes of the encoder of kind %u", kind);
        }
    }
    *out = mLimits[kind];
    return out->maxWidth != 0u;
}

VaapiSession::VaapiSession(uint32_t kind, bool encoder) : mEncoder(encoder) {
    const int32_t fd = VaapiControl::get().open(kind, encoder);
    if (fd < 0) {
        mError = fd;
        ALOGE("no VA-API %s session for kind %u: %s", encoder ? "encoder" : "decoder", kind, strerror(-fd));
    } else {
        mSock = fd;
    }
}

VaapiSession::~VaapiSession() {
    if (mInputMap != nullptr) munmap(mInputMap, mInputSize);
    if (mInput >= 0) close(mInput);
    if (mSock >= 0) {
        close(mSock);
        VaapiControl::get().closed(mEncoder);
    }
}

int32_t VaapiSession::receive(ahl_vaapi_msg* m, int32_t* fd) {
    const int32_t r = recvMsg(mSock, m, fd, kSessionLimitMs);
    if (r == -ETIMEDOUT) {
        ALOGE("the %s does not answer: its session ends", mEncoder ? "encoder" : "decoder");
        shutdown(mSock, SHUT_RDWR);   // a late answer would be the next request's
    }
    return r;
}

int32_t VaapiSession::ensureInput(uint32_t size) {
    if (size <= mInputSize) return 0;
    const uint32_t capacity = (size + (1u << 20) - 1u) & ~((1u << 20) - 1u);   // whole MiB
    const int32_t fd = memfd_create("ahl-c2-input", MFD_CLOEXEC);
    if (fd < 0 || ftruncate(fd, capacity) != 0) {
        if (fd >= 0) close(fd);
        return -ENOMEM;
    }
    void* map = mmap(nullptr, capacity, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (map == MAP_FAILED) {
        close(fd);
        return -ENOMEM;
    }
    if (mInputMap != nullptr) munmap(mInputMap, mInputSize);
    if (mInput >= 0) close(mInput);
    mInput = fd;
    mInputMap = static_cast<uint8_t*>(map);
    mInputSize = capacity;
    ahl_vaapi_msg m = {};
    m.type = AHL_VAAPI_INPUT;
    m.size = capacity;
    return sendMsg(mSock, m, mInput);
}

int32_t VaapiSession::decode(const uint8_t* data, uint32_t size, uint64_t tag, bool eos, std::vector<Picture>* out,
                             uint32_t* delay) {
    if (mSock < 0) return -EPIPE;
    if (int32_t r = ensureInput(size); r != 0) return r;
    if (size > 0) memcpy(mInputMap, data, size);
    ahl_vaapi_msg m = {};
    m.type = AHL_VAAPI_DECODE;
    m.size = size;
    m.tag = tag;
    m.flags = eos ? AHL_VAAPI_FLAG_EOS : 0u;
    if (int32_t r = sendMsg(mSock, m, -1); r != 0) return r;
    for (;;) {
        if (int32_t r = receive(&m, nullptr); r != 0) return r;
        if (m.type == AHL_VAAPI_DONE) {
            if (delay != nullptr && (m.flags & AHL_VAAPI_FLAG_DONE_DELAY) != 0u) *delay = m.size;
            return m.status;
        }
        if (m.type != AHL_VAAPI_FRAME) return -EPROTO;
        out->push_back({m.id, m.width, m.height, m.tag, (m.flags & AHL_VAAPI_FLAG_FRAME_10BIT) != 0u,
                        {m.primaries, m.transfer, m.matrix, m.range}, m.hdr});
    }
}

int32_t VaapiSession::output(const Picture& p, int32_t fd, const uint32_t offset[2], const uint32_t pitch[2], bool p010) {
    if (mSock < 0) return -EPIPE;
    ahl_vaapi_msg m = {};
    m.type = AHL_VAAPI_OUTPUT;
    m.id = p.id;
    m.width = p.width;
    m.height = p.height;
    m.flags = p010 ? AHL_VAAPI_FLAG_OUTPUT_P010 : 0u;
    for (uint32_t i = 0; i < 2u; i++) {
        m.offset[i] = offset[i];
        m.pitch[i] = pitch[i];
    }
    if (int32_t r = sendMsg(mSock, m, fd); r != 0) return r;
    if (int32_t r = receive(&m, nullptr); r != 0) return r;
    return m.type == AHL_VAAPI_DONE ? m.status : -EPROTO;
}

void VaapiSession::drop(const Picture& p) {
    if (mSock < 0) return;
    ahl_vaapi_msg m = {};
    m.type = AHL_VAAPI_OUTPUT;
    m.id = p.id;
    sendMsg(mSock, m, -1);
}

int32_t VaapiSession::flush() {
    if (mSock < 0) return -EPIPE;
    ahl_vaapi_msg m = {};
    m.type = AHL_VAAPI_FLUSH;
    if (int32_t r = sendMsg(mSock, m, -1); r != 0) return r;
    if (int32_t r = receive(&m, nullptr); r != 0) return r;
    return m.type == AHL_VAAPI_DONE ? m.status : -EPROTO;
}

int32_t VaapiSession::encode(const Input* in, uint64_t tag, uint32_t flags, std::vector<Packet>* out) {
    if (mSock < 0) return -EPIPE;
    ahl_vaapi_msg m = {};
    m.type = AHL_VAAPI_ENCODE;
    m.tag = tag;
    m.flags = flags;
    if (in != nullptr) {
        m.fourcc = in->fourcc;
        m.width = in->width;
        m.height = in->height;
        for (uint32_t i = 0; i < 3u; i++) {
            m.offset[i] = in->offset[i];
            m.pitch[i] = in->pitch[i];
        }
        m.bitrate = in->bitrate;
        m.rate = in->rate;
        m.gop = in->gop;
        m.rate_num = in->rateNum;
        m.rate_den = in->rateDen;
        m.profile = in->profile;
        m.level = in->level;
        m.qp = in->qp;
        m.primaries = in->colour.primaries;
        m.transfer = in->colour.transfer;
        m.matrix = in->colour.matrix;
        m.range = in->colour.range;
    }
    if (int32_t r = sendMsg(mSock, m, in != nullptr ? in->fd : -1); r != 0) return r;
    for (;;) {
        int32_t fd = -1;
        if (int32_t r = receive(&m, &fd); r != 0) return r;
        if (m.type == AHL_VAAPI_DONE) return m.status;
        if (m.type != AHL_VAAPI_PACKET || fd < 0) {
            if (fd >= 0) close(fd);
            return -EPROTO;
        }
        Packet p{std::vector<uint8_t>(m.size), m.tag, m.flags};
        const bool ok = m.size == 0 || pread(fd, p.data.data(), m.size, 0) == static_cast<ssize_t>(m.size);
        close(fd);
        if (!ok) return -EIO;
        out->push_back(std::move(p));
    }
}

}  // namespace ahl::codec2

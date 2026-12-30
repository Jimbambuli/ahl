#include "UinputNodes.h"

#include <EventHub.h>
#include <android-base/logging.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/uinput.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <utils/Timers.h>

#include <algorithm>
#include <array>
#include <cstring>
#include <thread>
#include <vector>

namespace android {
namespace {

UinputNodes* gNodes = nullptr;

template <size_t COUNT>
struct Bits {
    uint64_t words[(COUNT + 63) / 64] = {};
    bool get(uint32_t i) const { return i < COUNT && (words[i / 64] >> (i % 64) & 1) != 0; }
    bool set(uint32_t i, bool on = true) {
        if (i >= COUNT) return false;
        const uint64_t bit = uint64_t{1} << (i % 64);
        words[i / 64] = on ? words[i / 64] | bit : words[i / 64] & ~bit;
        return true;
    }
    int copy(void* to, size_t size) const {   // as the kernel's bits_to_user
        const size_t n = std::min(size, sizeof(words));
        memcpy(to, words, n);
        return static_cast<int>(n);
    }
};

int copy(const std::string& s, void* to, size_t size) {   // as the kernel's str_to_user
    if (s.empty()) return -ENOENT;
    const size_t n = std::min(size, s.size() + 1);
    memcpy(to, s.c_str(), n);
    return static_cast<int>(n);
}

// the input core's input_defuzz_abs_event
int32_t defuzz(int32_t value, int32_t old, int32_t fuzz) {
    if (fuzz == 0) return value;
    const int64_t d = std::abs(int64_t{value} - old), f = fuzz;
    if (d < f / 2) return old;
    if (d < f) return static_cast<int32_t>((int64_t{old} * 3 + value) / 4);
    if (d < f * 2) return static_cast<int32_t>((int64_t{old} + value) / 2);
    return value;
}

constexpr uint32_t kMtAxes = ABS_MT_TOOL_Y - ABS_MT_TOUCH_MAJOR + 1;   // the axes a slot has (ABS_MT_FIRST ... ABS_MT_LAST)
constexpr bool mtAxis(uint32_t code) { return code >= ABS_MT_TOUCH_MAJOR && code <= ABS_MT_TOOL_Y; }
constexpr size_t kFrame = 128;   // events a packet to EventHub has at most (it reads 256)

} // namespace

struct UinputNodes::Node {
    base::unique_fd client;       // the process that made the device
    base::unique_fd relay, hub;   // EventHub's events: this object's end and the one it opens (duplicates of it)
    ino_t ino = 0;                // hub's
    bool created = false, dropped = false;
    std::string name, phys;
    input_id id = {};
    Bits<EV_CNT> ev;
    Bits<KEY_CNT> key, keyState;
    Bits<REL_CNT> rel;
    Bits<ABS_CNT> abs;
    Bits<MSC_CNT> msc;
    Bits<SW_CNT> sw, swState;
    Bits<LED_CNT> led, ledState;
    Bits<SND_CNT> snd;
    Bits<FF_CNT> ff;
    Bits<INPUT_PROP_CNT> prop;
    std::array<input_absinfo, ABS_CNT> axes = {};
    int32_t slot = 0;
    std::vector<std::array<int32_t, kMtAxes>> slots;
    std::vector<input_event> frame;   // up to its SYN_REPORT, as evdev shows it
    int16_t effects = 0;

    // uinput_ioctl_handler before the device is there; 0 or a negative errno
    int configure(uint32_t request, const void* data, size_t size) {
        int32_t bit = -1;
        if (size == sizeof(bit)) memcpy(&bit, data, sizeof(bit));
        const auto i = static_cast<uint32_t>(bit);
        switch (request) {
            case UI_SET_EVBIT: return ev.set(i) ? 0 : -EINVAL;
            case UI_SET_KEYBIT: return key.set(i) ? 0 : -EINVAL;
            case UI_SET_RELBIT: return rel.set(i) ? 0 : -EINVAL;
            case UI_SET_ABSBIT: return abs.set(i) ? 0 : -EINVAL;
            case UI_SET_MSCBIT: return msc.set(i) ? 0 : -EINVAL;
            case UI_SET_LEDBIT: return led.set(i) ? 0 : -EINVAL;
            case UI_SET_SNDBIT: return snd.set(i) ? 0 : -EINVAL;
            case UI_SET_FFBIT: return ff.set(i) ? 0 : -EINVAL;
            case UI_SET_SWBIT: return sw.set(i) ? 0 : -EINVAL;
            case UI_SET_PROPBIT: return prop.set(i) ? 0 : -EINVAL;
            case UI_SET_PHYS: phys.assign(static_cast<const char*>(data), strnlen(static_cast<const char*>(data), size)); return 0;
            case UI_DEV_SETUP: {
                uinput_setup s;
                if (size != sizeof(s)) return -EINVAL;
                memcpy(&s, data, sizeof(s));
                if (s.name[0] == '\0') return -EINVAL;
                id = s.id;
                name.assign(s.name, strnlen(s.name, sizeof(s.name)));
                return 0;
            }
            case UI_ABS_SETUP: {
                uinput_abs_setup s;
                if (size != sizeof(s)) return -EINVAL;
                memcpy(&s, data, sizeof(s));
                if (!abs.set(s.code)) return -ERANGE;
                axes[s.code] = s.absinfo;
                return 0;
            }
        }
        return -EINVAL;
    }

    // uinput_create_device
    int create() {
        if (name.empty()) return -EINVAL;
        if (ev.get(EV_ABS)) {
            for (uint32_t i = 0; i < ABS_CNT; i++)
                if (abs.get(i) && axes[i].minimum > axes[i].maximum) return -EINVAL;
            if (abs.get(ABS_MT_SLOT)) {
                if (axes[ABS_MT_SLOT].maximum < 0 || axes[ABS_MT_SLOT].maximum >= 100) return -EINVAL;
                slots.assign(static_cast<size_t>(axes[ABS_MT_SLOT].maximum) + 1, {});
                for (auto& s : slots) s[ABS_MT_TRACKING_ID - ABS_MT_TOUCH_MAJOR] = -1;
            }
        }
        int s[2];
        if (socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC | SOCK_NONBLOCK, 0, s) != 0) return -errno;
        relay.reset(s[0]);
        hub.reset(s[1]);
        struct stat st;
        if (fstat(hub.get(), &st) != 0) return -errno;
        ino = st.st_ino;
        ev.set(EV_SYN);
        created = true;
        return 0;
    }

    // input_event: what the input core passes on, with its state
    void event(input_event e) {
        const nsecs_t now = systemTime(SYSTEM_TIME_MONOTONIC);
        const nsecs_t at = seconds_to_nanoseconds(e.input_event_sec) + microseconds_to_nanoseconds(e.input_event_usec);
        if (at <= 0 || at > now || now - at > seconds_to_nanoseconds(10)) {   // (uinput's is_valid_timestamp)
            e.input_event_sec = static_cast<decltype(e.input_event_sec)>(now / 1000000000);
            e.input_event_usec = static_cast<decltype(e.input_event_usec)>(now % 1000000000 / 1000);
        }
        if (!ev.get(e.type)) return;
        switch (e.type) {
            case EV_SYN:
                if (e.code == SYN_REPORT) {
                    if (frame.empty()) return;
                    frame.push_back(e);
                    flush();
                    return;
                }
                break;
            case EV_KEY:
                if (!key.get(e.code)) return;
                if (e.value == 2) break;   // a repeat
                if (keyState.get(e.code) == (e.value != 0)) return;
                keyState.set(e.code, e.value != 0);
                break;
            case EV_SW:
                if (!sw.get(e.code) || swState.get(e.code) == (e.value != 0)) return;
                swState.set(e.code, e.value != 0);
                break;
            case EV_REL:
                if (!rel.get(e.code) || e.value == 0) return;
                break;
            case EV_ABS:
                if (!abs.get(e.code) || !axis(e)) return;
                break;
            case EV_MSC:
                if (!msc.get(e.code)) return;
                break;
            default: return;
        }
        frame.push_back(e);
        if (frame.size() >= kFrame - 1) {   // (the kernel ends a full frame so: its last SYN_REPORT may come alone, and is dropped)
            e.type = EV_SYN;
            e.code = SYN_REPORT;
            e.value = 0;
            frame.push_back(e);
            flush();
        }
    }

    // input_handle_abs_event: whether the axis changed
    bool axis(input_event& e) {
        if (e.code == ABS_MT_SLOT) {   // told with the next change in it
            if (!slots.empty() && e.value >= 0 && static_cast<size_t>(e.value) < slots.size()) slot = e.value;
            return false;
        }
        if (mtAxis(e.code) && slots.empty()) return true;   // the protocol without slots
        int32_t& old = mtAxis(e.code) ? slots[static_cast<size_t>(slot)][e.code - ABS_MT_TOUCH_MAJOR] : axes[e.code].value;
        e.value = defuzz(e.value, old, axes[e.code].fuzz);
        if (e.value == old) return false;
        old = e.value;
        if (mtAxis(e.code) && axes[ABS_MT_SLOT].value != slot) {
            axes[ABS_MT_SLOT].value = slot;
            input_event s = e;
            s.code = ABS_MT_SLOT;
            s.value = slot;
            frame.push_back(s);
        }
        return true;
    }

    void flush() {
        if (dropped) {   // as evdev when its reader was too slow
            input_event lost[2] = {frame.back(), frame.back()};
            lost[0].type = lost[1].type = EV_SYN;
            lost[0].code = SYN_DROPPED;
            lost[1].code = SYN_REPORT;
            lost[0].value = lost[1].value = 0;
            dropped = send(relay.get(), lost, sizeof(lost), MSG_NOSIGNAL | MSG_DONTWAIT) < 0;
        }
        if (!dropped) dropped = send(relay.get(), frame.data(), frame.size() * sizeof(input_event), MSG_NOSIGNAL | MSG_DONTWAIT) < 0;
        frame.clear();
    }

    // evdev_do_ioctl: the result, or a negative errno
    int answer(uint32_t request, void* arg) {
        const uint32_t nr = _IOC_NR(request), size = _IOC_SIZE(request);
        if (_IOC_TYPE(request) != 'E') return -ENOTTY;
        if (request == EVIOCSFF) {
            auto* effect = static_cast<ff_effect*>(arg);
            if (!ff.get(effect->type)) return -EINVAL;
            if (effect->id < 0) effect->id = effects++;
            return 0;
        }
        if (request == EVIOCSREP || request == EVIOCRMFF || request == EVIOCGRAB) return 0;
        if (request == EVIOCSCLOCKID) return *static_cast<const int*>(arg) == CLOCK_MONOTONIC ? 0 : -EINVAL;
        if (_IOC_DIR(request) != _IOC_READ) return -EINVAL;
        if (nr >= _IOC_NR(EVIOCGABS(0)) && nr < _IOC_NR(EVIOCGABS(0)) + ABS_CNT) {
            const uint32_t code = nr - _IOC_NR(EVIOCGABS(0));
            if (!abs.get(code)) return -EINVAL;
            memcpy(arg, &axes[code], std::min<size_t>(size, sizeof(input_absinfo)));
            return 0;
        }
        switch (nr) {
            case _IOC_NR(EVIOCGVERSION): *static_cast<int*>(arg) = EV_VERSION; return 0;
            case _IOC_NR(EVIOCGID): *static_cast<input_id*>(arg) = id; return 0;
            case _IOC_NR(EVIOCGNAME(0)): return copy(name, arg, size);
            case _IOC_NR(EVIOCGPHYS(0)): return copy(phys, arg, size);
            case _IOC_NR(EVIOCGUNIQ(0)): return -ENOENT;
            case _IOC_NR(EVIOCGPROP(0)): return prop.copy(arg, size);
            case _IOC_NR(EVIOCGKEY(0)): return keyState.copy(arg, size);
            case _IOC_NR(EVIOCGLED(0)): return ledState.copy(arg, size);
            case _IOC_NR(EVIOCGSW(0)): return swState.copy(arg, size);
            case _IOC_NR(EVIOCGBIT(0, 0)): return ev.copy(arg, size);
            case _IOC_NR(EVIOCGBIT(EV_KEY, 0)): return key.copy(arg, size);
            case _IOC_NR(EVIOCGBIT(EV_REL, 0)): return rel.copy(arg, size);
            case _IOC_NR(EVIOCGBIT(EV_ABS, 0)): return abs.copy(arg, size);
            case _IOC_NR(EVIOCGBIT(EV_MSC, 0)): return msc.copy(arg, size);
            case _IOC_NR(EVIOCGBIT(EV_SW, 0)): return sw.copy(arg, size);
            case _IOC_NR(EVIOCGBIT(EV_LED, 0)): return led.copy(arg, size);
            case _IOC_NR(EVIOCGBIT(EV_SND, 0)): return snd.copy(arg, size);
            case _IOC_NR(EVIOCGBIT(EV_FF, 0)): return ff.copy(arg, size);
            case _IOC_NR(EVIOCGMTSLOTS(0)): {   // the axis, then its value in each slot
                auto* values = static_cast<int32_t*>(arg);
                if (size < sizeof(int32_t) || slots.empty() || !mtAxis(static_cast<uint32_t>(values[0]))) return -EINVAL;
                const uint32_t code = static_cast<uint32_t>(values[0]) - ABS_MT_TOUCH_MAJOR;
                for (size_t i = 0; i < slots.size() && i < size / sizeof(int32_t) - 1; i++) values[i + 1] = slots[i][code];
                return 0;
            }
        }
        return -EINVAL;
    }

    // what EventHub writes to the device (LEDs, force feedback): to the process that made it
    void written() {
        input_event e;
        while (recv(relay.get(), &e, sizeof(e), MSG_DONTWAIT) == sizeof(e)) {
            if (!ev.get(e.type)) continue;
            if (e.type == EV_LED) {
                if (!led.get(e.code) || ledState.get(e.code) == (e.value != 0)) continue;
                ledState.set(e.code, e.value != 0);
            }
            (void)send(client.get(), &e, sizeof(e), MSG_NOSIGNAL | MSG_DONTWAIT);
        }
    }
};

UinputNodes::UinputNodes(const char* socketPath, Told created, Told gone) : mCreated(std::move(created)), mGone(std::move(gone)) {
    sockaddr_un a{.sun_family = AF_UNIX};
    strncpy(a.sun_path, socketPath, sizeof(a.sun_path) - 1);
    unlink(socketPath);
    mListen.reset(socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC | SOCK_NONBLOCK, 0));
    if (bind(mListen.get(), reinterpret_cast<sockaddr*>(&a), sizeof(a)) != 0 || listen(mListen.get(), 16) != 0) {
        PLOG(ERROR) << "uinput: " << socketPath << ": no input devices made by processes";
        return;
    }
    gNodes = this;
    EventHub::setNodeOps({.open = open, .ioctl = ioctl});
    std::thread([this] { run(); }).detach();   // for the life of the process, as the reader
}

bool UinputNodes::has(const std::string& path) const {
    std::scoped_lock l(mLock);
    return mNodes.count(path) != 0;
}

int UinputNodes::open(const char* path) {
    std::scoped_lock l(gNodes->mLock);
    const auto it = gNodes->mNodes.find(path);
    if (it == gNodes->mNodes.end() || !it->second->created) return -1;
    input_event old[kFrame];   // from before this opening
    while (recv(it->second->hub.get(), old, sizeof(old), MSG_DONTWAIT) > 0) { }
    return fcntl(it->second->hub.get(), F_DUPFD_CLOEXEC, 3);
}

bool UinputNodes::ioctl(int fd, unsigned int request, void* arg, int* result) {
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISSOCK(st.st_mode)) return false;
    std::scoped_lock l(gNodes->mLock);
    for (const auto& [path, n] : gNodes->mNodes) {
        if (!n->created || n->ino != st.st_ino) continue;
        *result = n->answer(request, arg);
        if (*result < 0) {
            errno = -*result;
            *result = -1;
        }
        return true;
    }
    return false;
}

bool UinputNodes::take(const std::string& path, Node& n) {
    union {
        struct { uint32_t request; uint8_t data[252]; } r;
        input_event events[10];
    } m;
    const ssize_t got = recv(n.client.get(), &m, sizeof(m), MSG_DONTWAIT);
    if (got < 0) return errno == EAGAIN || errno == EINTR;
    if (got == 0) return false;
    const auto size = static_cast<size_t>(got);
    int32_t error = 0;
    {
        std::scoped_lock l(mLock);
        if (n.created) {
            for (size_t i = 0; i < size / sizeof(input_event); i++) n.event(m.events[i]);
            return true;
        }
        if (size < sizeof(m.r.request)) return false;
        error = m.r.request == UI_DEV_CREATE ? n.create() : n.configure(m.r.request, m.r.data, size - sizeof(m.r.request));
    }
    if (n.created) {
        LOG(INFO) << "uinput: \"" << n.name << "\" at " << (n.phys.empty() ? "no place" : n.phys) << " is " << path;
        mCreated(path);
    }
    return send(n.client.get(), &error, sizeof(error), MSG_NOSIGNAL | MSG_DONTWAIT) == sizeof(error);   // one that reads no answers is dropped
}

void UinputNodes::run() {
    uint32_t count = 0;
    bool full = false;   // no descriptor for the next client: it waits a second, its readiness would not
    for (;;) {
        std::vector<std::pair<std::string, std::shared_ptr<Node>>> nodes;
        {
            std::scoped_lock l(mLock);
            nodes.assign(mNodes.begin(), mNodes.end());
        }
        std::vector<pollfd> p = {{full ? -1 : mListen.get(), POLLIN, 0}};
        for (const auto& [path, n] : nodes) {
            p.push_back({n->client.get(), POLLIN, 0});
            p.push_back({n->created ? n->relay.get() : -1, POLLIN, 0});
        }
        if (poll(p.data(), p.size(), full ? 1000 : -1) < 0) continue;
        full = false;
        for (size_t i = 0; i < nodes.size(); i++) {
            const auto& [path, n] = nodes[i];
            if (p[2 * i + 2].revents != 0) {
                std::scoped_lock l(mLock);
                n->written();
            }
            if (p[2 * i + 1].revents == 0 || take(path, *n)) continue;
            {
                std::scoped_lock l(mLock);
                mNodes.erase(path);
                n->relay.reset();   // EventHub reads the end after the last events
                n->hub.reset();
            }
            if (n->created) {
                LOG(INFO) << "uinput: \"" << n->name << "\" went (" << path << ")";
                mGone(path);
            }
        }
        if (p[0].revents & POLLIN) {
            auto n = std::make_shared<Node>();
            n->client.reset(accept4(mListen.get(), nullptr, nullptr, SOCK_CLOEXEC));
            full = !n->client.ok() && (errno == EMFILE || errno == ENFILE);
            std::scoped_lock l(mLock);
            if (n->client.ok()) mNodes.emplace("uinput/" + std::to_string(count++), std::move(n));
        }
    }
}

} // namespace android

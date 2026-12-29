#include "WaylandFrameComposer.h"

#include "WaylandState.h"

#include <android-base/properties.h>
#include <fcntl.h>
#include <inttypes.h>
#include <linux/dma-buf.h>
#include <linux/sockios.h>
#include <poll.h>
#include <sync/sync.h>
#include <sys/ioctl.h>
#include <sys/un.h>
#include <unistd.h>

#include <chrono>
#include <cstdlib>
#include <thread>
#include <tuple>

#ifndef DMA_BUF_IOCTL_EXPORT_SYNC_FILE   // Linux 6.0 uapi, if the headers are older
struct dma_buf_export_sync_file {
    __u32 flags;
    __s32 fd;
};
#define DMA_BUF_IOCTL_EXPORT_SYNC_FILE _IOWR(DMA_BUF_BASE, 2, struct dma_buf_export_sync_file)
#endif

namespace aidl::android::hardware::graphics::composer3::impl {

namespace {

// a task without layers for this long is hidden, not between two of its frames: Android hides a living task (moved to the
// back, the home screen in front), or removes it ("removed" comes then). Other tasks above it on the display do not hide it:
// SurfaceFlinger covers a layer by its own task's only (frameworks/native the-windows-a-host-shows-tasks-in)
constexpr int64_t kGoneAfterNs = 500000000;
// a task with layers waits for the broker's word on it (ahl.DesktopTasks tells "app" or "home" as soon as Android knows the
// task's kind, and every task when the bridge connects); none in this time is an error in the log, the task stays without a
// window until it comes. The bridge connects every 500 ms (loop), the broker tells within milliseconds; one second covers a
// connection made after the task's first frame and a broker busy at boot
constexpr int64_t kToldWithinNs = 1000000000;

}  // namespace

// The display's dpi is its density (set before the composer starts), as AOSP has it for a display of unknown size
// (DisplayDeviceInfo.setAssumedDensityForExternalDisplay): the one display is on outputs of any size
int32_t displayDpi() {
    static const int32_t dpi = ::android::base::GetIntProperty<int32_t>("ro.sf.lcd_density", kNoOpDpi, 1);
    return dpi;
}

namespace {

constexpr uint32_t kNoOpHz = 30;
constexpr int64_t kReconnectNs = 500000000, kReconnectMostNs = 10000000000, kReconnectQuietNs = 60000000000;   // WaylandFrameComposer::run
constexpr int64_t kHangLookNs = 50000000;   // while the compositor does not read: whether it does again
constexpr size_t kPlanesMost = 16;   // a window's layers the desktop composes, as a display's hardware has few planes: SurfaceFlinger the others
constexpr int64_t kFeedbackNs = 1000000000;   // a presentation feedback not answered in it: another is asked for

// the logical size and the refresh period (ns, 0: unknown) of the desktop's output (init), for the display finder
std::atomic<int32_t> gOutputWidth{0}, gOutputHeight{0};
std::atomic<int64_t> gOutputPeriod{0};

int32_t connectUnix(const std::string& path, int32_t type) {
    ::android::base::unique_fd fd(socket(AF_UNIX, type | SOCK_CLOEXEC, 0));
    sockaddr_un a{};
    a.sun_family = AF_UNIX;
    strncpy(a.sun_path, path.c_str(), sizeof(a.sun_path) - 1);
    if (!fd.ok() || connect(fd.get(), reinterpret_cast<sockaddr*>(&a), sizeof(a)) != 0) return -1;
    return fd.release();
}

void seatCapabilities(void* data, wl_seat* seat, uint32_t caps) {
    auto* st = static_cast<State*>(data);
    if ((caps & WL_SEAT_CAPABILITY_POINTER) && st->pointer == nullptr) {
        st->pointer = wl_seat_get_pointer(seat);
        wl_pointer_add_listener(st->pointer, &kPointer, st);
        st->takeGestures();
    }
    if ((caps & WL_SEAT_CAPABILITY_TOUCH) && st->touch == nullptr) st->takeTouch();
    if (!(caps & WL_SEAT_CAPABILITY_TOUCH) && st->touch != nullptr) {   // its points go with the source's touch screen
        wl_touch_release(st->touch);
        st->touch = nullptr;
        st->touches.clear();
        st->touchReport = st->heldTouch = false;
        st->seatTouch();
        ALOGI("hwc3-wayland: the seat has no touch");
    }
    if ((caps & WL_SEAT_CAPABILITY_KEYBOARD) && st->keyboard == nullptr) {
        st->keyboard = wl_seat_get_keyboard(seat);
        wl_keyboard_add_listener(st->keyboard, &kKeyboardL, st);
        st->seatFocus();   // from now on the keyboard's
    }
    // the seat lost its pointer or its keyboard (its last one went): the object is released, a new one is taken when the
    // seat has one again (wl_seat: a compositor need not send anything to the old one, Mutter does not)
    if (!(caps & WL_SEAT_CAPABILITY_POINTER) && st->pointer != nullptr) {   // as the pointer leaving the window
        if (st->two.on) st->fingersEnd("the seat lost its pointer");
        st->captureEnd("the seat lost its pointer", true);
        if (st->pinchGesture != nullptr) zwp_pointer_gesture_pinch_v1_destroy(st->pinchGesture);
        if (st->swipeGesture != nullptr) zwp_pointer_gesture_swipe_v1_destroy(st->swipeGesture);
        if (st->holdGesture != nullptr) zwp_pointer_gesture_hold_v1_destroy(st->holdGesture);
        st->pinchGesture = nullptr, st->swipeGesture = nullptr, st->holdGesture = nullptr;
        if (st->pointerTask != nullptr && st->band == 0) st->pointerOut();
        st->pointerTask = nullptr;
        st->band = 0;
        if (st->cursorShape != nullptr) wp_cursor_shape_device_v1_destroy(st->cursorShape);
        st->cursorShape = nullptr;
        wl_pointer_release(st->pointer);
        st->pointer = nullptr;
        ALOGI("hwc3-wayland: the seat has no pointer");
    }
    if (!(caps & WL_SEAT_CAPABILITY_KEYBOARD) && st->keyboard != nullptr) {   // the focus is the active window's until then,
                                                                              // as on a seat without a keyboard
        wl_keyboard_release(st->keyboard);
        st->keyboard = nullptr;
        {
            std::scoped_lock l(st->seatMu);
            st->keymapFd.reset();
            st->layoutGroup = 0;
        }
        st->seatKeymap();   // the source's keyboard goes
        st->keyboardTask = 0;
        st->keyboardFocus = false;
        st->seatFocus();
        ALOGI("hwc3-wayland: the seat has no keyboard");
    }
}
void seatName(void*, wl_seat*, const char*) {}
const wl_seat_listener kSeat = {seatCapabilities, seatName};

void global(void* data, wl_registry* r, uint32_t name, const char* iface, uint32_t version) {
    auto* st = static_cast<State*>(data);
    auto bind = [&](const wl_interface* i, uint32_t v) { return wl_registry_bind(r, name, i, std::min(version, v)); };
    if (!strncmp(iface, "org_kde_", 8)) st->kwin = true;
    if (!strcmp(iface, wl_compositor_interface.name)) {
        st->compositor = static_cast<wl_compositor*>(bind(&wl_compositor_interface, 4));
    } else if (!strcmp(iface, xdg_wm_base_interface.name)) {
        st->wm = static_cast<xdg_wm_base*>(bind(&xdg_wm_base_interface, 6));
        xdg_wm_base_add_listener(st->wm, &kWm, st);
    } else if (!strcmp(iface, wp_viewporter_interface.name)) {
        st->viewporter = static_cast<wp_viewporter*>(bind(&wp_viewporter_interface, 1));
    } else if (!strcmp(iface, zwp_linux_dmabuf_v1_interface.name)) {
        st->dmabuf = static_cast<zwp_linux_dmabuf_v1*>(bind(&zwp_linux_dmabuf_v1_interface, 3));
        zwp_linux_dmabuf_v1_add_listener(st->dmabuf, &kDmabuf, st);
    } else if (!strcmp(iface, wl_subcompositor_interface.name)) {
        st->subcompositor = static_cast<wl_subcompositor*>(bind(&wl_subcompositor_interface, 1));
    } else if (!strcmp(iface, wl_shm_interface.name)) {
        st->shm = static_cast<wl_shm*>(bind(&wl_shm_interface, 1));
        wl_shm_add_listener(st->shm, &kShm, st);
    } else if (!strcmp(iface, zxdg_decoration_manager_v1_interface.name)) {
        st->decorations = static_cast<zxdg_decoration_manager_v1*>(bind(&zxdg_decoration_manager_v1_interface, 1));
    } else if (!strcmp(iface, xdg_activation_v1_interface.name)) {
        st->activation = static_cast<xdg_activation_v1*>(bind(&xdg_activation_v1_interface, 1));
    } else if (!strcmp(iface, zxdg_exporter_v2_interface.name)) {
        st->exporter = static_cast<zxdg_exporter_v2*>(bind(&zxdg_exporter_v2_interface, 1));
    } else if (!strcmp(iface, zwlr_layer_shell_v1_interface.name)) {
        st->layerShell = static_cast<zwlr_layer_shell_v1*>(bind(&zwlr_layer_shell_v1_interface, 4));
    } else if (!strcmp(iface, xdg_session_manager_v1_interface.name)) {
        st->sessionManager = static_cast<xdg_session_manager_v1*>(bind(&xdg_session_manager_v1_interface, 1));
    } else if (!strcmp(iface, xdg_toplevel_icon_manager_v1_interface.name)) {
        st->icons = static_cast<xdg_toplevel_icon_manager_v1*>(bind(&xdg_toplevel_icon_manager_v1_interface, 1));
    } else if (!strcmp(iface, wp_color_representation_manager_v1_interface.name)) {
        st->colorReps = static_cast<wp_color_representation_manager_v1*>(bind(&wp_color_representation_manager_v1_interface, 1));
        wp_color_representation_manager_v1_add_listener(st->colorReps, &kColorReps, st);
    } else if (!strcmp(iface, wp_alpha_modifier_v1_interface.name)) {
        st->alphaModifier = static_cast<wp_alpha_modifier_v1*>(bind(&wp_alpha_modifier_v1_interface, 1));
    } else if (!strcmp(iface, wp_presentation_interface.name)) {
        st->presentation = static_cast<wp_presentation*>(bind(&wp_presentation_interface, 1));
        wp_presentation_add_listener(st->presentation, &kPresentation, st);
    } else if (!strcmp(iface, zxdg_output_manager_v1_interface.name)) {
        st->xdgOutputs = static_cast<zxdg_output_manager_v1*>(bind(&zxdg_output_manager_v1_interface, 2));
    } else if (!strcmp(iface, wl_output_interface.name)) {
        auto o = std::make_unique<State::Output>();
        o->st = st;
        o->global = name;
        o->wl = static_cast<wl_output*>(bind(&wl_output_interface, 2));
        wl_output_add_listener(o->wl, &kOutput, o.get());
        if (st->outputsKnown && st->xdgOutputs != nullptr) {   // plugged in later (init does this for those it found)
            o->xdg = zxdg_output_manager_v1_get_xdg_output(st->xdgOutputs, o->wl);
            zxdg_output_v1_add_listener(o->xdg, &kXdgOutput, o.get());
        }
        st->outputs.push_back(std::move(o));
    } else if (!strcmp(iface, wp_cursor_shape_manager_v1_interface.name)) {
        st->cursorShapes = static_cast<wp_cursor_shape_manager_v1*>(bind(&wp_cursor_shape_manager_v1_interface, 1));
    } else if (!strcmp(iface, zwp_text_input_manager_v3_interface.name)) {
        st->textInputs = static_cast<zwp_text_input_manager_v3*>(bind(&zwp_text_input_manager_v3_interface, 1));
    } else if (!strcmp(iface, wl_data_device_manager_interface.name)) {
        st->dataDevices = static_cast<wl_data_device_manager*>(bind(&wl_data_device_manager_interface, 3));
    } else if (!strcmp(iface, zwp_pointer_gestures_v1_interface.name)) {
        st->pointerGestures = static_cast<zwp_pointer_gestures_v1*>(bind(&zwp_pointer_gestures_v1_interface, 3));   // 3: hold
        st->takeGestures();
    } else if (!strcmp(iface, zwp_pointer_constraints_v1_interface.name)) {
        st->pointerConstraints = static_cast<zwp_pointer_constraints_v1*>(bind(&zwp_pointer_constraints_v1_interface, 1));
    } else if (!strcmp(iface, zwp_relative_pointer_manager_v1_interface.name)) {
        st->relativePointers = static_cast<zwp_relative_pointer_manager_v1*>(bind(&zwp_relative_pointer_manager_v1_interface, 1));
    } else if (!strcmp(iface, wl_seat_interface.name) && st->seat == nullptr) {
        st->seat = static_cast<wl_seat*>(bind(&wl_seat_interface, 8));   // 8: axis_value120
        wl_seat_add_listener(st->seat, &kSeat, st);
    }
}
void globalRemove(void* data, wl_registry*, uint32_t name) { static_cast<State*>(data)->outputGone(name); }
const wl_registry_listener kRegistry = {global, globalRemove};

}  // namespace

bool State::unread() const {
    int32_t n = 0;
    return (wl_display_flush(dpy) < 0 && errno == EAGAIN) || (ioctl(wl_display_get_fd(dpy), SIOCOUTQ, &n) == 0 && n > unreadMost);
}

// the frames that waited for the compositor (the event thread, mu held)
void State::commitWaiting() {
    for (auto& [id, t] : tasks)
        if (t->waits && t->configured && t->surface != nullptr) commit(t.get());
    wl_display_flush(dpy);
}

void State::loop() {
    int64_t nextConnect = 0;
    for (;;) {
        if (!running) return;
        const int64_t now = nowNs();
        if ((tasksFd < 0 || inputFd < 0) && now >= nextConnect) {   // the broker's desktop tasks and the EventHub source start later
            if (tasksFd < 0 && (tasksFd = connectUnix(tasksPath, SOCK_STREAM)) >= 0) {
                ALOGI("hwc3-wayland: the broker's desktop tasks %s (they tell every task now)%s", tasksPath.c_str(),
                      icons != nullptr ? "" : "; the compositor has no xdg-toplevel-icon-v1: a window shows the icon the desktop has for its app id");
                tell("scale %ld", std::lround(scale * 120));   // the desktop's scale, in 1/120 (as wp_fractional_scale_v1)
                {
                    std::scoped_lock l(mu);
                    if (outputPixels.first > 0) tell("display %d %d", outputPixels.first, outputPixels.second);
                    toldDesktop.clear();
                    tellDesktop();
                }
                outsideTold = true;   // (as if told: the broker's focus is Android's own at its connection)
                if (activeTask != 0) tell("focus %d", activeTask);
            }
            if (inputFd < 0 && (inputFd = connectUnix(inputPath, SOCK_SEQPACKET)) >= 0) {
                ALOGI("hwc3-wayland: EventHub source %s", inputPath.c_str());
                windowTold.clear();
                seatFocus(true);
                seatKeymap();
                seatTouch();
            }
            nextConnect = now + 500000000;
        }
        {
            std::unique_lock l(mu);
            for (auto it = tasks.begin(); it != tasks.end();) {
                Task* t = it->second.get();
                if (t->missingSince == 0 || now - t->missingSince < kGoneAfterNs || t->hidden) {
                    ++it;
                    continue;
                }
                if (!t->system() && t->window()) {   // Android hides a living task: its window stays (Task.hidden)
                    t->hidden = true;
                    ALOGI("hwc3-wayland: task %d: no layers for %" PRId64 " ms: Android hides it, its window stays with its"
                          " last frame", t->id, (now - t->missingSince) / 1000000);
                    tell("hidden %d", t->id);
                    ++it;
                    continue;
                }
                if (it->second->surface != nullptr) {
                    const bool caption = it->second->uid == 0 || it->second->toplevel != nullptr;   // (not an overlay's)
                    destroyToplevel(it->second.get());
                    if (caption) tell("gone %d", it->first);   // (a toplevel of no task: its caption goes)
                } else {
                    ALOGI("hwc3-wayland: task %d: gone before the broker told its app, no window", it->first);
                }
                if (topTask == it->first) topTask = 0;
                asked.erase(it->first);
                it = tasks.erase(it);
            }
            for (auto& [id, t] : tasks) {   // Android has the size told, the task shows another one all the same
                if (t->awaitsSize == 0 || now - t->awaitsSize < kToldWithinNs) continue;
                ALOGW("hwc3-wayland: task %d: not at its restored size in %" PRId64 " ms", id, (now - t->awaitsSize) / 1000000);
                t->resizing = false;
                configureFirst(t.get(), t->configureSerial);
                commitFirst(t.get());
            }
            for (auto& [id, t] : tasks) {   // not told in time: no window (no makeshift one), a loud error
                if (t->surface != nullptr || t->overlay || t->overdue || t->missingSince != 0 || now - t->seenAt < kToldWithinNs)
                    continue;
                t->overdue = true;
                ALOGE("hwc3-wayland: task %d: the broker's desktop tasks (%s) did not tell its app in %" PRId64
                      " ms: no window until they do", id, tasksFd >= 0 ? "connected" : "not connected",
                      (now - t->seenAt) / 1000000);
            }
        }
        if (activateId != 0 && now >= activateDeadline) {   // what the compositor did is what holds
            std::unique_lock l(mu);
            auto it = tasks.find(activateId);
            if (it != tasks.end() && it->second->system()) {   // the broker knows no such task
                ALOGI("hwc3-wayland: task %d: %s", activateId, it->second->activated ? "activated" : "activation refused");
            } else if (it != tasks.end()) {
                if (it->second->activated) {
                    tell("focus %d", activateId);
                } else {
                    int32_t active = 0;
                    for (auto& [id, t] : tasks)
                        if (t->activated) active = id;
                    tell("refused %d %d", activateId, active);
                }
            }
            activateId = 0;
        }
        bool broken = wl_display_get_error(dpy) != 0;   // after a protocol error prepare_read fails for good: no endless loop
        while (!broken && wl_display_prepare_read(dpy) != 0) broken = wl_display_dispatch_pending(dpy) < 0;
        if (broken) {
            const wl_interface* on = nullptr;
            uint32_t id = 0;
            const int32_t e = wl_display_get_error(dpy);
            const uint32_t code = e == EPROTO ? wl_display_get_protocol_error(dpy, &on, &id) : 0;
            ALOGE("hwc3-wayland: the compositor's connection broke (%s; %s error %u)", strerror(e), on ? on->name : "no protocol", code);
            return;
        }
        const bool full = wl_display_flush(dpy) < 0 && errno == EAGAIN;
        int64_t timeout = wheelTimeout(nowNs());
        {
            std::scoped_lock l(mu);
            if (hangs && !unread()) {
                ALOGI("hwc3-wayland: the compositor reads again");
                hangs = false;
                commitWaiting();
            }
            if (hangs) timeout = std::min(timeout, kHangLookNs);
        }
        bool behind;
        {
            std::scoped_lock l(untoldMu);
            if (!untold.empty()) sendUntold();
            behind = !untold.empty();
        }
        pollfd p[4] = {{wl_display_get_fd(dpy), static_cast<int16_t>(full ? POLLIN | POLLOUT : POLLIN), 0}, {wake[0], POLLIN, 0},
                       {tasksFd, static_cast<int16_t>(behind ? POLLIN | POLLOUT : POLLIN), 0}, {inputFd, POLLIN, 0}};
        const int32_t r = poll(p, 4, static_cast<int32_t>(timeout / 1000000));   // (a closed socket's -1 is not polled)
        if (r > 0 && (p[0].revents & (POLLIN | POLLERR | POLLHUP))) {
            wl_display_read_events(dpy);
        } else {
            wl_display_cancel_read(dpy);
        }
        if (wl_display_dispatch_pending(dpy) < 0) continue;   // (told above)
        tellOutside();
        // touch events without their frame (Mutter 51 sends none after a point's up): the round's events are one report
        if (touchReport) touchFrame(this, touch);
        fingersTick(nowNs());
        wheelTick(nowNs());
        if (r > 0 && (p[1].revents & POLLIN)) {
            char c[16];
            (void)read(wake[0], c, sizeof(c));
        }
        if (r > 0 && inputFd >= 0 && (p[3].revents & (POLLIN | POLLHUP))) {
            pointerFromAndroid();
            wl_display_flush(dpy);
        }
        if (r > 0 && tasksFd >= 0 && (p[2].revents & (POLLIN | POLLHUP))) {
            // the lines, and the descriptors that come with some of them ("icon"): each is taken by its line, in order
            char buf[1024];
            alignas(cmsghdr) char control[CMSG_SPACE(4 * sizeof(int))];
            iovec v{buf, sizeof(buf)};
            msghdr m{};
            m.msg_iov = &v;
            m.msg_iovlen = 1;
            m.msg_control = control;
            m.msg_controllen = sizeof(control);
            const ssize_t n = recvmsg(tasksFd, &m, MSG_CMSG_CLOEXEC);
            for (cmsghdr* c = n > 0 ? CMSG_FIRSTHDR(&m) : nullptr; c != nullptr; c = CMSG_NXTHDR(&m, c)) {
                if (c->cmsg_level != SOL_SOCKET || c->cmsg_type != SCM_RIGHTS) continue;
                const size_t k = (c->cmsg_len - CMSG_LEN(0)) / sizeof(int);
                for (size_t i = 0; i < k; i++) {
                    int fd;
                    memcpy(&fd, CMSG_DATA(c) + i * sizeof(int), sizeof(fd));
                    received.emplace_back(fd);
                }
            }
            if (n <= 0) {
                std::scoped_lock l(untoldMu);
                close(tasksFd);
                tasksFd = -1;
                untold.clear();
                lines.clear();
                received.clear();
                continue;
            }
            if (m.msg_flags & MSG_CTRUNC) ALOGE("hwc3-wayland: descriptors of the broker's lines cut off");
            lines.append(buf, static_cast<size_t>(n));
            for (size_t e; (e = lines.find('\n')) != std::string::npos; lines.erase(0, e + 1)) taskLine(lines.substr(0, e));
            wl_display_flush(dpy);
        }
    }
}

// the broker and the EventHub source hear of the end: they let go of keys, buttons and the windows' states
void State::lost() {
    connected = false;
    std::scoped_lock l(mu, seatMu, untoldMu);
    for (int32_t* fd : {&tasksFd, &inputFd}) {
        if (*fd >= 0) close(*fd);
        *fd = -1;
    }
}

State::~State() {
    for (auto& [id, p] : planes)
        if (p->pixel.at != nullptr) munmap(p->pixel.at, sizeof(uint32_t));
    if (clear.at != nullptr) munmap(clear.at, sizeof(uint32_t));
    for (ShadowSet& s : shadows)
        if (s.at != nullptr) munmap(s.at, s.size);
    for (int32_t fd : {tasksFd, inputFd, wake[0], wake[1]})
        if (fd >= 0) close(fd);
    if (dpy != nullptr) wl_display_disconnect(dpy);
}

WaylandFrameComposer::WaylandFrameComposer() : mState(std::make_shared<State>()) {}

WaylandFrameComposer::~WaylandFrameComposer() {
    mRunning = false;
    const auto s = state();
    s->running = false;
    if (s->wake[1] >= 0) (void)write(s->wake[1], "x", 1);
    if (mThread.joinable()) mThread.join();
}

std::shared_ptr<WaylandFrameComposer::State> WaylandFrameComposer::state() {
    std::scoped_lock l(mStateLock);
    return mState;
}

void WaylandFrameComposer::run() {
    int64_t pause = kReconnectNs;
    for (;;) {
        std::shared_ptr<State> old = state();
        const int64_t since = nowNs();
        old->loop();
        if (!mRunning) return;
        old->lost();
        // a connection that breaks again and again (what a window shows breaks it) is made ever less often
        pause = nowNs() - since > kReconnectQuietNs ? kReconnectNs : std::min(2 * pause, kReconnectMostNs);
        std::shared_ptr<State> next;
        for (bool told = false;; told = true) {
            std::this_thread::sleep_for(std::chrono::nanoseconds(pause));
            if (!mRunning) return;
            next = std::make_shared<State>();
            if (next->connect()) break;
            if (!told) ALOGW("hwc3-wayland: the desktop's compositor does not answer: no windows until it does");
        }
        Display* display = nullptr;
        {
            std::scoped_lock l(mStateLock, old->mu);
            next->display = display = old->display;
            next->displayPeriod = old->displayPeriod;
            // the display stays as Android has it; the broker hears of another output ("display")
            next->displayWidth = old->displayWidth, next->displayHeight = old->displayHeight;
            next->turnedAt = old->turnedAt;
            next->connected = true;
            mState = next;
        }
        ALOGI("hwc3-wayland: connected again");
        if (display != nullptr) display->refresh();
    }
}

HWC3::Error WaylandFrameComposer::init() {
    State& s = *mState;
    if (!s.connect()) {
        ALOGW("hwc3-wayland: no Wayland connection (WAYLAND_DISPLAY %s): no windows", getenv("WAYLAND_DISPLAY") ?: "unset");
        // the size a display without a desktop is to have
        int32_t w = 0, h = 0;
        if (sscanf(::android::base::GetProperty("ro.vendor.ahl.display", "").c_str(), "%dx%d", &w, &h) == 2 && w > 0 && h > 0)
            gOutputWidth = w, gOutputHeight = h;
        return HWC3::Error::None;
    }
    gOutputWidth = s.displayWidth, gOutputHeight = s.displayHeight;
    gOutputPeriod = !s.outputs.empty() ? periodOfMhz(s.outputs.front()->mhz) : 0;
    s.connected = true;
    mThread = std::thread([this] { run(); });
    return HWC3::Error::None;
}

bool State::connect() {
    State& s = *this;
    // WAYLAND_DISPLAY: the desktop's socket (an absolute path in AHL's sandbox). Without a desktop the display works as one
    // that is not connected: SurfaceFlinger composes, nothing is shown (as the no-op frame composer)
    s.dpy = wl_display_connect(nullptr);
    if (s.dpy == nullptr) {
        return false;
    }
    wl_registry_add_listener(wl_display_get_registry(s.dpy), &kRegistry, &s);
    wl_display_roundtrip(s.dpy);
    wl_display_roundtrip(s.dpy);
    if (!s.compositor || !s.subcompositor || !s.shm || !s.wm || !s.viewporter) {
        ALOGE("hwc3-wayland: the compositor lacks wl_compositor, wl_subcompositor, wl_shm, xdg_wm_base or wp_viewporter: no windows");
        wl_display_disconnect(s.dpy);
        s.dpy = nullptr;
        return false;
    }
    if (!s.makePixel(&s.clear)) {   // a window's base without a shadow
        ALOGE("hwc3-wayland: no wl_shm pixel: no windows");
        wl_display_disconnect(s.dpy);
        s.dpy = nullptr;
        return false;
    }
    if (s.dataDevices != nullptr && s.seat != nullptr) {   // the clipboard (State::selectionOffer)
        s.dataDevice = wl_data_device_manager_get_data_device(s.dataDevices, s.seat);
        wl_data_device_add_listener(s.dataDevice, &kDataDevice, &s);
    }
    if (s.textInputs != nullptr && s.seat != nullptr) {   // the desktop's text input (State::textInput)
        s.textInput = zwp_text_input_manager_v3_get_text_input(s.textInputs, s.seat);
        zwp_text_input_v3_add_listener(s.textInput, &kTextInput, &s);
    }
    if (s.xdgOutputs != nullptr) {   // the outputs' logical sizes
        for (auto& o : s.outputs) {
            o->xdg = zxdg_output_manager_v1_get_xdg_output(s.xdgOutputs, o->wl);
            zxdg_output_v1_add_listener(o->xdg, &kXdgOutput, o.get());
        }
        wl_display_roundtrip(s.dpy);
    }
    const State::Output* first = s.outputs.empty() ? nullptr : s.outputs.front().get();
    if (first != nullptr && first->width > 0 && first->height > 0) {   // the display has the output's pixels
        s.outputPixels = first->pixels();
        std::tie(s.displayWidth, s.displayHeight) = s.outputPixels;
        s.scale = first->desktopScale();
        s.firstOutput = first->name;
    }
    s.outputsKnown = true;
    s.touchWidth = ::android::base::GetIntProperty<int32_t>("ro.input.event_hub_width", kNoOpWidth);
    s.touchHeight = ::android::base::GetIntProperty<int32_t>("ro.input.event_hub_height", kNoOpHeight);
    ALOGI("hwc3-wayland: connected; decoration %s, activation %s, seat %s, presentation %s (clock %u); outputs %zu, the"
          " first %dx%d scale %d %d mHz: display %dx%d, logical %dx%d, scale %.3f; text input %s",
          s.decorations ? "yes" : "no", s.activation ? "yes" : "no", s.seat ? "yes" : "no", s.presentation ? "yes" : "no",
          s.presentationClock, s.outputs.size(), first ? first->width : 0, first ? first->height : 0,
          first ? first->scale : 1, first ? first->mhz : 0, s.displayWidth, s.displayHeight, first ? first->logicalWidth : 0,
          first ? first->logicalHeight : 0, s.scale, s.textInput ? "yes" : "no (the compositor has no zwp_text_input_v3)");
    s.tasksPath = ::android::base::GetProperty("ro.vendor.hwcomposer.wayland.tasks", "/dev/socket/desktop/tasks");
    s.inputPath = ::android::base::GetProperty("ro.input.event_hub_socket", "/dev/socket/desktop/input");
    int32_t room = 0;
    socklen_t size = sizeof(room);
    (void)getsockopt(wl_display_get_fd(s.dpy), SOL_SOCKET, SO_SNDBUF, &room, &size);
    s.unreadMost = room / 4;
    return pipe2(s.wake, O_CLOEXEC | O_NONBLOCK) == 0;
}

HWC3::Error findWaylandDisplays(std::vector<DisplayMultiConfigs>* outDisplays) {
    const int32_t w = gOutputWidth > 0 ? gOutputWidth.load() : kNoOpWidth, h = gOutputHeight > 0 ? gOutputHeight.load() : kNoOpHeight;
    // the vsync period of the output's mode; without a desktop (or a rate of its output) the no-op display's
    const int64_t period = gOutputPeriod > 0 ? gOutputPeriod.load() : HertzToPeriodNanos(kNoOpHz);
    std::vector<DisplayConfig> configs = {DisplayConfig(0, w, h, displayDpi(), displayDpi(), static_cast<int32_t>(period))};
    if (w != h) configs.emplace_back(1, h, w, displayDpi(), displayDpi(), static_cast<int32_t>(period));   // the output turned
    outDisplays->push_back(DisplayMultiConfigs{.displayId = 0, .activeConfigId = 0, .configs = std::move(configs)});
    ALOGI("hwc3-wayland: display %dx%d, vsync period %" PRId64 " ns (%s)", w, h, period,
          gOutputPeriod > 0 ? "the output's mode" : "no rate of an output: the no-op display's");
    return HWC3::Error::None;
}

HWC3::Error WaylandFrameComposer::registerOnHotplugCallback(const HotplugCallback&) { return HWC3::Error::None; }
HWC3::Error WaylandFrameComposer::unregisterOnHotplugCallback() { return HWC3::Error::None; }
HWC3::Error WaylandFrameComposer::onDisplayCreate(Display* display) {
    ALOGI("hwc3-wayland: display %" PRId64, display->getId());
    int32_t period = 0;
    (void)display->getDisplayVsyncPeriod(&period);
    std::scoped_lock k(mStateLock);
    std::scoped_lock l(mState->mu);
    mState->display = display;
    mState->displayPeriod = period;
    return HWC3::Error::None;
}
HWC3::Error WaylandFrameComposer::onDisplayDestroy(Display* display) {
    std::scoped_lock k(mStateLock);
    std::scoped_lock l(mState->mu);
    if (mState->display == display) mState->display = nullptr;
    return HWC3::Error::None;
}
HWC3::Error WaylandFrameComposer::onDisplayClientTargetSet(Display*) { return HWC3::Error::None; }
HWC3::Error WaylandFrameComposer::onActiveConfigChange(Display* display) {
    int32_t period = 0, config = 0, w = 0, h = 0;
    (void)display->getDisplayVsyncPeriod(&period);
    if (auto e = display->getActiveConfig(&config); e != HWC3::Error::None) return e;
    if (auto e = display->getDisplayAttribute(config, DisplayAttribute::WIDTH, &w); e != HWC3::Error::None) return e;
    if (auto e = display->getDisplayAttribute(config, DisplayAttribute::HEIGHT, &h); e != HWC3::Error::None) return e;
    std::scoped_lock k(mStateLock);
    std::scoped_lock l(mState->mu);
    if (mState->display != display) return HWC3::Error::None;
    mState->displayPeriod = period;
    if (w == mState->displayWidth && h == mState->displayHeight) return HWC3::Error::None;
    mState->displayWidth = w, mState->displayHeight = h;
    mState->turnedAt = nowNs();
    ALOGI("hwc3-wayland: the display is %dx%d now", w, h);
    return HWC3::Error::None;
}

// The desktop composes: a task's layers stay DEVICE (or SOLID_COLOR) and become subsurfaces of the task's window; those
// that cannot (clientReason) go to SurfaceFlinger's client target. A system dialog of no task is a window of its own the
// same way (windowOf). Other layers of no task and those of the home task belong to the display, not to a window: they
// are left as SurfaceFlinger asked for them and shown in no window.
HWC3::Error WaylandFrameComposer::validateDisplay(Display* display, DisplayChanges* outChanges) {
    const auto current = state();
    State& s = *current;
    if (!s.connected) return HWC3::Error::None;
    std::scoped_lock l(s.mu);
    s.validated = true;
    s.deviceLayers.clear();
    s.clientTasks.clear();
    s.clientLayers.clear();
    s.noteAppWindows(display);
    const auto bounds = s.bounds(display);
    std::map<int32_t, std::vector<common::Rect>> client;   // the frames of a task's layers in the client target so far
    std::map<int32_t, size_t> subsurfaces;   // of a window
    std::map<int64_t, const char*> why;
    for (Layer* layer : display->getOrderedLayers()) {
        const int32_t id = s.windowOf(layer);
        const auto task = bounds.find(id);
        const auto drawn = [&s, layer](int32_t window) {
            s.clientLayers.push_back({window, layer->getDisplayFrame(), layer->getBlendMode() == common::BlendMode::NONE && layer->getPlaneAlpha() >= 1.0f});
        };
        if (task == bounds.end()) {
            if (layer->getCompositionType() == Composition::CLIENT) drawn(0);
            continue;
        }
        const char* reason = s.clientReason(layer, task->second, client[id]);
        if (reason == nullptr && ++subsurfaces[id] > kPlanesMost) reason = "more layers than a window has subsurfaces";
        const auto before = s.why.find(layer->getId());
        if (before == s.why.end() || before->second != reason)
            ALOGI("hwc3-wayland: layer %" PRId64 " of task %d: %s%s", layer->getId(), id,
                  reason ? "in the client target: " : "a subsurface of its window", reason ? reason : "");
        why[layer->getId()] = reason;
        if (reason == nullptr) {
            s.deviceLayers.insert(layer->getId());
            continue;
        }
        client[id].push_back(layer->getDisplayFrame());
        drawn(id);
        s.clientTasks.insert(id);
        if (layer->getCompositionType() != Composition::CLIENT)
            outChanges->addLayerCompositionChange(display->getId(), layer->getId(), Composition::CLIENT);
    }
    s.why = std::move(why);
    std::erase_if(s.refused, [&s](const auto& r) { return s.why.count(r.first) == 0; });   // layers that are gone
    return HWC3::Error::None;
}

HWC3::Error WaylandFrameComposer::presentDisplay(
    Display* display, ::android::base::unique_fd* outDisplayFence,
    std::unordered_map<int64_t, ::android::base::unique_fd>* outLayerFences) {
    const auto current = state();
    State& s = *current;
    if (!s.connected) return HWC3::Error::None;
    // the compositor gets buffers finished (no explicit sync protocol here): the layers' and the client target's
    for (Layer* layer : display->getOrderedLayers()) {
        if (layer->getCompositionType() != Composition::DEVICE) continue;
        ::android::base::unique_fd acquire = layer->getBuffer().getFence();
        if (acquire.ok()) (void)sync_wait(acquire.get(), 1000);
    }
    std::unique_lock l(s.mu);
    if (!s.validated) return HWC3::Error::None;   // (connected since the frame was validated: the refresh brings the next)
    s.frames++;
    State::Buffer* target = nullptr;   // the client target, if a task has layers in it
    buffer_handle_t handle = display->getClientTarget().getBuffer();
    if (!s.clientTasks.empty() && handle != nullptr) {
        ::android::base::unique_fd acquire = display->getClientTarget().getFence();
        if (acquire.ok()) {
            s.acquireFences++;
            l.unlock();
            const bool signaled = sync_wait(acquire.get(), 1000) == 0;
            l.lock();
            if (signaled) s.acquireSignaled++;
        }
        const auto* ch = reinterpret_cast<const cros_gralloc_handle*>(handle);
        const size_t known = s.buffers.size();
        target = s.import(&s.buffers, ch, false, -1);   // one wl_buffer per client target buffer: the same for every task's surface
        if (target == nullptr) return HWC3::Error::BadParameter;
        if (s.buffers.size() != known)
            ALOGI("hwc3-wayland: client target buffer %ux%u fourcc %.4s modifier %" PRIx64 " stride %u", ch->width,
                  ch->height, reinterpret_cast<const char*>(&ch->format), ch->format_modifier, ch->strides[0]);
        s.clientFrames++;
        s.exchange(target);
    }
    s.layout(display, nowNs());
    std::vector<std::pair<int64_t, State::Buffer*>> replaced;   // layers' previous buffers
    for (Layer* layer : display->getOrderedLayers()) {
        if (s.deviceLayers.count(layer->getId()) == 0) continue;
        auto& p = s.planes[layer->getId()];
        if (p == nullptr) p = std::make_unique<State::Plane>();
        p->seen = s.frames;
        s.update(p.get(), layer, &replaced);
    }
    for (auto it = s.planes.begin(); it != s.planes.end();) {   // layers that are gone, or in the client target now
        State::Plane* p = it->second.get();
        auto t = s.tasks.find(p->task);
        // kept: the planes of a window whose task has no layers now (Android hides it: its window keeps its last frame)
        if (p->seen == s.frames || (t != s.tasks.end() && t->second->window() && t->second->covered())) {
            ++it;
            continue;
        }
        if (t != s.tasks.end()) t->second->dirty = true, t->second->order.clear();
        s.dropSurface(p);
        s.dropBuffers(p);
        if (p->pixel.wl != nullptr) {
            wl_buffer_destroy(p->pixel.wl);
            munmap(p->pixel.at, sizeof(uint32_t));
        }
        replaced.erase(std::remove_if(replaced.begin(), replaced.end(), [&](const auto& r) { return r.first == it->first; }),
                       replaced.end());
        it = s.planes.erase(it);
    }
    State::Buffer* prev = s.last;
    s.last = target;
    uint32_t shown = 0;
    for (auto& [id, t] : s.tasks) {
        const bool client = s.clientTasks.count(id) != 0;
        if (client != t->client || client) t->dirty = true;   // the client target is new with every frame that has one
        if (client && target != nullptr) s.separate(t.get(), target, t->client ? prev : nullptr);
        else t->separated = false;
        t->client = client;
    }
    // the window whose frame tells the display's vsyncs: the one with the keyboard, else the first one shown, when this
    // frame has something for it
    State::Task* paced = nullptr;
    for (auto& [id, t] : s.tasks)
        if (t->configured && t->dirty && !t->stale && (paced == nullptr || id == s.keyboardTask)) paced = t.get();
    if (!s.hangs && s.unread()) {
        ALOGW("hwc3-wayland: the compositor does not read: the windows keep their last frame until it does");
        s.hangs = true;
        (void)write(s.wake[1], "x", 1);
    }
    if (!s.hangs && paced != nullptr && s.presentation != nullptr && (s.feedback == nullptr || nowNs() - s.feedbackAt > kFeedbackNs)) {
        s.feedbackAt = nowNs();
        s.feedback = wp_presentation_feedback(s.presentation, paced->surface);
        wp_presentation_feedback_add_listener(s.feedback, &kFeedback, &s);
    }
    for (auto& [id, t] : s.tasks) {
        if (!t->configured || !t->dirty || t->stale) continue;
        if (!s.hangs && t->framesWatched && s.presentation != nullptr) {
            wp_presentation_feedback_add_listener(wp_presentation_feedback(s.presentation, t->surface), &kFrameFeedback,
                                                  new FrameFeedback{&s, id, t->inputWaiting});
            t->inputWaiting = 0;
        }
        s.commit(t.get());
        shown++;
    }
    wl_display_flush(s.dpy);
    // the fences: a buffer that this frame replaced is given back (wl_buffer.release) and the compositor's reads of it are
    // done (the dma-buf's implicit fences as a sync_file): a layer's previous buffer as the layer's release fence, the
    // previous client target as the present fence; SurfaceFlinger releases the buffers with them
    if (prev != nullptr && prev != target) replaced.emplace_back(-1, prev);
    if (!replaced.empty()) {
        const auto idle = [&replaced] {
            return std::none_of(replaced.begin(), replaced.end(), [](const auto& r) { return r.second->busy; });
        };
        if (s.released.wait_for(l, std::chrono::milliseconds(50), idle)) s.releasedInTime++;
        for (auto& [layer, b] : replaced) {
            dma_buf_export_sync_file e{.flags = DMA_BUF_SYNC_WRITE, .fd = -1};
            if (ioctl(b->fd.get(), DMA_BUF_IOCTL_EXPORT_SYNC_FILE, &e) != 0 || e.fd < 0) continue;
            if (layer < 0) outDisplayFence->reset(e.fd); else (*outLayerFences)[layer].reset(e.fd);
            s.presentFences++;
        }
    }
    for (auto& [id, p] : s.planes) s.dropUnused(&p->buffers, p->current, p->attached);
    s.dropUnused(&s.buffers, target, nullptr);
    if (s.frames % 300 == 1)
        ALOGI("hwc3-wayland: frames %" PRIu64 " (%" PRIu64 " with layers of a task in the client target), planes %zu, acquire"
              " fences %" PRIu64 " (signaled %" PRIu64 "), release fences %" PRIu64 ", previous buffers released in time %"
              PRIu64 ", tasks %zu, committed %u",
              s.frames, s.clientFrames, s.planes.size(), s.acquireFences, s.acquireSignaled, s.presentFences,
              s.releasedInTime, s.tasks.size(), shown);
    return HWC3::Error::None;
}

}  // namespace aidl::android::hardware::graphics::composer3::impl

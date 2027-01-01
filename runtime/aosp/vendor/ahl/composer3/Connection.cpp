// The connection to the compositor: registry, seat, the event loop, its end.
#include "WaylandState.h"

#include <android-base/properties.h>
#include <fcntl.h>
#include <inttypes.h>
#include <linux/sockios.h>
#include <poll.h>
#include <sys/ioctl.h>
#include <sys/un.h>
#include <unistd.h>

#include <tuple>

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
constexpr int64_t kFastLookNs = 500000000;   // while the display has more vsyncs than the desktop: whether it still needs them
constexpr int64_t kHangLookNs = 50000000;   // while the compositor does not read: whether it does again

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
    } else if (!strcmp(iface, xdg_wm_dialog_v1_interface.name)) {
        st->wmDialog = static_cast<xdg_wm_dialog_v1*>(bind(&xdg_wm_dialog_v1_interface, 1));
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
    } else if (!strcmp(iface, wp_linux_drm_syncobj_manager_v1_interface.name)) {
        st->syncManager = static_cast<wp_linux_drm_syncobj_manager_v1*>(bind(&wp_linux_drm_syncobj_manager_v1_interface, 1));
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
                    askedPixels = {};
                    if (outputPixels.first > 0) askDisplay();
                    toldDesktop.clear();
                    tellDesktop();
                    tellCapabilities();
                    if (outputPeriod > 0) tellRate();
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
                    ALOGI("hwc3-wayland: task %d: gone without a window%s", it->first, told.count(it->first) == 0 ? ", before the broker told its app" : "");
                }
                if (topTask == it->first) topTask = 0;
                if (told.count(it->first) == 0) asked.erase(it->first);   // (a task in the background may be on its way back)
                it = tasks.erase(it);
            }
            for (auto& [id, t] : tasks) {   // Android has the size told, the task shows another one all the same
                if (t->awaitsSize == 0 || now - t->awaitsSize < kToldWithinNs) continue;
                ALOGW("hwc3-wayland: task %d: not at its restored size in %" PRId64 " ms", id, (now - t->awaitsSize) / 1000000);
                t->resizing = false;
                configureFirst(t.get(), t->configures.back().serial);
                commitFirst(t.get());
            }
            for (auto& [id, t] : tasks) {   // not told in time: no window (no makeshift one), a loud error
                if (t->surface != nullptr || t->overlay || t->overdue || background.count(id) != 0 || t->missingSince != 0 || now - t->seenAt < kToldWithinNs)
                    continue;
                t->overdue = true;
                ALOGE("hwc3-wayland: task %d: the broker's desktop tasks (%s) did not tell its app in %" PRId64
                      " ms: no window until they do", id, tasksFd >= 0 ? "connected" : "not connected",
                      (now - t->seenAt) / 1000000);
            }
        }
        if (std::scoped_lock l(mu); activateId != 0 && now >= activateDeadline) {   // what the compositor did is what holds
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
            if (times > 1) {   // the app may have stopped drawing: then no frame of it brings the display back to the desktop's rate
                if (timesNow(nowNs()) != times && display != nullptr) display->refresh();
                timeout = std::min(timeout, kFastLookNs);
            }
            if (turnsCost.since != 0) tellTurns(nowNs());   // (the windows may have stopped drawing)
            if (turnsCost.since != 0) timeout = std::min(timeout, turnsCost.since + turnsToldEvery - nowNs() + 1000000);
            if (quirkKeptBuffers != nullptr) quirkKeptBuffers(this);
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
        if (quirkTouchRound != nullptr) quirkTouchRound(this);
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
                const size_t k = (c->cmsg_len - CMSG_LEN(0)) / sizeof(int32_t);
                for (size_t i = 0; i < k; i++) {
                    int32_t fd;
                    memcpy(&fd, CMSG_DATA(c) + i * sizeof(fd), sizeof(fd));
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
    s.openSync();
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

}  // namespace aidl::android::hardware::graphics::composer3::impl

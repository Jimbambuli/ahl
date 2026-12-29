// The seat's pointer (wl_pointer): the mouse, its cursor, the mouse as a finger, Pointer Capture.
#include "WaylandState.h"

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

namespace aidl::android::hardware::graphics::composer3::impl {

namespace {

constexpr uint32_t kPressing = 1 << (BTN_LEFT - BTN_MOUSE) | 1 << (BTN_RIGHT - BTN_MOUSE) | 1 << (BTN_MIDDLE - BTN_MOUSE);   // buttons that press (a gesture; the others are keys to Android)
constexpr uint32_t kLeft = 1 << (BTN_LEFT - BTN_MOUSE);
// wp_cursor_shape_device_v1.shape (version 1) by name, for the log
constexpr const char* kShapeNames[] = {"hidden", "default", "context_menu", "help", "pointer", "progress", "wait", "cell",
        "crosshair", "text", "vertical_text", "alias", "copy", "move", "no_drop", "not_allowed", "grab", "grabbing", "e_resize",
        "n_resize", "ne_resize", "nw_resize", "s_resize", "se_resize", "sw_resize", "w_resize", "ew_resize", "ns_resize",
        "nesw_resize", "nwse_resize", "col_resize", "row_resize", "all_scroll", "zoom_in", "zoom_out"};
constexpr int32_t kShapes = static_cast<int32_t>(sizeof(kShapeNames) / sizeof(kShapeNames[0]));

// the resize band's pointer: the arrow of its edge or corner (as GTK's client-side decorations)
int32_t bandShape(uint32_t edges) {
    switch (edges) {
        case XDG_TOPLEVEL_RESIZE_EDGE_TOP: return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_N_RESIZE;
        case XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM: return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_S_RESIZE;
        case XDG_TOPLEVEL_RESIZE_EDGE_LEFT: return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_W_RESIZE;
        case XDG_TOPLEVEL_RESIZE_EDGE_RIGHT: return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_E_RESIZE;
        case XDG_TOPLEVEL_RESIZE_EDGE_TOP_LEFT: return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_NW_RESIZE;
        case XDG_TOPLEVEL_RESIZE_EDGE_TOP_RIGHT: return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_NE_RESIZE;
        case XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM_LEFT: return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_SW_RESIZE;
        case XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM_RIGHT: return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_SE_RESIZE;
        default: return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT;
    }
}

// The pointer on a window: over the task it hovers there (a mouse tool on the touch screen); on the band around
// a window that decorates itself it is the desktop's: a press there resizes the window from that edge (xdg_toplevel.resize,
// as GTK's gtk_window_begin_resize_drag)
void pointerEnter(void* data, wl_pointer*, uint32_t serial, wl_surface* s, wl_fixed_t x, wl_fixed_t y) {
    auto* st = static_cast<State*>(data);
    st->fingerLast = false;
    st->enterSerial = serial;   // the pointer's look is set with it, until the next enter
    st->pointerTask = st->taskOf(s);
    st->px = wl_fixed_to_double(x);
    st->py = wl_fixed_to_double(y);
    if (st->pointerTask == nullptr) {
        st->showPointer(WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT);
        return;
    }
    st->band = st->bandEdges(st->pointerTask, st->px, st->py);
    st->showPointer(st->band != 0 ? bandShape(st->band) : WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT);
    if (st->band == 0) st->pointerIn();
}
void pointerLeave(void* data, wl_pointer*, uint32_t, wl_surface*) {
    auto* st = static_cast<State*>(data);
    if (st->two.on) st->fingersEnd("the pointer left the window");
    if (st->pointerTask == nullptr) return;
    if (st->dragOut && st->dragOut->touch == -1 && st->buttons != 0 && st->band == 0) 
        st->dragOutOf(st->pointerTask);   // (no implicit grab's motion outside)
    if (st->dragHeld) {   // the app's drag went to the desktop: its button stays held for Android until "drag released"
        st->pointerTask = nullptr;
        return;
    }
    if (st->band == 0) st->pointerOut();
    st->band = 0;
    st->pointerTask = nullptr;
}
void pointerMotion(void* data, wl_pointer*, uint32_t, wl_fixed_t x, wl_fixed_t y) {
    auto* st = static_cast<State*>(data);
    st->px = wl_fixed_to_double(x);
    st->py = wl_fixed_to_double(y);
    if (st->two.on) st->fingersEnd("the pointer moved");   // (a touchpad's pinch moves no pointer)
    if (!st->fingerOn) st->fingerLast = false;
    if (st->pointerTask == nullptr || st->captureLocked) return;
    // a pressed button keeps the pointer where the press was (the window or the band), as the compositor's implicit grab
    const uint32_t band = st->buttons != 0 ? st->band : st->bandEdges(st->pointerTask, st->px, st->py);
    if (band != st->band) st->showPointer(band != 0 ? bandShape(band) : WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT);
    if (band != 0 && st->band == 0) st->pointerOut();   // from the window onto its band
    if (band == 0 && st->band != 0) st->pointerIn();    // and back (Android's window chooses its icon again)
    st->band = band;
    if (band != 0) return;
    if (st->coveredAt(st->pointerTask, st->px, st->py)) {   // the task's last frame: nothing of the display is there
        st->pointerOut();
        return;
    }
    if (!st->hovering && !st->fingerOn) {   // the task shown again under the pointer
        st->pointerIn();
        return;
    }
    // an app's drag that may leave its window: outside it, the desktop's
    if (st->dragOut && st->dragOut->touch == -1 && st->buttons != 0 && st->outside(st->pointerTask, st->px, st->py)) {
        st->dragOutOf(st->pointerTask);
        return;
    }
    if (st->fingerOn) {
        st->fingerPut();
        return;
    }
    st->touchAt();
    st->sync(kTouch);
}
void pointerButton(void* data, wl_pointer*, uint32_t serial, uint32_t, uint32_t button, uint32_t state) {
    auto* st = static_cast<State*>(data);
    if (st->two.on) st->fingersEnd("a button");
    if (st->pointerTask == nullptr || button < BTN_MOUSE || button >= BTN_MOUSE + 32) return;
    // the user's input on this window: its serial is what an activation it causes carries (xdg_activation_token_v1.set_serial;
    // Mutter takes the last button event's serial, KWin any serial since the last press); a press's starts a move or resize
    st->pointerTask->inputSerial = serial;
    st->pointerTask->inputAt = nowNs();
    st->seatSerial = serial;
    const bool pressed = state == WL_POINTER_BUTTON_STATE_PRESSED;
    // the relative mouse's while the pointer is held; a button held since before the lock (the click that asked for the
    // capture) is let go by the mouse tool where it was pressed, and the tool leaves with it: no hover of the absolute
    // mouse while the reader captures (its hover then reaches the app at the capture's end as a touch screen's exit)
    const uint32_t key = 1u << (button - BTN_MOUSE);
    if (st->captureLocked && !pressed && (st->buttons & key) != 0 && (st->relButtons & key) == 0) {
        if (st->fingerOn && key == kLeft) st->fingerUp();
        st->pointerOut();
        return;
    }
    if (st->captureLocked) {
        if (!pressed && !(st->relButtons & key)) return;   // (not held)
        st->relButtons = pressed ? st->relButtons | key : st->relButtons & ~key;
        st->input(kRelative, EV_KEY, static_cast<int32_t>(button), pressed ? 1 : 0);
        st->sync(kRelative);
        ALOGI("hwc3-wayland: Pointer Capture: button %u %s", button, pressed ? "down" : "up");
        return;
    }
    if (pressed) st->pointerTask->pressSerial = serial;
    if (pressed && st->pointerTask->framesWatched && st->pointerTask->inputWaiting == 0) st->pointerTask->inputWaiting = nowNs();
    if (!pressed && st->dragOut && st->dragOut->touch == -1) {   // the app's drag ended in its window: Android's
        ALOGI("hwc3-wayland: an app's drag ended in its window on task %d", st->pointerTask->id);
        st->dragOut.reset();
    }
    if (st->band != 0) {
        if (pressed && button == BTN_LEFT && st->seat != nullptr && st->pointerTask->toplevel != nullptr) {
            ALOGI("hwc3-wayland: task %d: resize from the band, edges %u", st->pointerTask->id, st->band);
            xdg_toplevel_resize(st->pointerTask->toplevel, st->seat, serial, st->band);
        }
        return;
    }
    const bool held = (st->buttons & key) != 0;
    if (st->coveredAt(st->pointerTask, st->px, st->py)) {   // the desktop activates the window ("focus": the task comes to the front)
        if (!pressed && held) st->pointerOut();
        ALOGI("hwc3-wayland: pointer button %u %s on task %d, whose layers Android hides: not Android's", button,
              pressed ? "down" : "up", st->pointerTask->id);
        return;
    }
    if (!pressed && !held) return;   // let go already
    if (button == BTN_LEFT && (pressed ? st->finger() : st->fingerOn)) {
        if (pressed) {
            const bool mouse = (st->buttons & kPressing) != 0;   // (the dispatcher cancels the mouse's gesture at the finger's DOWN)
            if (!mouse) st->mouseOut();
            st->pressWindow = 0;
            st->fingerPut();
            if (mouse) st->mouseOut();
        } else {
            st->fingerUp();
            if (!st->outside(st->pointerTask, st->px, st->py)) st->pointerIn();
        }
        ALOGI("hwc3-wayland: pointer touch %s on task %d", pressed ? "down" : "up", st->pressWindow);
        return;
    }
    const bool over = pressed && st->fingerOn;   // (the dispatcher cancels the touch at the mouse's DOWN)
    if (over && !(key & kPressing)) return;      // (not seen without the tool, and no touch ends for it)
    if (st->buttons == 0 || over) st->pressWindow = 0;
    st->buttons = pressed ? st->buttons | key : st->buttons & ~key;
    st->touchAt();
    if (pressed && !st->hovering) {
        st->input(kTouch, EV_KEY, BTN_TOOL_MOUSE, 1);
        st->hovering = true;
    }
    st->input(kTouch, EV_KEY, static_cast<int32_t>(button), pressed ? 1 : 0);   // the mouse's buttons (CursorButtonAccumulator)
    st->sync(kTouch);
    if (over) st->fingerUp();
    ALOGI("hwc3-wayland: pointer button %u %s on task %d at %d,%d", button, pressed ? "down" : "up", st->pressWindow,
          st->pointerTask->x + static_cast<int32_t>((st->px - st->pointerTask->margin) * st->scale),
          st->pointerTask->y + static_cast<int32_t>((st->py - st->pointerTask->margin) * st->scale));
}
// the wheel: the axis events of a pointer frame, as one event of the wheel's high resolution axes (1/120 detent, evdev's
// REL_WHEEL_HI_RES: up is positive, Wayland's vertical axis: down is positive). A wheel's detents come as axis_value120
// (wl_seat 8); a continuous axis (touchpad, or a compositor without axis_value120) as a distance, 10 logical pixels a detent
// (libinput's and Weston's convention)
void pointerAxis(void* data, wl_pointer*, uint32_t, uint32_t axis, wl_fixed_t value) {
    auto* st = static_cast<State*>(data);
    if (st->wheelValue120 || axis > WL_POINTER_AXIS_HORIZONTAL_SCROLL) return;
    st->wheel120[axis] += static_cast<int32_t>(std::lround(wl_fixed_to_double(value) * 12));
}
void pointerAxisValue120(void* data, wl_pointer*, uint32_t axis, int32_t value120) {
    auto* st = static_cast<State*>(data);
    if (axis > WL_POINTER_AXIS_HORIZONTAL_SCROLL) return;
    if (!st->wheelValue120) st->wheel120[0] = st->wheel120[1] = 0;   // the frame's axis events counted it already
    st->wheelValue120 = true;
    st->wheel120[axis] += value120;
}
void pointerFrame(void* data, wl_pointer*) {
    auto* st = static_cast<State*>(data);
    int32_t v = st->wheel120[0];
    const int32_t h = st->wheel120[1];
    st->wheel120[0] = st->wheel120[1] = 0;
    st->wheelValue120 = false;
    if (st->captureLocked && (v != 0 || h != 0)) {   // the relative mouse's wheel
        if (v != 0) st->input(kRelative, EV_REL, REL_WHEEL_HI_RES, -v);
        if (h != 0) st->input(kRelative, EV_REL, REL_HWHEEL_HI_RES, h);
        st->sync(kRelative);
        return;
    }
    if (st->pointerTask == nullptr || st->band != 0 || (v == 0 && h == 0) || st->coveredAt(st->pointerTask, st->px, st->py)) return;
    if (v != 0 && st->wheelShortcut(v)) v = 0;   // Ctrl (+ Shift) + wheel: two fingers
    if (st->fingerOn || (v == 0 && h == 0)) return;
    if (v != 0) st->input(kTouch, EV_REL, REL_WHEEL_HI_RES, -v);
    if (h != 0) st->input(kTouch, EV_REL, REL_HWHEEL_HI_RES, h);
    st->sync(kTouch);
    ALOGI("hwc3-wayland: wheel %d %d (1/120) on task %d", -v, h, st->pointerTask->id);
}
void pointerAxisSource(void*, wl_pointer*, uint32_t) {}
void pointerAxisStop(void*, wl_pointer*, uint32_t, uint32_t) {}
void pointerAxisDiscrete(void*, wl_pointer*, uint32_t, int32_t) {}
void pointerAxisRelativeDirection(void*, wl_pointer*, uint32_t, uint32_t) {}

}  // namespace

const wl_pointer_listener kPointer = {pointerEnter, pointerLeave, pointerMotion, pointerButton, pointerAxis,
                                      pointerFrame, pointerAxisSource, pointerAxisStop, pointerAxisDiscrete,
                                      pointerAxisValue120, pointerAxisRelativeDirection};

// the edges of the band around a window that decorates itself at (x, y) of its surface (logical), 0 on the window or
// beyond the band; within the corners' reach (band and radius) of an edge also the neighbouring one, as GTK
uint32_t State::bandEdges(const Task* t, double x, double y) const {
    if (t->margin == 0) return 0;
    const double lw = logical(t->w), lh = logical(t->h), c = kBand + kCornerRadius;
    x -= t->margin, y -= t->margin;
    if (x < -kBand || y < -kBand || x >= lw + kBand || y >= lh + kBand) return 0;
    uint32_t e = 0;
    if (y < 0) e |= XDG_TOPLEVEL_RESIZE_EDGE_TOP; else if (y >= lh) e |= XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM;
    if (x < 0) e |= XDG_TOPLEVEL_RESIZE_EDGE_LEFT; else if (x >= lw) e |= XDG_TOPLEVEL_RESIZE_EDGE_RIGHT;
    if (e == XDG_TOPLEVEL_RESIZE_EDGE_TOP || e == XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM) {
        if (x < c) e |= XDG_TOPLEVEL_RESIZE_EDGE_LEFT; else if (x >= lw - c) e |= XDG_TOPLEVEL_RESIZE_EDGE_RIGHT;
    } else if (e == XDG_TOPLEVEL_RESIZE_EDGE_LEFT || e == XDG_TOPLEVEL_RESIZE_EDGE_RIGHT) {
        if (y < c) e |= XDG_TOPLEVEL_RESIZE_EDGE_TOP; else if (y >= lh - c) e |= XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM;
    }
    return e;
}

// The pointer's look (enterSerial's): a shape of the desktop's theme (cursor-shape-v1), or none. A compositor without
// cursor-shape-v1 keeps the pointer it shows (a named limit: the bridge draws no pointer images of its own)
void State::showPointer(int32_t shape) {
    if (pointer == nullptr) return;
    if (shape < 0 || shape >= kShapes) shape = WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT;
    if (shape == kPointerHidden) {
        wl_pointer_set_cursor(pointer, enterSerial, nullptr, 0, 0);
    } else if (cursorShapes != nullptr) {
        if (cursorShape == nullptr) cursorShape = wp_cursor_shape_manager_v1_get_pointer(cursorShapes, pointer);
        wp_cursor_shape_device_v1_set_shape(cursorShape, enterSerial, static_cast<uint32_t>(shape));
    }
    ALOGI("hwc3-wayland: pointer %s on task %d%s", kShapeNames[shape], pointerTask != nullptr ? pointerTask->id : 0,
          cursorShapes == nullptr && shape != kPointerHidden ? " (no cursor-shape-v1: the compositor's)" : "");
}

// an app's own pointer (PointerIcon.create): its bitmap on the pointer's surface, display pixels at the desktop's scale, as a
// desktop program's own pointer
void State::showOwnBitmap(int32_t fd, const WirePointer& w) {
    struct stat st{};
    const int64_t size = int64_t{w.width} * w.height * 4;
    // it lies over the whole desktop: no larger than browsers let a page's be, its hot spot on it
    constexpr int32_t kLargest = 128;   // logical
    const double s = viewporter != nullptr ? scale : 1.0;
    const bool fits = w.width / s <= kLargest && w.height / s <= kLargest && w.hotX >= 0 && w.hotY >= 0 && w.hotX <= w.width && w.hotY <= w.height;
    // the compositor maps the pool writable: a memfd sealed against writing would end the connection (a protocol error)
    const int32_t seals = fd >= 0 ? fcntl(fd, F_GET_SEALS) : -1;
    if (fd < 0 || w.width <= 0 || w.height <= 0 || !fits || fstat(fd, &st) != 0 || st.st_size < size ||
        (seals > 0 && (seals & F_SEAL_WRITE) != 0)) {
        ALOGE("hwc3-wayland: an app's pointer %dx%d too large or without its pixels: the default", w.width, w.height);
        showPointer(WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT);
        return;
    }
    wl_shm_pool* pool = wl_shm_create_pool(shm, fd, static_cast<int32_t>(size));
    wl_buffer* b = wl_shm_pool_create_buffer(pool, 0, w.width, w.height, w.width * 4, WL_SHM_FORMAT_ARGB8888);
    wl_shm_pool_destroy(pool);
    if (cursorSurface == nullptr) {
        cursorSurface = wl_compositor_create_surface(compositor);
        if (viewporter != nullptr) cursorViewport = wp_viewporter_get_viewport(viewporter, cursorSurface);
    }
    wl_surface_attach(cursorSurface, b, 0, 0);
    if (cursorViewport != nullptr) wp_viewport_set_destination(cursorViewport, logical(w.width), logical(w.height));
    wl_surface_damage_buffer(cursorSurface, 0, 0, w.width, w.height);
    wl_surface_commit(cursorSurface);
    wl_pointer_set_cursor(pointer, enterSerial, cursorSurface, static_cast<int32_t>(std::lround(w.hotX / s)),
                          static_cast<int32_t>(std::lround(w.hotY / s)));
    if (cursorBuffer != nullptr) wl_buffer_destroy(cursorBuffer);
    cursorBuffer = b;
    ALOGI("hwc3-wayland: pointer own bitmap %dx%d hot spot %d,%d on task %d", w.width, w.height, w.hotX, w.hotY,
          pointerTask != nullptr ? pointerTask->id : 0);
}

// the icon Android's window under the pointer chose (EventHubSource): shown while the pointer hovers over a window of a task
// (not on its band, not as a finger, where the window's own look holds)
void State::pointerFromAndroid() {
    WirePointer w{};
    iovec v{.iov_base = &w, .iov_len = sizeof(w)};
    alignas(cmsghdr) char control[CMSG_SPACE(sizeof(int32_t))] = {};
    msghdr m{};
    m.msg_iov = &v;
    m.msg_iovlen = 1;
    m.msg_control = control;
    m.msg_controllen = sizeof(control);
    const ssize_t n = recvmsg(inputFd, &m, MSG_CMSG_CLOEXEC | MSG_DONTWAIT);
    ::android::base::unique_fd pixels;
    for (cmsghdr* c = n >= 0 ? CMSG_FIRSTHDR(&m) : nullptr; c != nullptr; c = CMSG_NXTHDR(&m, c)) {
        if (c->cmsg_level != SOL_SOCKET || c->cmsg_type != SCM_RIGHTS) continue;
        int32_t fd;
        memcpy(&fd, CMSG_DATA(c), sizeof(fd));
        pixels.reset(fd);
    }
    if (n == 0) {   // the EventHub source went: connected again later
        close(inputFd);
        inputFd = -1;
        return;
    }
    if (n == static_cast<ssize_t>(sizeof(w)) && w.shape == kPointerCapture) {
        capture(w.width != 0);
        return;
    }
    if (n != static_cast<ssize_t>(sizeof(w)) || pointerTask == nullptr || band != 0) return;
    // AOSP and apps hide the mouse's pointer at a touch, apps until they see the mouse move; here the pointer is the finger
    if (fingerLast && lockedPointer == nullptr && w.shape == kPointerHidden) return;
    if (w.shape == kPointerOwnBitmap) {
        showOwnBitmap(pixels.get(), w);
    } else {
        showPointer(w.shape);
    }
}

// the pointer comes over the task's window (it hovers there) or leaves it (a drag ends where it left; a finger's touch is cancelled)
void State::pointerIn() {
    if (coveredAt(pointerTask, px, py)) return;
    touchAt();
    input(kTouch, EV_KEY, BTN_TOOL_MOUSE, 1);
    sync(kTouch);
    hovering = true;
}
void State::pointerOut() {
    if (fingerOn) fingerCancel();
    if (hovering || buttons != 0) mouseOut();
}
// the mouse tool leaves, its buttons held are let go (not the finger's)
void State::mouseOut() {
    const uint32_t finger = fingerOn ? kLeft : 0;
    for (uint32_t i = 0; i < 32; i++)
        if (buttons & ~finger & (1u << i)) input(kTouch, EV_KEY, static_cast<int32_t>(BTN_MOUSE + i), 0);
    buttons &= finger;
    if (hovering) input(kTouch, EV_KEY, BTN_TOOL_MOUSE, 0);
    hovering = false;
    sync(kTouch);
}
// the left button's finger: down at the pointer or moved there, up, or cancelled (a palm, as touchCancel)
void State::fingerPut() {
    input(kGestures, EV_ABS, ABS_MT_SLOT, 0);
    if (!fingerOn) {
        two.trackingId = (two.trackingId + 2) & 0xfffe;
        input(kGestures, EV_ABS, ABS_MT_TRACKING_ID, two.trackingId);
        contactPut(kGestures, nowNs(), contact(), contact());
    }
    pointerAt(kGestures, ABS_MT_POSITION_X, ABS_MT_POSITION_Y);
    sync(kGestures);
    fingerOn = fingerLast = true;
    buttons |= kLeft;
}
void State::fingerUp() {
    input(kGestures, EV_ABS, ABS_MT_SLOT, 0);
    input(kGestures, EV_ABS, ABS_MT_TRACKING_ID, -1);
    sync(kGestures);
    fingerOn = false;
    buttons &= ~kLeft;
}
void State::fingerCancel() {
    input(kGestures, EV_ABS, ABS_MT_SLOT, 0);
    input(kGestures, EV_ABS, ABS_MT_TOOL_TYPE, kMtToolPalm);
    sync(kGestures);
    input(kGestures, EV_ABS, ABS_MT_TOOL_TYPE, kMtToolFinger);
    ALOGI("hwc3-wayland: pointer touch cancelled on task %d", pressWindow);
    fingerUp();
}

// ---- Pointer Capture (State::lockedPointer)

namespace {

void pointerLocked(void* data, zwp_locked_pointer_v1*) {
    auto* st = static_cast<State*>(data);
    st->captureLocked = true;
    st->relX = st->relY = 0;
    ALOGI("hwc3-wayland: Pointer Capture: the desktop holds the pointer on task %d", st->captureTask);
}
void pointerUnlocked(void* data, zwp_locked_pointer_v1*) {
    static_cast<State*>(data)->captureEnd("the compositor ended the lock", true);
}
const zwp_locked_pointer_v1_listener kLocked = {pointerLocked, pointerUnlocked};
// the pointer's motion while locked: unaccelerated (a captured mouse's counts, as AOSP gives them without acceleration)
void relativeMotion(void* data, zwp_relative_pointer_v1*, uint32_t hi, uint32_t lo, wl_fixed_t, wl_fixed_t, wl_fixed_t dx,
                    wl_fixed_t dy) {
    auto* st = static_cast<State*>(data);
    if (!st->captureLocked) return;
    st->relX += wl_fixed_to_double(dx), st->relY += wl_fixed_to_double(dy);
    const int32_t x = static_cast<int32_t>(std::trunc(st->relX)), y = static_cast<int32_t>(std::trunc(st->relY));
    if (x == 0 && y == 0) return;
    st->relX -= x, st->relY -= y;
    const int64_t us = static_cast<int64_t>((uint64_t{hi} << 32) | lo), now = nowNs();
    const int64_t when = us * 1000 <= now && now - us * 1000 <= 10000000000 ? us * 1000 : now;   // (as eventNs)
    if (x != 0) st->inputAt(when, kRelative, EV_REL, REL_X, x);
    if (y != 0) st->inputAt(when, kRelative, EV_REL, REL_Y, y);
    st->syncAt(kRelative, when);
}
const zwp_relative_pointer_v1_listener kRelativeL = {relativeMotion};

}  // namespace

// The reader's Pointer Capture came or went (the source's kPointerCapture)
void State::capture(bool on) {
    if (!on) {
        captureEnd("Android ended it", false);
        return;
    }
    if (lockedPointer != nullptr) return;
    if (pointerConstraints == nullptr || relativePointers == nullptr || pointer == nullptr) {
        ALOGW("hwc3-wayland: Pointer Capture: the compositor has %s: the pointer stays the desktop's",
              pointer == nullptr ? "no pointer on its seat" : "no zwp_pointer_constraints_v1 or zwp_relative_pointer_manager_v1");
        return;
    }
    const int32_t id = keyboard != nullptr ? keyboardTask : activeTask;
    Task* t = taskById(id);
    if (t == nullptr || t->surface == nullptr) {
        ALOGW("hwc3-wayland: Pointer Capture: no window of Android's has the keyboard: the pointer stays the desktop's");
        return;
    }
    if (two.on) fingersEnd("Pointer Capture");
    wl_region* area = wl_compositor_create_region(compositor);   // the window, not its shadow and band
    wl_region_add(area, t->margin, t->margin, logical(t->w), logical(t->h));
    lockedPointer = zwp_pointer_constraints_v1_lock_pointer(pointerConstraints, t->surface, pointer, area,
                                                            ZWP_POINTER_CONSTRAINTS_V1_LIFETIME_ONESHOT);
    wl_region_destroy(area);
    zwp_locked_pointer_v1_add_listener(lockedPointer, &kLocked, this);
    relativePointer = zwp_relative_pointer_manager_v1_get_relative_pointer(relativePointers, pointer);
    zwp_relative_pointer_v1_add_listener(relativePointer, &kRelativeL, this);
    captureTask = t->id;
    ALOGI("hwc3-wayland: Pointer Capture: the pointer locked on task %d's window (once it is over it)", t->id);
}
// The lock ends: Android ended the capture, or the desktop did (desktops: the source ends Android's). The relative mouse's
// buttons held are let go; the mouse tool goes on from where the pointer was held
void State::captureEnd(const char* why, bool desktops) {
    if (lockedPointer == nullptr) return;
    zwp_locked_pointer_v1_destroy(lockedPointer);
    zwp_relative_pointer_v1_destroy(relativePointer);
    lockedPointer = nullptr, relativePointer = nullptr;
    captureLocked = false;
    if (relButtons != 0) {
        for (uint32_t i = 0; i < 32; i++)
            if (relButtons & (1u << i)) input(kRelative, EV_KEY, static_cast<int32_t>(BTN_MOUSE + i), 0);
        sync(kRelative);
        relButtons = 0;
    }
    ALOGI("hwc3-wayland: Pointer Capture: the lock on task %d ended: %s", captureTask, why);
    captureTask = 0;
    if (desktops) {
        const WireEvent w{nowNs(), kSeatDevice, kSeatCaptureEnd, 0, 0};
        sendInput(&w, sizeof(w));
    }
}

}  // namespace aidl::android::hardware::graphics::composer3::impl

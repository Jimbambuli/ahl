// The desktop's touch screen (wl_touch).
#include "WaylandState.h"

#include <inttypes.h>

namespace aidl::android::hardware::graphics::composer3::impl {

namespace {

constexpr double kContactMm = 7;   // a finger's contact where nothing tells it (a usual fingertip's)

}  // namespace

int32_t contact() { return static_cast<int32_t>(std::lround(kContactMm / 25.4 * displayDpi())); }   // ... in display pixels

namespace {

// The compositor's time of an event (its ms of CLOCK_MONOTONIC, 32 bits, as KWin, Mutter and Weston stamp wl_touch) as
// CLOCK_MONOTONIC ns: what the reader takes as the event's time (velocities and flings of events that come bunched). A time
// not of that clock (in the future, or older than 10 s) is the arrival's
int64_t eventNs(uint32_t ms) {
    const int64_t now = nowNs();
    const uint32_t age = static_cast<uint32_t>(now / 1000000) - ms;
    return age <= 10000 ? now - int64_t{age} * 1000000 : now;
}

}  // namespace

// ---- the desktop's touch screen (State::touch)

namespace {

void touchDown(void* data, wl_touch*, uint32_t serial, uint32_t time, wl_surface* s, int32_t id, wl_fixed_t x, wl_fixed_t y) {
    auto* st = static_cast<State*>(data);
    State::Task* t = s != nullptr ? st->taskOf(s) : nullptr;
    const double lx = wl_fixed_to_double(x), ly = wl_fixed_to_double(y);
    if (t == nullptr) return;
    // the user's input on this window, as a button's (activation, move)
    t->inputSerial = serial, t->inputAt = nowNs(), t->pressSerial = serial;
    st->seatSerial = serial;
    const double m = t->margin;
    const int32_t window = st->windowAt(t, lx, ly);
    if ((t->covered() && window == t->id) || lx < m || ly < m || lx >= m + t->w / st->scale || ly >= m + t->h / st->scale) {
        ALOGI("hwc3-wayland: touch %d down on task %d off Android's window (%s): not Android's", id, t->id,
              t->covered() ? "its task is hidden" : "its shadow");
        return;
    }
    int32_t slot = 0;   // the first one free
    auto used = [st](int32_t k) {
        return std::any_of(st->touches.begin(), st->touches.end(), [k](const auto& p) { return p.second.slot == k; });
    };
    while (slot < kTouchSlots && used(slot)) slot++;
    if (slot == kTouchSlots) {
        ALOGW("hwc3-wayland: touch %d down on task %d: more than %d points, not Android's", id, t->id, kTouchSlots);
        return;
    }
    if (st->two.on) st->fingersEnd("a touch");
    st->touches[id] = {.slot = slot, .task = t->id, .window = window};
    const int64_t when = eventNs(time);
    st->touchTrackingId = (st->touchTrackingId + 1) & 0xffff;
    st->inputAt(when, kTouchScreen, EV_ABS, ABS_MT_SLOT, slot);
    st->inputAt(when, kTouchScreen, EV_ABS, ABS_MT_TRACKING_ID, st->touchTrackingId);
    st->contactPut(kTouchScreen, when, contact(), contact());   // (until wl_touch.shape tells it)
    st->touchPut(t, lx, ly, when, window);
    ALOGI("hwc3-wayland: touch %d down on task %d at %d,%d (slot %d) at the compositor's %u ms, %" PRId64 " us before it came",
          id, window, st->displayX(t, lx), st->displayY(t, ly), slot, time, (nowNs() - when) / 1000);
}
void touchUp(void* data, wl_touch*, uint32_t serial, uint32_t time, int32_t id) {
    auto* st = static_cast<State*>(data);
    auto it = st->touches.find(id);
    if (it == st->touches.end()) return;
    if (State::Task* t = st->taskById(it->second.task)) t->inputSerial = serial, t->inputAt = nowNs();
    st->seatSerial = serial;
    if (st->heldTouch) return;   // (lifted for Android with "drag released")
    if (st->dragOut && st->dragOut->touch == id) st->dragOut.reset();   // the app's drag ended in its window: Android's
    const int64_t when = eventNs(time);
    st->inputAt(when, kTouchScreen, EV_ABS, ABS_MT_SLOT, it->second.slot);
    st->inputAt(when, kTouchScreen, EV_ABS, ABS_MT_TRACKING_ID, -1);
    st->touchReport = true, st->touchWhen = when;
    ALOGI("hwc3-wayland: touch %d up on task %d (slot %d)", id, it->second.task, it->second.slot);
    st->touches.erase(it);
}
void touchMotion(void* data, wl_touch*, uint32_t time, int32_t id, wl_fixed_t x, wl_fixed_t y) {
    auto* st = static_cast<State*>(data);
    auto it = st->touches.find(id);
    State::Task* t = it != st->touches.end() ? st->taskById(it->second.task) : nullptr;
    if (t == nullptr || t->surface == nullptr || st->heldTouch) return;   // (its window went: the point stays where it was until it lifts)
    if (st->dragOut && st->dragOut->touch == id && st->outside(t, wl_fixed_to_double(x), wl_fixed_to_double(y))) {
        st->dragOutOf(t);
        return;
    }
    const int64_t when = eventNs(time);
    st->inputAt(when, kTouchScreen, EV_ABS, ABS_MT_SLOT, it->second.slot);
    st->touchPut(t, wl_fixed_to_double(x), wl_fixed_to_double(y), when, it->second.window);
}

}  // namespace

void touchFrame(void* data, wl_touch*) {
    auto* st = static_cast<State*>(data);
    if (!st->touchReport) return;
    st->touchReport = false;
    st->syncAt(kTouchScreen, st->touchWhen);
}
// the compositor took the points (a gesture of its own): palms, which the reader cancels, then lifted
void touchCancel(void* data, wl_touch*) {
    auto* st = static_cast<State*>(data);
    if (st->heldTouch) return;   // the compositor took the point for the drag made of the app's
    if (st->dragOut && st->dragOut->touch != -1) st->dragOut.reset();
    st->touchReport = false;
    if (st->touches.empty()) {
        st->pending.erase(std::remove_if(st->pending.begin(), st->pending.end(),
                                         [](const WireEvent& w) { return w.device == kTouchScreen; }), st->pending.end());
        return;
    }
    const int64_t when = nowNs();
    for (const auto& [id, p] : st->touches) {
        st->inputAt(when, kTouchScreen, EV_ABS, ABS_MT_SLOT, p.slot);
        st->inputAt(when, kTouchScreen, EV_ABS, ABS_MT_TOOL_TYPE, kMtToolPalm);
    }
    st->syncAt(kTouchScreen, when);
    for (const auto& [id, p] : st->touches) {
        st->inputAt(when, kTouchScreen, EV_ABS, ABS_MT_SLOT, p.slot);
        st->inputAt(when, kTouchScreen, EV_ABS, ABS_MT_TOOL_TYPE, kMtToolFinger);
        st->inputAt(when, kTouchScreen, EV_ABS, ABS_MT_TRACKING_ID, -1);
    }
    st->syncAt(kTouchScreen, when);
    ALOGI("hwc3-wayland: touch cancelled by the compositor: %zu points", st->touches.size());
    st->touches.clear();
}

namespace {

// the contact's ellipse, in the surface's logical pixels
void touchShape(void* data, wl_touch*, int32_t id, wl_fixed_t major, wl_fixed_t minor) {
    auto* st = static_cast<State*>(data);
    const auto it = st->touches.find(id);
    if (it == st->touches.end() || st->heldTouch || major <= 0 || minor <= 0) return;
    if (!st->touchReport) st->touchWhen = nowNs();
    st->inputAt(st->touchWhen, kTouchScreen, EV_ABS, ABS_MT_SLOT, it->second.slot);
    st->contactPut(kTouchScreen, st->touchWhen, static_cast<int32_t>(std::lround(wl_fixed_to_double(major) * st->scale)),
                   static_cast<int32_t>(std::lround(wl_fixed_to_double(minor) * st->scale)));
    st->touchReport = true;
}
void touchOrientation(void*, wl_touch*, int32_t, wl_fixed_t) {}
const wl_touch_listener kTouchL = {touchDown, touchUp, touchMotion, touchFrame, touchCancel, touchShape, touchOrientation};

}  // namespace

void State::takeTouch() {
    if (touch != nullptr || seat == nullptr) return;
    touch = wl_seat_get_touch(seat);
    wl_touch_add_listener(touch, &kTouchL, this);
    ALOGI("hwc3-wayland: the seat has touch: the world's touch screen");
    seatTouch();
}
// to the EventHub source: whether the seat has touch, when it changed and again when the source connects
void State::seatTouch() {
    const WireEvent w{nowNs(), kSeatDevice, kSeatTouch, 0, touch != nullptr ? 1 : 0};
    sendInput(&w, sizeof(w));
}
// a point at (lx, ly) of its window's surface (logical) -> display pixels -> the touch screen's axes (in the slot chosen)
void State::touchPut(const Task* t, double lx, double ly, int64_t when, int32_t window) {
    const double x = t->x + (lx - t->margin) * scale, y = t->y + (ly - t->margin) * scale;
    on(kTouchScreen, window);
    inputAt(when, kTouchScreen, EV_ABS, ABS_MT_POSITION_X, static_cast<int32_t>(std::lround(x * touchWidth / displayWidth)));
    inputAt(when, kTouchScreen, EV_ABS, ABS_MT_POSITION_Y, static_cast<int32_t>(std::lround(y * touchHeight / displayHeight)));
    touchReport = true, touchWhen = when;
}

}  // namespace aidl::android::hardware::graphics::composer3::impl

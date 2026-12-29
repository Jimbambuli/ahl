// Touch gestures of the desktop's pointer: a touchpad's pinch and the wheel's shortcuts as two fingers.
#include "WaylandState.h"

namespace aidl::android::hardware::graphics::composer3::impl {

namespace {

// AOSP's ScaleGestureDetector scales from a span of config_minScalingSpan on (27 mm, 32 mm in a window from sw600dp on, at
// the display's dpi, displayDpi) and once the span changed by more than twice config_viewConfigurationTouchSlop (8 dp)
constexpr double kMinSpanMm = 27, kMinSpanLargeMm = 32, kLargeSwDp = 600, kSpanSlopDp = 16;
constexpr double kStrokeRoom = 1.7;           // the fingers slant where the window has less than this times the least span
constexpr double kZoomDetent = 1.25;          // Ctrl + wheel: a detent zooms by this (up: in), a part of one in proportion
constexpr double kTurnDetent = M_PI / 12;     // Ctrl + Shift + wheel: a detent turns by 15 degrees (down: clockwise)
constexpr int32_t kWheelTicks = 5;            // ... smoothly: the fingers move a detent's way in this many events
constexpr int64_t kTickNs = 16000000;         // ... this far apart
constexpr int64_t kWheelEndNs = 300000000;    // ... and lift when the wheel rested this long
// the seat keyboard's real modifiers (xkb's indices of Shift, Control, Mod1 and Mod4 are fixed: xkbcommon's builtin order)
constexpr uint32_t kModShift = 1u << 0, kModControl = 1u << 2, kModAlt = 1u << 3, kModSuper = 1u << 6;

}  // namespace

// ---- touch gestures (State::two): two fingers of the EventHub source's gesture touch screen around the pointer

// how far the fingers may be from cx, cy at angle a on the window of two.task: both stay inside it (display pixels; <= 0:
// the centre is not on it)
double State::fingersRoom(double cx, double cy, double a) {
    std::scoped_lock l(mu);
    auto it = tasks.find(two.task);
    if (it == tasks.end()) return 0;
    const Task* t = it->second.get();
    const double rx = std::min(cx - t->x, t->x + t->w - 1 - cx), ry = std::min(cy - t->y, t->y + t->h - 1 - cy);
    if (rx <= 0 || ry <= 0) return 0;
    const double c = std::fabs(std::cos(a)), s = std::fabs(std::sin(a));
    return std::min(c > 1e-6 ? rx / c : 1e9, s > 1e-6 ? ry / s : 1e9);
}
double State::pixelsPerDp(int32_t id) const {
    auto it = densities.find(id);
    return it != densities.end() ? it->second / 160.0 : scale;
}
// the least radius AOSP's detector scales at in the window of two.task (and a pixel for rounding)
double State::fingersLow() {
    std::scoped_lock l(mu);
    auto it = tasks.find(two.task);
    const bool large = it != tasks.end() && std::min(it->second->w, it->second->h) / pixelsPerDp(two.task) >= kLargeSwDp;
    return (large ? kMinSpanLargeMm : kMinSpanMm) / 25.4 * displayDpi() / 2 + 1;
}
// both fingers r from the centre of two.at: down (new tracking ids) or moved there; aside: both this many units to the right
void State::fingersPut(double r, int32_t aside) {
    const bool fresh = !two.down;
    on(kGestures, two.task);
    if (fresh) two.trackingId = (two.trackingId + 2) & 0xfffe;
    for (int32_t i = 0; i < 2; i++) {
        const double sign = i == 0 ? -1 : 1;
        const double x = two.at.cx + sign * r * std::cos(two.at.a), y = two.at.cy + sign * r * std::sin(two.at.a);
        input(kGestures, EV_ABS, ABS_MT_SLOT, i);
        if (fresh) input(kGestures, EV_ABS, ABS_MT_TRACKING_ID, two.trackingId + i);
        if (fresh) contactPut(kGestures, nowNs(), contact(), contact());
        input(kGestures, EV_ABS, ABS_MT_POSITION_X, static_cast<int32_t>(std::lround(x * touchWidth / displayWidth)) + aside);
        input(kGestures, EV_ABS, ABS_MT_POSITION_Y, static_cast<int32_t>(std::lround(y * touchHeight / displayHeight)));
    }
    sync(kGestures);
    two.down = true;
    two.r = r;
    if (fresh)
        ALOGI("hwc3-wayland: two fingers down on task %d around %.0f,%.0f, %.0f apart at %.1f degrees", two.task, two.at.cx,
              two.at.cy, 2 * r, two.at.a * 180 / M_PI);
}
void State::fingersLift() {
    for (int32_t i = 0; i < 2; i++) {
        input(kGestures, EV_ABS, ABS_MT_SLOT, i);
        input(kGestures, EV_ABS, ABS_MT_TRACKING_ID, -1);
    }
    sync(kGestures);
    two.down = two.started = false;
    two.settle = 0;
    ALOGI("hwc3-wayland: two fingers up on task %d", two.task);
}
// the gesture is at cx, cy now, zoomed and turned (radians) by this since its begin
void State::fingersTo(double cx, double cy, double zoom, double turn) {
    two.to = {.cx = cx, .cy = cy, .zoom = zoom, .a = two.slant + turn};
    two.pending = true;
    fingersStep(nowNs());
}
// the next event of the fingers on their way to two.to: down, at the stroke's start (past the slop), then the gesture's places;
// where they would leave the window or come closer than AOSP scales they lift there and a new stroke goes on
void State::fingersStep(int64_t now) {
    if (!two.on || now < two.next) return;
    const double room = fingersRoom(two.to.cx, two.to.cy, two.to.a);
    if (room < 1) {
        fingersEnd("the centre is off the window");
        return;
    }
    double dp;
    {
        std::scoped_lock l(mu);
        dp = pixelsPerDp(two.task);
    }
    const double low = std::min(fingersLow(), room), slop = kSpanSlopDp * dp / 2 + 1;
    const bool tight = room < low + 2 * slop;   // no room to scale in: one stroke, as far as it goes
    const double shown = two.at.zoom;
    two.at = two.to;
    if (!two.down) {
        two.at.zoom = shown;
        two.start = two.way > 0 ? low : two.way < 0 ? std::max(room - slop, low) : std::sqrt(low * room);
        two.scaleOf = two.start / shown;
        fingersPut(std::clamp(two.start - two.way * slop, 1.0, std::max(room, 1.0)));
        two.started = two.way == 0;
        two.next = now + kTickNs;
        return;
    }
    if (!two.started) {   // two ticks: a frame of the app's has this one last, its detector begins here
        two.at.zoom = shown;
        fingersPut(two.start);
        two.started = true;
        two.next = now + 2 * kTickNs;
        return;
    }
    const double r = two.to.zoom * two.scaleOf, there = std::clamp(r, low, room);
    if (!tight && std::fabs(r - there) > 0.5) {   // lift at the limit, a new stroke goes on from there
        two.way = std::fabs(std::log(two.to.zoom / shown)) < 1e-3 ? 0 : r > there ? 1 : -1;
        two.at.zoom = two.way == 0 ? shown : there / two.scaleOf;
        if (two.way != 0) fingersPut(there);
        fingersLift();
        two.next = now + kTickNs;
        return;
    }
    fingersPut(there);
    two.pending = false;
    two.settle = now + 2 * kTickNs;   // (a gesture's next event comes before)
}
void State::fingersTick(int64_t now) {
    if (!two.on) return;
    if (!two.started || two.pending) {
        fingersStep(now);
    } else if (two.settle != 0 && now >= two.settle) {
        // one unit towards the middle, as far apart: AOSP's InputConsumer keeps its resampled place while a finger's stays the same
        fingersPut(two.r, two.at.cx < displayWidth / 2.0 ? 1 : -1);
        two.settle = 0;
    } else if (two.settle == 0 && two.ending != nullptr) {
        fingersEnd(two.ending);
    }
}
// a gesture begins at cx, cy: its zoom goes in (way 1), out (-1) or it turns (0). The fingers lie side by side; where the
// window is too narrow for that they slant as much as they need
void State::fingersStart(double cx, double cy, int32_t way) {
    if (two.on) fingersEnd("another gesture");
    if (hovering) pointerOut();   // the mouse tool leaves (AOSP's touchpad pinch too: hover exit first)
    two = Fingers{.on = true, .task = pointerTask->id, .way = way, .trackingId = two.trackingId};
    const double rx = fingersRoom(cx, cy, 0), ry = fingersRoom(cx, cy, M_PI / 2);
    two.slant = std::min(std::acos(std::min(1.0, rx / (kStrokeRoom * fingersLow()))), std::atan2(ry, rx));
    fingersTo(cx, cy, 1, 0);
}
void State::fingersEnd(const char* why) {
    if (!two.on) return;
    if (two.down) fingersLift();
    ALOGI("hwc3-wayland: the two fingers' gesture on task %d ended: %s", two.task, why);
    const int32_t task = two.task;
    two.on = false;
    wheelGesture.on = false;
    pad.on = false;
    if (pointerTask != nullptr && pointerTask->id == task && band == 0 && !coveredAt(pointerTask, px, py)) pointerIn();
}
// Ctrl (+ Shift) + wheel over a window whose app takes the shortcuts: a pinch (a turn) of two fingers around the pointer
// (wheel down: zoom out, turn clockwise); true: the wheel's motion is the fingers'
bool State::wheelShortcut(int32_t v120) {
    if (pointerTask == nullptr || noShortcuts.count(pointerTask->id) != 0 || buttons != 0 || pad.on) return false;
    if (!(modifiers & kModControl) || (modifiers & (kModAlt | kModSuper))) return false;
    const bool turn = (modifiers & kModShift) != 0;
    const int64_t now = nowNs();
    if (wheelGesture.on && wheelGesture.turn != turn) fingersEnd("the other shortcut");
    if (!wheelGesture.on) {
        const double cx = pointerTask->x + (px - pointerTask->margin) * scale, cy = pointerTask->y + (py - pointerTask->margin) * scale;
        // the stroke starts where it has most room: a zoom in close, a zoom out apart, a turn halfway
        fingersStart(cx, cy, turn ? 0 : v120 < 0 ? 1 : -1);
        if (!two.on) return true;
        wheelGesture = WheelGesture{.on = true, .turn = turn};
        ALOGI("hwc3-wayland: Ctrl%s + wheel on task %d: two fingers %s", turn ? " + Shift" : "", two.task,
              turn ? "turn" : "pinch");
    }
    const double detents = v120 / 120.0;
    if (turn) wheelGesture.angleWanted += detents * kTurnDetent; else wheelGesture.logWanted -= detents * std::log(kZoomDetent);
    wheelGesture.ticksLeft = kWheelTicks;
    wheelGesture.nextTick = now;
    wheelGesture.last = now;
    ALOGI("hwc3-wayland: wheel %d (1/120) on task %d: %s now %.4f", -v120, two.task, turn ? "angle" : "zoom",
          turn ? wheelGesture.angleWanted * 180 / M_PI : std::exp(wheelGesture.logWanted));
    wheelTick(now);
    return true;
}
void State::wheelTick(int64_t now) {
    WheelGesture& g = wheelGesture;
    if (!g.on || fingersBusy(now)) return;
    if (g.ticksLeft > 0 && now >= g.nextTick) {
        g.logAt += (g.logWanted - g.logAt) / g.ticksLeft;
        g.angleAt += (g.angleWanted - g.angleAt) / g.ticksLeft;
        g.ticksLeft--;
        g.nextTick = now + kTickNs;
        fingersTo(two.to.cx, two.to.cy, std::exp(g.logAt), g.angleAt);
        return;
    }
    if (g.ticksLeft == 0 && now - g.last >= kWheelEndNs) fingersEnd("the wheel rested");
}
// how long the loop may wait (ns): until the fingers' next step, the wheel's gesture's next tick or its end, else 100 ms
int64_t State::wheelTimeout(int64_t now) const {
    const WheelGesture& g = wheelGesture;
    if (fingersBusy(now)) return std::clamp<int64_t>(two.next - now, 1000000, 100000000);
    if (two.on && two.settle != 0) return std::clamp<int64_t>(two.settle - now, 1000000, 100000000);
    if (two.on && two.ending != nullptr) return 1000000;
    if (!g.on) return 100000000;
    const int64_t at = g.ticksLeft > 0 ? g.nextTick : g.last + kWheelEndNs;
    return std::clamp<int64_t>(at - now, 1000000, 100000000);
}

namespace {

// a touchpad's gestures (zwp_pointer_gestures_v1). Pinch: two fingers around the pointer, apart as the touchpad's scale
// says, turned by its rotation, their centre moved by its dx, dy (logical pixels)
void pinchBegin(void* data, zwp_pointer_gesture_pinch_v1*, uint32_t, uint32_t, wl_surface* s, uint32_t fingers) {
    auto* st = static_cast<State*>(data);
    if (st->two.on) st->fingersEnd("a touchpad's pinch");
    State::Task* t = st->pointerTask;
    if (t == nullptr || t->surface != s || st->band != 0 || st->buttons != 0 || t->covered()) {
        ALOGI("hwc3-wayland: touchpad pinch of %u fingers not on a window of Android's", fingers);
        return;
    }
    st->pad.x = t->x + (st->px - t->margin) * st->scale, st->pad.y = t->y + (st->py - t->margin) * st->scale;
    st->pad.dx = st->pad.dy = st->pad.turn = 0;
    st->pad.task = t->id;
    st->pad.on = true;
    ALOGI("hwc3-wayland: touchpad pinch of %u fingers on task %d", fingers, t->id);
}
void pinchUpdate(void* data, zwp_pointer_gesture_pinch_v1*, uint32_t, wl_fixed_t dx, wl_fixed_t dy, wl_fixed_t scale,
                 wl_fixed_t rotation) {
    auto* st = static_cast<State*>(data);
    if (!st->pad.on) return;
    st->pad.dx += wl_fixed_to_double(dx), st->pad.dy += wl_fixed_to_double(dy);
    const double z = wl_fixed_to_double(scale), turn = wl_fixed_to_double(rotation) * M_PI / 180;
    ALOGI("hwc3-wayland: touchpad pinch scale %.4f rotation %+.2f moved %+.1f,%+.1f", z, wl_fixed_to_double(rotation),
          st->pad.dx, st->pad.dy);
    st->pad.turn += turn;
    const double cx = st->pad.x + st->pad.dx * st->scale, cy = st->pad.y + st->pad.dy * st->scale;
    if (!st->two.on) {
        if (st->pointerTask == nullptr || st->pointerTask->id != st->pad.task || st->buttons != 0) {
            st->pad.on = false;
            return;
        }
        const bool zooms = std::fabs(z - 1) >= 0.01;
        if (!zooms && std::fabs(st->pad.turn) < M_PI / 180) return;
        st->fingersStart(cx, cy, !zooms ? 0 : z > 1 ? 1 : -1);
        if (!st->two.on) return;
    }
    st->fingersTo(cx, cy, z, st->pad.turn);
}
void pinchEnd(void* data, zwp_pointer_gesture_pinch_v1*, uint32_t, uint32_t, int32_t cancelled) {
    auto* st = static_cast<State*>(data);
    if (!st->pad.on) return;
    st->pad.on = false;
    if (cancelled) st->fingersEnd("the touchpad's pinch cancelled"); else st->two.ending = "the touchpad's pinch ended";
}
const zwp_pointer_gesture_pinch_v1_listener kPinch = {pinchBegin, pinchUpdate, pinchEnd};
// swipe and hold: nothing of them reaches an app (State::pointerGestures)
void swipeBegin(void* data, zwp_pointer_gesture_swipe_v1*, uint32_t, uint32_t, wl_surface*, uint32_t fingers) {
    auto* st = static_cast<State*>(data);
    ALOGI("hwc3-wayland: touchpad swipe of %u fingers on task %d: no app's (AOSP gives it to the system's navigation)", fingers,
          st->pointerTask != nullptr ? st->pointerTask->id : 0);
}
void swipeUpdate(void*, zwp_pointer_gesture_swipe_v1*, uint32_t, wl_fixed_t, wl_fixed_t) {}
void swipeEnd(void*, zwp_pointer_gesture_swipe_v1*, uint32_t, uint32_t, int32_t cancelled) {
    ALOGI("hwc3-wayland: touchpad swipe %s", cancelled ? "cancelled" : "ended");
}
const zwp_pointer_gesture_swipe_v1_listener kSwipe = {swipeBegin, swipeUpdate, swipeEnd};
void holdBegin(void* data, zwp_pointer_gesture_hold_v1*, uint32_t, uint32_t, wl_surface*, uint32_t fingers) {
    auto* st = static_cast<State*>(data);
    ALOGI("hwc3-wayland: touchpad hold of %u fingers on task %d: no app's (AOSP: it stops a touchpad scroll's fling, the"
          " wheel here does not fling)", fingers, st->pointerTask != nullptr ? st->pointerTask->id : 0);
}
void holdEnd(void*, zwp_pointer_gesture_hold_v1*, uint32_t, uint32_t, int32_t cancelled) {
    ALOGI("hwc3-wayland: touchpad hold %s", cancelled ? "cancelled" : "ended");
}
const zwp_pointer_gesture_hold_v1_listener kHold = {holdBegin, holdEnd};

}  // namespace

// the gestures of the seat's pointer, once both are there (the compositor's global and the pointer, in either order)
void State::takeGestures() {
    if (pointerGestures == nullptr || pointer == nullptr || pinchGesture != nullptr) return;
    pinchGesture = zwp_pointer_gestures_v1_get_pinch_gesture(pointerGestures, pointer);
    zwp_pointer_gesture_pinch_v1_add_listener(pinchGesture, &kPinch, this);
    swipeGesture = zwp_pointer_gestures_v1_get_swipe_gesture(pointerGestures, pointer);
    zwp_pointer_gesture_swipe_v1_add_listener(swipeGesture, &kSwipe, this);
    if (zwp_pointer_gestures_v1_get_version(pointerGestures) >= ZWP_POINTER_GESTURES_V1_GET_HOLD_GESTURE_SINCE_VERSION) {
        holdGesture = zwp_pointer_gestures_v1_get_hold_gesture(pointerGestures, pointer);
        zwp_pointer_gesture_hold_v1_add_listener(holdGesture, &kHold, this);
    }
    ALOGI("hwc3-wayland: the pointer's gestures (zwp_pointer_gestures_v1 %u): pinch, swipe%s",
          zwp_pointer_gestures_v1_get_version(pointerGestures), holdGesture != nullptr ? ", hold" : "");
}

}  // namespace aidl::android::hardware::graphics::composer3::impl

// The windows: toplevels and layer surfaces, their size, states, shadow, icon, session and activation.
#include "WaylandState.h"

#include <inttypes.h>
#include <unistd.h>

namespace aidl::android::hardware::graphics::composer3::impl {

namespace {

// a start by the app of the active window is the user's (an activation with the serial of the user's input there) only within
// AOSP's grace period after that input: ActivityTaskManagerService.ACTIVITY_BG_START_GRACE_PERIOD_MS, the time an app may still
// start activities after its last one started or finished. A start by a timer later comes
// without the focus, as a start without the user's input
constexpr int64_t kStartGraceNs = 10000000000;

}  // namespace

const char* inputText(uint32_t input) {
    switch (input & (kNotTouchable | kNotFocusable)) {
        case kNotTouchable: return " not touchable (no decoration, an empty input region)";
        case kNotFocusable: return " not focusable (never activated by the bridge)";
        case kNotTouchable | kNotFocusable:
            return " not touchable (no decoration, an empty input region), not focusable (never activated by the bridge)";
        default: return " touchable and focusable";
    }
}

namespace {

// A window that decorates itself (xdg-decoration client side, or a compositor without it): its shadow and the band around it
// to resize it from, as the desktop's windows of that kind have them (GTK's client-side decorations: the toplevel's surface
// is larger than the window, its window geometry the window). Neutral until the desktop's style comes from its Settings
// portal: libadwaita's window.csd (its style sheet, libadwaita 1.10): corners of 15 px, box-shadows
// 0 0 14px 5px 15 %, 0 0 5px 2px 10 %, 0 0 0 1px 5 % black focused, 0 0 10px 5px 8 %, 0 0 0 1px 5 % unfocused; the band
// 12 px wide (logical pixels). The shadow lies outside the window's shape only; the window's own corners are its contents'.
struct BoxShadow {
    int32_t y, blur, spread;
    uint8_t alpha;   // of black, 0..255
};
constexpr BoxShadow kShadowFocused[] = {{0, 14, 5, 38}, {0, 5, 2, 26}, {0, 0, 1, 13}};
constexpr BoxShadow kShadowUnfocused[] = {{0, 10, 5, 20}, {0, 0, 1, 13}, {0, 0, 0, 0}};

// the signed distance of (x, y) to a rectangle with round corners (half sizes hw, hh, radius r) around (0, 0): < 0 inside
double roundedDistance(double x, double y, double hw, double hh, double r) {
    const double qx = std::fabs(x) - hw + r, qy = std::fabs(y) - hh + r;
    const double ox = std::max(qx, 0.0), oy = std::max(qy, 0.0);
    return std::sqrt(ox * ox + oy * oy) + std::min(std::max(qx, qy), 0.0) - r;
}

// the shadow's alpha at (x, y) from the window's centre (logical pixels) of a window of half sizes hw, hh: CSS box-shadows of
// its shape (a blur as a Gaussian of sigma blur / 2, as GTK and browsers draw it), outside that shape only (anti-aliased)
double shadowAlpha(double x, double y, double hw, double hh, const BoxShadow* shadows) {
    const double outside = std::clamp(roundedDistance(x, y, hw, hh, kCornerRadius) + 0.5, 0.0, 1.0);
    if (outside <= 0) return 0;
    double keep = 1;   // 1 - the alpha of the shadows over each other
    for (size_t i = 0; i < 3; i++) {
        const BoxShadow& l = shadows[i];
        if (l.alpha == 0) continue;
        const double d = roundedDistance(x, y - l.y, hw + l.spread, hh + l.spread, std::max(kCornerRadius + l.spread, 0));
        const double a = l.blur > 0 ? 0.5 * std::erfc(d / (l.blur / 2.0 * M_SQRT2)) : std::clamp(0.5 - d, 0.0, 1.0);
        keep *= 1 - a * l.alpha / 255.0;
    }
    return (1 - keep) * outside;
}

// ---- xdg_wm_base, xdg_surface, xdg_toplevel, decoration

void wmPing(void*, xdg_wm_base* wm, uint32_t serial) { xdg_wm_base_pong(wm, serial); }

}  // namespace

const xdg_wm_base_listener kWm = {wmPing};

namespace {

void surfaceConfigure(void* data, xdg_surface* xs, uint32_t serial) {
    auto* t = static_cast<State::Task*>(data);
    std::scoped_lock l(t->st->mu);
    if (t->configured) {   // a new size: acknowledged with the commit that shows it (commit), else now
        // (the size it has, while the task is still on its way to another one, is a new size too)
        const bool resize = !t->system() && t->askedW > 0 && t->askedH > 0 &&
                (t->askedW != t->st->logical(t->w) || t->askedH != t->st->logical(t->h) ||
                 (t->toldW != 0 && (t->askedW != t->st->logical(t->toldW) || t->askedH != t->st->logical(t->toldH))));
        if (!resize) {
            t->configures.clear();
            xdg_surface_ack_configure(xs, serial);
            // the same size: a change of the decoration, focus or states shows now (the shadow, the window's place in its
            // surface), not with the app's next frame
            if (t->shown && (t->inset() != t->margin || (t->margin > 0 && t->shadow.focused != t->activated))) {
                t->st->commit(t);
                wl_display_flush(t->st->dpy);
            }
            return;
        }
        t->configures.push_back({serial, t->askedW, t->askedH, t->w, t->h});
        return;
    }
    if (t->awaitsFullscreen) {   // no frame before the answer: the window would show at another size first
        t->awaitsFullscreen = false;
        return;
    }
    // a frame at another size than the one restored would move the window once it follows: KWin centres a size of the client's own.
    // Fullscreen it would take that size for the window's and ask for it from then on
    if ((t->restored || t->fullscreen) && t->resizing) {
        if (t->awaitsSize == 0) t->awaitsSize = nowNs();
        t->configures = {{serial, t->askedW, t->askedH, t->w, t->h}};
        ALOGI("hwc3-wayland: task %d: waits for its restored size %dx%d", t->id, t->askedW, t->askedH);
        return;
    }
    t->st->configureFirst(t, serial);
    t->st->commitFirst(t);
}
const xdg_surface_listener kSurface = {surfaceConfigure};

void toplevelConfigure(void* data, xdg_toplevel*, int32_t width, int32_t height, wl_array* states) {
    auto* t = static_cast<State::Task*>(data);
    bool activated = false, maximized = false, fullscreen = false, tiled = false, suspended = false;
    const uint32_t* s = static_cast<const uint32_t*>(states->data);
    for (size_t i = 0; i < states->size / sizeof(uint32_t); i++) {
        switch (s[i]) {
            case XDG_TOPLEVEL_STATE_ACTIVATED: activated = true; break;
            case XDG_TOPLEVEL_STATE_MAXIMIZED: maximized = true; break;
            case XDG_TOPLEVEL_STATE_FULLSCREEN: fullscreen = true; break;
            case XDG_TOPLEVEL_STATE_TILED_LEFT:
            case XDG_TOPLEVEL_STATE_TILED_RIGHT:
            case XDG_TOPLEVEL_STATE_TILED_TOP:
            case XDG_TOPLEVEL_STATE_TILED_BOTTOM: tiled = true; break;
            case XDG_TOPLEVEL_STATE_SUSPENDED: suspended = true; break;
            default: break;
        }
    }
    if (activated) t->attention = false;
    const int32_t wasActive = t->st->activeTask;
    const bool back = activated && !t->activated;
    if (activated != t->activated) {
        t->activated = activated;
        if (activated) t->st->activeTask = t->id;
        else if (t->st->activeTask == t->id) t->st->activeTask = 0;
        t->st->seatFocus();
        t->st->tell("%s %d", activated ? "focus" : "blur", t->id);
        if (t->system())
            ALOGI("hwc3-wayland: task %d: %s%s", t->id, activated ? "activated" : "not activated",
                  activated && (t->input & kNotFocusable) ? " by the desktop (not focusable: the bridge never asks for it)" : "");
    }
    {   // the states apply with the commit that answers this configure (surfaceConfigure)
        std::scoped_lock l(t->st->mu);
        const bool floating = !maximized && !fullscreen && !tiled;
        // a window restored has the place and the size of the desktop's session; a size chosen in AHL Settings since then, or one
        // that is not to be remembered, is the task's: it goes into the session with the window's first frame
        const bool own = !t->configured && t->restored && t->st->ownSizes.count(t->id) != 0;
        const bool unmaximize = own && maximized && !fullscreen && !t->unmaximized;
        if (unmaximize) {   // (its answer is waited for as fullscreen's)
            t->unmaximized = t->awaitsFullscreen = true;
            xdg_toplevel_unset_maximized(t->toplevel);
        }
        if (unmaximize || (own && floating)) width = height = 0;
        // a window's first configure says whether the desktop maximizes all (a phone's shell), unless it restores that window
        if (!t->system() && !t->child && !t->restored && (floating || (maximized && !t->configured))) {
            t->st->maximizes = maximized, t->st->maximizesKnown = true;
            t->st->tellDesktop();
        }
        if (t->wantsFullscreen && !fullscreen && !(t->st->maximizesKnown ? t->st->maximizes : maximized)) {
            xdg_toplevel_set_fullscreen(t->toplevel, nullptr);
            t->awaitsFullscreen = true;
            ALOGI("hwc3-wayland: task %d: fullscreen from the start, the desktop does not maximize", t->id);
        }
        t->wantsFullscreen = false;
        // a configure of the window's own size restates it (KWin's of the fullscreen size after fullscreen, before the window
        // shows the size asked for): the size asked before stays
        const bool aspect = !t->system() && !maximized && !fullscreen && !tiled && t->st->aspects.count(t->id) != 0;
        const bool restated = width == t->st->logical(t->w) && height == t->st->logical(t->h);
        if (!aspect || !restated) t->askedW = width, t->askedH = height;
        t->maximized = maximized, t->fullscreen = fullscreen, t->tiled = tiled, t->suspended = suspended;
        if (aspect && !restated && width > 0 && height > 0) {
            t->boxW = width, t->boxH = height;
            t->st->keepAspect(t);
        }
        if (!t->system()) {
            t->st->tellState(t);
            if (suspended || back) t->leaving = false;
            t->st->updateAway(t);
            t->st->keepPlace(t);   // (back before the desktop told that it was away)
            t->st->resize(t);
        }
        if (t->st->activeTask != wasActive) t->st->overlaysFollow();   // (told above: Android's focus is the window's)
    }
}
// The desktop closes a window: a task's is removed (the broker); a system dialog's gets Back, as its Escape key does
// (Dialog.cancel: the crash dialog closes the app as its button does; one that cannot be cancelled, the ANR dialog, stays
// and is answered in it). Back goes to Android's focused window: told only while the dialog is the desktop's active one, which
// has Android's focus too, else answered in the dialog
void toplevelClose(void* data, xdg_toplevel*) {
    auto* t = static_cast<State::Task*>(data);
    if (t->uid != 0) {   // an app's window of no task: Android has no close for it (its app removes it)
        ALOGI("hwc3-wayland: task %d: the desktop's close of a window of no task of uid %d: it stays (its app removes it)", t->id,
              t->uid);
        return;
    }
    if (t->system()) {
        if (!t->activated) {
            ALOGI("hwc3-wayland: task %d: the desktop's close of a system dialog not active: answered in the dialog", t->id);
            return;
        }
        ALOGI("hwc3-wayland: task %d: the desktop's close of a system dialog: Back to it", t->id);
    }
    t->st->tell("close %d", t->id);
}
void toplevelBounds(void* data, xdg_toplevel*, int32_t width, int32_t height) {
    auto* t = static_cast<State::Task*>(data);
    if (t->system() || width <= 0 || height <= 0) return;   // (0: the desktop does not know it)
    std::scoped_lock l(t->st->mu);
    t->st->boundsW = width, t->st->boundsH = height;
    t->st->tellDesktop();
}
void toplevelCapabilities(void* data, xdg_toplevel*, wl_array* capabilities) {
    auto* t = static_cast<State::Task*>(data);
    State* st = t->st;
    const uint32_t* c = static_cast<const uint32_t*>(capabilities->data);
    const uint32_t* end = c + capabilities->size / sizeof(uint32_t);
    const bool minimize = std::find(c, end, XDG_TOPLEVEL_WM_CAPABILITIES_MINIMIZE) != end;
    const bool menu = std::find(c, end, XDG_TOPLEVEL_WM_CAPABILITIES_WINDOW_MENU) != end;
    std::scoped_lock l(st->mu);
    if (!st->capabilitiesKnown || minimize != st->minimizes || menu != st->menus) {
        st->minimizes = minimize, st->menus = menu, st->capabilitiesKnown = true;
        ALOGI("hwc3-wayland: the desktop %s windows, %s", minimize ? "minimizes" : "does not minimize", menu ? "has a window menu" : "has no window menu");
        st->tellCapabilities();
    }
    if (!minimize && t->leaving) st->toBackground(t);   // (minimized from the start, before the desktop said that it cannot)
}
const xdg_toplevel_listener kToplevel = {.configure = toplevelConfigure, .close = toplevelClose,
                                         .configure_bounds = toplevelBounds, .wm_capabilities = toplevelCapabilities};   // xdg_wm_base v6

// a layer's configure: acknowledged at once (its size is Android's, set with each commit); the first shows the window
void layerConfigure(void* data, zwlr_layer_surface_v1* l, uint32_t serial, uint32_t, uint32_t) {
    auto* t = static_cast<State::Task*>(data);
    std::scoped_lock lock(t->st->mu);
    zwlr_layer_surface_v1_ack_configure(l, serial);
    if (t->configured) return;
    t->configured = true;
    ALOGI("hwc3-wayland: task %d: layer surface configured", t->id);
    if (t->missingSince == 0) {
        t->st->commit(t);
        wl_display_flush(t->st->dpy);
    }
}
// the desktop took the layer away (its output went): the window goes until there is an output again (layout)
void layerClosed(void* data, zwlr_layer_surface_v1*) {
    auto* t = static_cast<State::Task*>(data);
    std::scoped_lock lock(t->st->mu);
    ALOGI("hwc3-wayland: task %d: the desktop closed its layer surface", t->id);
    t->st->destroyToplevel(t);
    if (t->st->display != nullptr) t->st->display->refresh();
}
const zwlr_layer_surface_v1_listener kLayer = {.configure = layerConfigure, .closed = layerClosed};

// the desktop made a new session of an app's windows: the broker keeps its id for the app's next windows
void sessionCreated(void* data, xdg_session_v1*, const char* id) {
    auto* a = static_cast<State::AppSession*>(data);
    ALOGI("hwc3-wayland: the desktop's session of %s's windows: new", a->appId.c_str());
    a->st->tell("session %s %s", a->appId.c_str(), id);
}
void sessionRestored(void* data, xdg_session_v1*) {
    ALOGI("hwc3-wayland: the desktop's session of %s's windows: restored", static_cast<State::AppSession*>(data)->appId.c_str());
}
void sessionReplaced(void* data, xdg_session_v1*) {
    ALOGI("hwc3-wayland: the desktop's session of %s's windows: taken by another client", static_cast<State::AppSession*>(data)->appId.c_str());
}
const xdg_session_v1_listener kSession = {.created = sessionCreated, .restored = sessionRestored, .replaced = sessionReplaced};
void toplevelSessionRestored(void* data, xdg_toplevel_session_v1*) {
    auto* t = static_cast<State::Task*>(data);
    t->restored = true;
    ALOGI("hwc3-wayland: task %d: the desktop puts its window where the app's was", t->id);
}
void surfaceEnter(void* data, wl_surface*, wl_output*) {
    auto* t = static_cast<State::Task*>(data);
    std::scoped_lock l(t->st->mu);
    t->entered = true, t->onOutputs++;
    t->st->updateAway(t);
    if (t->onOutputs == 1) t->st->attachDialogsOf(t->id);   // mapped now for certain
}
void surfaceLeave(void* data, wl_surface*, wl_output*) {
    auto* t = static_cast<State::Task*>(data);
    std::scoped_lock l(t->st->mu);
    t->onOutputs = std::max(0, t->onOutputs - 1);
    t->st->updateAway(t);
}
const wl_surface_listener kWindowSurface = {.enter = surfaceEnter, .leave = surfaceLeave};   // wl_compositor v4

const xdg_toplevel_session_v1_listener kToplevelSession = {.restored = toplevelSessionRestored};

// what the compositor does (it may decorate a window that asked for client side, or leave one to it that asked for server
// side): a window it leaves to the client draws its shadow and band (from the commit that answers the configure after this),
// and the broker hears it (its side draws the bar)
void decorationConfigure(void* data, zxdg_toplevel_decoration_v1*, uint32_t mode) {
    auto* t = static_cast<State::Task*>(data);
    const bool client = mode == ZXDG_TOPLEVEL_DECORATION_V1_MODE_CLIENT_SIDE;
    ALOGI("hwc3-wayland: task %d: decoration %s (asked for %s)", t->id, client ? "client side" : "server side (the compositor's)",
          t->wantClient ? "client side" : "server side");
    if (!t->system()) {   // (a system dialog's: no shadow or band, Android's size; the broker's caption where client side)
        std::scoped_lock l(t->st->mu);
        t->framed = client;
    }
    t->st->tell("decoration %d %s", t->id, client ? "client" : "server");
}
const zxdg_toplevel_decoration_v1_listener kDecoration = {decorationConfigure};

// a token the bridge asked for (askToken): task id's window is activated with it, if it is still there
struct TokenFor {
    State* st;
    int32_t id, by;   // by -1: for the desktop's attention only (attention)
};
void activationDone(void* data, xdg_activation_token_v1* token, const char* value) {
    std::unique_ptr<TokenFor> f(static_cast<TokenFor*>(data));
    xdg_activation_token_v1_destroy(token);
    std::scoped_lock l(f->st->mu);
    if (f->id == 0) { f->st->tell("token %d %s", f->by, value); return; }
    if (f->by == -1) {
        auto t = f->st->tasks.find(f->id);
        if (t != f->st->tasks.end() && t->second->toplevel != nullptr)
            xdg_activation_v1_activate(f->st->activation, value, t->second->surface);
        return;
    }
    auto a = f->st->asked.find(f->id);
    if (a == f->st->asked.end() || !a->second.token.empty()) return;   // the task is gone, or the launcher's token came
    a->second.token = value;
    auto it = f->st->tasks.find(f->id);
    if (it != f->st->tasks.end() && it->second->configured) f->st->activateWith(it->second.get());
}
const xdg_activation_token_v1_listener kActivationToken = {activationDone};

void exportedHandle(void* data, zxdg_exported_v2*, const char* handle) {
    auto* t = static_cast<State::Task*>(data);
    std::scoped_lock l(t->st->mu);
    t->exportHandle = handle;
    t->st->exportAsked.erase(t->id);
    t->st->tell("exported %d %s", t->id, handle);
}
const zxdg_exported_v2_listener kExported = {exportedHandle};

}  // namespace

// the overlays go with the active window (placeOverlays), also when no app draws (mu held)
void State::overlaysFollow() {
    overlayFocus = 0;
    if (display != nullptr && std::any_of(tasks.begin(), tasks.end(), [](const auto& o) { return o.second->overlay; })) display->refresh();
}

int32_t State::Task::inset() const { return framed && !maximized && !fullscreen && !tiled ? kMargin : 0; }

// "resize ID W H" (display pixels): the size the desktop asked for last (logical) for the task, unless the window has it or
// a size told before is not answered yet (mu held). A window resizes as a Wayland client does: with the latest configure,
// one size at a time: the next once the broker applied the size ("applied": the app draws it meanwhile, and the next size
// follows a frame of the desktop later, not after the app's frame two frames later), kept it, or the window
// shows another size; the broker applies only the latest of sizes that come faster. A size for a turn the display is not asked
// for yet waits for it (askDisplay): the display before would cut it
void State::resize(Task* t) {
    if (t->resizing || t->askedW <= 0 || t->askedH <= 0) return;
    // the window has it, unless another size told is still to come
    if (t->askedW == logical(t->w) && t->askedH == logical(t->h) && (t->toldW == 0 || (t->toldW == t->w && t->toldH == t->h))) return;
    if (askedPixels.first > 0 && askedPixels != outputPixels) return;
    const auto w = static_cast<int32_t>(std::lround(t->askedW * scale)), h = static_cast<int32_t>(std::lround(t->askedH * scale));
    if (w == t->toldW && h == t->toldH) return;
    t->resizing = true;
    t->fromW = t->w, t->fromH = t->h;
    t->toldW = w, t->toldH = h;
    tell("resize %d %d %d", t->id, w, h);
}

// Acknowledges the configure whose size the task has now, and with it those before (mu held, right before the commit). A frame of
// the size the task had when the configure came is the one before it, unless Android has that size again. A size nobody asked for is
// Android's own answer to the last one, once no other is under way
void State::answer(Task* t) {
    if (t->configures.empty() || t->xsurface == nullptr) return;
    const bool there = !t->resizing && logical(t->toldW) == logical(t->w) && logical(t->toldH) == logical(t->h);
    const auto other = [t](const Task::Configure& c) { return t->w != c.sinceW || t->h != c.sinceH; };
    auto it = std::find_if(t->configures.rbegin(), t->configures.rend(), [&](const Task::Configure& c) {
        return c.w == logical(t->w) && c.h == logical(t->h) && (there || other(c));
    });
    if (it == t->configures.rend() && !t->resizing && other(t->configures.back())) it = t->configures.rbegin();
    if (it == t->configures.rend()) return;
    xdg_surface_ack_configure(t->xsurface, it->serial);
    t->configures.erase(t->configures.begin(), it.base());
}

// A window keeps what the app asks of its shape where the desktop leaves its size to it (not maximized, tiled or fullscreen:
// xdg-shell lets the window take less than asked, as mpv's keepaspect): a non-resizable app's aspect ratio (of the size asked
// for (askedW, askedH) the largest at which the app, scaled between the world's bars (WindowBar.fit), fills the window; a game
// that runs only across stays across, no band beside it), a resizable app's limits (its manifest's aspect ratios, its fixed
// orientation: upright stays higher than wide, across wider than high, the ratio between is free). Maximized, tiled or
// fullscreen the desktop's size stays, the app is scaled into it with a margin (mu held)
void State::keepAspect(Task* t) {
    auto it = aspects.find(t->id);
    if (it == aspects.end() || t->askedW <= 0 || t->askedH <= 0) return;
    const Aspect& a = it->second;
    const double bw = t->askedW * scale, bh = t->askedH * scale;
    double w = bw, h = bh;
    auto m = minSizes.find(t->id);   // not below the task's minimal size (WindowManager's)
    if (a.ratio > 0) {
        if (std::fabs(a.bars + bw / a.ratio - bh) < 1) return;   // (at the ratio to the pixel: a size it answered before)
        h = a.bars + bw / a.ratio;
        if (h > bh) h = bh, w = (bh - a.bars) * a.ratio;
        if (m != minSizes.end() && w < m->second.first) w = m->second.first, h = a.bars + w / a.ratio;
        if (m != minSizes.end() && h < m->second.second) h = m->second.second, w = (h - a.bars) * a.ratio;
    } else {
        double ah = std::max(2.0, bh - a.bars);   // the app's height between the bars
        if (a.hi > 0 && w > ah * a.hi) w = ah * a.hi;
        if (a.lo > 0 && w < ah * a.lo) ah = w / a.lo;
        if (a.orient == 1 && w >= ah) w = ah - 1;
        if (a.orient == 2 && w <= ah) ah = w - 1;
        h = ah + a.bars;
        if (m != minSizes.end()) w = std::max<double>(w, m->second.first), h = std::max<double>(h, m->second.second);
    }
    const int32_t lw = std::max(1, static_cast<int32_t>(std::floor(w / scale + 1e-3)));
    const int32_t lh = std::max(1, static_cast<int32_t>(std::floor(h / scale + 1e-3)));
    if (lw == t->askedW && lh == t->askedH) return;
    ALOGI("hwc3-wayland: task %d: %dx%d asked, %dx%d at the app's aspect ratio %.4f (bars %d px)", t->id, t->askedW, t->askedH,
          lw, lh, static_cast<double>(lw * scale) / std::max(1.0, lh * scale - a.bars), a.bars);
    t->askedW = lw, t->askedH = lh;
}

// the task's minimal size as its window's (mu held): the desktop's resize stops there, as Android's does; without it a window
// would take a size its task does not (logical pixels, rounded up)
void State::setMinSize(Task* t) {
    auto it = minSizes.find(t->id);
    if (it == minSizes.end() || t->toplevel == nullptr) return;
    const int32_t w = static_cast<int32_t>(std::ceil(it->second.first / scale)), h = static_cast<int32_t>(std::ceil(it->second.second / scale));
    xdg_toplevel_set_min_size(t->toplevel, w, h);
    ALOGI("hwc3-wayland: task %d: minimal size %dx%d", t->id, w, h);
}

// "state ID [maximized] [fullscreen] [tiled] [away]": the desktop's states of the window, when they change (mu held)
void State::tellState(Task* t) {
    std::string states;
    if (t->maximized) states += " maximized";
    if (t->fullscreen) states += " fullscreen";
    if (t->tiled) states += " tiled";
    if (t->away) states += " away";
    if (t->suspended) states += " suspended";   // (the desktop shows nothing of it)
    if (states == t->toldState) return;
    t->toldState = states;
    tell("state %d%s", t->id, states.c_str());
}

// "desktop PLACE MAXIMIZES W H", when it changes (mu held): the desktop puts an app's next window where the last was (its
// sessions; Mutter's restore a minimized window minimized, so KWin's only), it maximizes new windows unasked, the area it
// leaves a window (logical, 0 0: not told)
void State::tellDesktop() {
    const std::string now = std::to_string(sessionManager != nullptr && kwin) + " " + std::to_string(maximizes) + " " +
                            std::to_string(boundsW) + " " + std::to_string(boundsH);
    if (now == toldDesktop) return;
    toldDesktop = now;
    tell("desktop %s", now.c_str());
}

// "capabilities [minimize] [menu]": what the desktop can do of a window, once it told (mu held)
void State::tellCapabilities() {
    if (capabilitiesKnown) tell("capabilities%s%s", minimizes ? " minimize" : "", menus ? " menu" : "");
}

// What the broker's side of a window asks of the desktop (its window bar, as GTK's header bar asks it): a move or resize
// from the press the user holds on the window (its serial), the desktop's window menu at a point of the window (task
// pixels), minimizing, maximizing. The desktop decides (mu held).
void State::request(Task* t, const char* what, int32_t a, int32_t b) {
    if (t->toplevel == nullptr || seat == nullptr) {
        ALOGW("hwc3-wayland: task %d: %s: no window or no seat", t->id, what);
        return;
    }
    if (!strcmp(what, "move") || !strcmp(what, "edge") || !strcmp(what, "menu")) {
        if (t->pressSerial == 0) {
            ALOGW("hwc3-wayland: task %d: %s: no press of the user on the window", t->id, what);
            return;
        }
        if (!strcmp(what, "move")) {
            xdg_toplevel_move(t->toplevel, seat, t->pressSerial);
        } else if (!strcmp(what, "edge")) {
            xdg_toplevel_resize(t->toplevel, seat, t->pressSerial, static_cast<uint32_t>(a));
        } else {
            xdg_toplevel_show_window_menu(t->toplevel, seat, t->pressSerial,
                                          t->margin + static_cast<int32_t>(std::lround(a / scale)),
                                          t->margin + static_cast<int32_t>(std::lround(b / scale)));
        }
    } else if (!strcmp(what, "minimize") && !minimizes) {
        toBackground(t);
        return;
    } else if (!strcmp(what, "minimize")) {
        t->leaving = !t->suspended;
        keepPlace(t);
        xdg_toplevel_set_minimized(t->toplevel);
    } else if (!strcmp(what, "maximize")) {
        xdg_toplevel_set_maximized(t->toplevel);
    } else if (!strcmp(what, "unmaximize")) {
        xdg_toplevel_unset_maximized(t->toplevel);
    }
    ALOGI("hwc3-wayland: task %d: %s %d %d asked of the desktop (serial %u)", t->id, what, a, b, t->pressSerial);
}

// The shadow's pieces for the desktop's scale and a focus (mu held): the shadow of a window just large enough to have a
// straight part on each edge, drawn once into a wl_shm pool, a wl_buffer for each piece of it (an offset and the pool's
// stride). A corner reaches as far into the window along its edges as the corner's radius and the shadow's margin
// (kCornerRadius + kMargin: there the round corner's shadow differs from the edge's), plus the margin outside it
const State::ShadowSet* State::shadowSet(bool focused) {
    ShadowSet& d = shadows[focused ? 1 : 0];
    const int32_t sc = std::max(1, static_cast<int32_t>(std::ceil(scale - 1e-3)));
    if (d.at != nullptr && d.scale == sc) return &d;
    const int32_t m = kMargin, c = kCornerRadius + 2 * kMargin, v = 2 * (kCornerRadius + kMargin) + 2;   // c: a corner piece's side
    const int32_t bw = (v + 2 * m) * sc;
    // one row more than drawn: a piece at the right is checked as offset + stride x height (wl_shm), past the last row's end
    const size_t size = static_cast<size_t>(bw) * static_cast<size_t>(bw + 1) * 4;
    ::android::base::unique_fd fd(memfd_create("ahl-shadow", MFD_CLOEXEC));
    if (!fd.ok() || ftruncate(fd.get(), static_cast<off_t>(size)) != 0) return nullptr;
    void* at = mmap(nullptr, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd.get(), 0);
    if (at == MAP_FAILED) return nullptr;
    const BoxShadow* box = focused ? kShadowFocused : kShadowUnfocused;
    auto* px = static_cast<uint32_t*>(at);
    for (int32_t py = 0; py < bw; py++)   // black, premultiplied: alpha only (the row more stays transparent)
        for (int32_t x0 = 0; x0 < bw; x0++)
            px[static_cast<size_t>(py) * static_cast<size_t>(bw) + static_cast<size_t>(x0)] = static_cast<uint32_t>(std::lround(
                    shadowAlpha((x0 + 0.5) / sc - m - v / 2.0, (py + 0.5) / sc - m - v / 2.0, v / 2.0, v / 2.0, box) * 255)) << 24;
    if (d.at != nullptr) {   // another scale: the windows get the new pieces (placeShadow)
        for (wl_buffer*& b : d.parts) wl_buffer_destroy(b);
        munmap(d.at, d.size);
    }
    const int32_t far = v + 2 * m - c;   // where the right and bottom corners begin (logical)
    const std::array<std::array<int32_t, 4>, kPieces> rect = {{   // x, y, w, h of each piece in the drawn shadow (logical)
        {0, 0, c, c}, {far, 0, c, c}, {0, far, c, c}, {far, far, c, c},
        {c, 0, 1, m}, {c, v + m, 1, m}, {0, c, m, 1}, {v + m, c, m, 1}}};
    wl_shm_pool* pool = wl_shm_create_pool(shm, fd.get(), static_cast<int32_t>(size));
    for (size_t i = 0; i < kPieces; i++)
        d.parts[i] = wl_shm_pool_create_buffer(pool, (rect[i][1] * sc * bw + rect[i][0] * sc) * 4, rect[i][2] * sc,
                                               rect[i][3] * sc, bw * 4, WL_SHM_FORMAT_ARGB8888);
    wl_shm_pool_destroy(pool);
    d.at = at, d.size = size, d.scale = sc;
    return &d;
}

// the window's shadow pieces around its window (logical size w x h, at the margin m of its surface), below its base surface
// (mu held): made once, then moved and stretched with the window's size; the pieces of its focus
void State::placeShadow(Task* t, int32_t m) {
    Shadow& d = t->shadow;
    const ShadowSet* set = shadowSet(t->activated);
    if (set == nullptr) return;
    const int32_t lw = logical(t->w), lh = logical(t->h), c = kCornerRadius + 2 * kMargin;
    const int32_t sw = lw + 2 * m, sh = lh + 2 * m;   // the surface's size
    const bool fresh = d.set != set || d.scale != set->scale;   // other pieces (focus, or the scale drew them anew)
    if (!fresh && d.w == lw && d.h == lh) return;
    const std::array<std::array<int32_t, 4>, kPieces> at = {{   // x, y, w, h of each piece on the surface (logical)
        {0, 0, c, c}, {sw - c, 0, c, c}, {0, sh - c, c, c}, {sw - c, sh - c, c, c},
        {c, 0, sw - 2 * c, m}, {c, sh - m, sw - 2 * c, m}, {0, c, m, sh - 2 * c}, {sw - m, c, m, sh - 2 * c}}};
    for (size_t i = 0; i < kPieces; i++) {
        if (d.surface[i] == nullptr) {
            d.surface[i] = wl_compositor_create_surface(compositor);
            d.sub[i] = wl_subcompositor_get_subsurface(subcompositor, d.surface[i], t->surface);
            d.viewport[i] = wp_viewporter_get_viewport(viewporter, d.surface[i]);
            wl_region* none = wl_compositor_create_region(compositor);   // the pointer is on the toplevel's surface
            wl_surface_set_input_region(d.surface[i], none);
            wl_region_destroy(none);
            wl_subsurface_place_below(d.sub[i], t->surface);
        }
        const bool shown = at[i][2] > 0 && at[i][3] > 0;   // a window smaller than two corners has no edge piece
        if (fresh || shown != d.on[i]) {
            wl_surface_attach(d.surface[i], shown ? set->parts[i] : nullptr, 0, 0);
            if (shown) wl_surface_damage_buffer(d.surface[i], 0, 0, INT32_MAX, INT32_MAX);
            d.on[i] = shown;
        }
        if (shown) wp_viewport_set_destination(d.viewport[i], at[i][2], at[i][3]);
        wl_subsurface_set_position(d.sub[i], at[i][0], at[i][1]);
        wl_surface_commit(d.surface[i]);   // (synchronised: applies with the toplevel's commit)
    }
    d.set = set, d.w = lw, d.h = lh, d.scale = set->scale, d.focused = t->activated;
}

void State::dropShadow(Task* t) {
    Shadow& d = t->shadow;
    for (size_t i = 0; i < kPieces; i++) {
        if (d.surface[i] == nullptr) continue;
        wp_viewport_destroy(d.viewport[i]);
        wl_subsurface_destroy(d.sub[i]);
        wl_surface_destroy(d.surface[i]);
    }
    d = {};
}

// a window's surface, its xdg_surface and the client target's part of it (a subsurface over its planes)
void State::makeSurfaces(Task* t, bool xdg) {
    t->surface = wl_compositor_create_surface(compositor);
    wl_surface_add_listener(t->surface, &kWindowSurface, t);
    if (xdg) {
        t->xsurface = xdg_wm_base_get_xdg_surface(wm, t->surface);
        xdg_surface_add_listener(t->xsurface, &kSurface, t);
    }
    t->viewport = wp_viewporter_get_viewport(viewporter, t->surface);
    t->target = wl_compositor_create_surface(compositor);   // over the planes (commit stacks them)
    t->targetSub = wl_subcompositor_get_subsurface(subcompositor, t->target, t->surface);
    t->targetViewport = wp_viewporter_get_viewport(viewporter, t->target);
    wl_region* none = wl_compositor_create_region(compositor);   // the pointer is on the window's surface
    wl_surface_set_input_region(t->target, none);
    wl_region_destroy(none);
    inputRegion(t);
}

// a window of no task that is not touchable takes no input at all: an empty input region of its surface (its planes' are
// empty), so the desktop hands what is under it to the window below, nor does an overlay (windowAt); else the whole surface
// (applies with its next commit)
void State::inputRegion(Task* t) {
    if (t->overlay || (t->input & kNotTouchable)) {
        wl_region* none = wl_compositor_create_region(compositor);
        wl_surface_set_input_region(t->surface, none);
        wl_region_destroy(none);
    } else {
        wl_surface_set_input_region(t->surface, nullptr);
    }
}

// A request has at most 4096 bytes (libwayland's buffer): a longer one ends the connection, and with it every window. So a
// title is cut, at the start of a UTF-8 character.
void setTitle(xdg_toplevel* toplevel, const std::string& title) {
    constexpr size_t kMax = 1024;
    size_t n = std::min(title.size(), kMax);
    while (n > 0 && n < title.size() && (static_cast<uint8_t>(title[n]) & 0xc0) == 0x80) n--;
    xdg_toplevel_set_title(toplevel, title.substr(0, n).c_str());
}

void State::createToplevel(Task* t, const std::string& title, const std::string& appId, xdg_toplevel* parentOf) {
    makeSurfaces(t);
    t->toplevel = xdg_surface_get_toplevel(t->xsurface);
    t->appId = appId;
    xdg_toplevel_add_listener(t->toplevel, &kToplevel, t);
    setTitle(t->toplevel, title);
    xdg_toplevel_set_app_id(t->toplevel, appId.c_str());
    t->restored = false, t->child = parentOf != nullptr;
    t->configures.clear(), t->awaitsSize = 0, t->unmaximized = false, t->keptW = t->keptH = 0;
    if (parentOf != nullptr) xdg_toplevel_set_parent(t->toplevel, parentOf);
    // the decoration the broker asked for (the user's window bar; a system dialog's: the compositor's); without the
    // protocol (Mutter) the window decorates itself
    auto wish = wishes.find(t->id);
    t->wantClient = (!t->system() && wish != wishes.end() && wish->second) || (t->input & kNotTouchable);   // (no decoration)
    if (decorations != nullptr) {
        t->decoration = zxdg_decoration_manager_v1_get_toplevel_decoration(decorations, t->toplevel);
        zxdg_toplevel_decoration_v1_add_listener(t->decoration, &kDecoration, t);
        zxdg_toplevel_decoration_v1_set_mode(t->decoration, t->wantClient ? ZXDG_TOPLEVEL_DECORATION_V1_MODE_CLIENT_SIDE
                                                                          : ZXDG_TOPLEVEL_DECORATION_V1_MODE_SERVER_SIDE);
    } else if (!t->system()) {
        t->framed = true;
        ALOGI("hwc3-wayland: task %d: decoration client side (the compositor has no xdg-decoration)", t->id);
        tell("decoration %d client", t->id);
    } else if (t->input & kNotTouchable) {
        ALOGI("hwc3-wayland: task %d: no decoration (not touchable; the compositor has no xdg-decoration)", t->id);
    } else {   // a window of no task, a system dialog's or an app's: the broker's caption above it (no shadow or band:
        // Android's size), as the desktop would decorate it
        ALOGI("hwc3-wayland: task %d: decoration client side (the compositor has no xdg-decoration): the broker's caption", t->id);
        tell("decoration %d client", t->id);
    }
    if (t->system()) {   // Android's size: the desktop is asked not to change it
        xdg_toplevel_set_min_size(t->toplevel, logical(t->w), logical(t->h));
        xdg_toplevel_set_max_size(t->toplevel, logical(t->w), logical(t->h));
    } else {
        setMinSize(t);
        attachDialog(t);
        if (t->attached) t->child = true;   // the desktop puts it at its parent, wherever a dialog was before
        else joinSession(t);   // before the first commit: the desktop puts it where the app's window was
        exportWindow(t);
        // the app's window was fullscreen when it closed (the broker remembers it); the world's first window has to see first
        // whether the desktop maximizes (its first configure)
        t->awaitsFullscreen = false;
        t->wantsFullscreen = fullscreens.count(t->id) != 0 && !maximizesKnown;
        if (fullscreens.count(t->id) != 0 && maximizesKnown && !maximizes) {
            xdg_toplevel_set_fullscreen(t->toplevel, nullptr);
            ALOGI("hwc3-wayland: task %d: fullscreen from the start", t->id);
        }
        if (minimized.erase(t->id) != 0) {
            t->leaving = true;
            keepPlace(t);
            xdg_toplevel_set_minimized(t->toplevel);
            ALOGI("hwc3-wayland: task %d: minimized from the start", t->id);
        }
    }
    setIcon(t);
    wl_surface_commit(t->surface);   // no buffer: asks for the first configure
    ALOGI("hwc3-wayland: task %d: xdg_toplevel \"%s\" app id %s for %d,%d %dx%d, %.1f ms after its first layers", t->id,
          title.c_str(), appId.c_str(), t->x, t->y, t->w, t->h, static_cast<double>(nowNs() - t->seenAt) / 1e6);
}

// A layer of the desktop for the window (mu held; zwlr_layer_shell_v1): above the windows, never keyboard focus, at Android's
// place on the display (anchored top left, the margins), Android's size (commit). No decoration, no entry in the desktop's task bar
void State::createLayer(Task* t, const char* ns) {
    makeSurfaces(t, false);
    t->layer = zwlr_layer_shell_v1_get_layer_surface(layerShell, t->surface, nullptr, ZWLR_LAYER_SHELL_V1_LAYER_TOP, ns);
    zwlr_layer_surface_v1_add_listener(t->layer, &kLayer, t);
    zwlr_layer_surface_v1_set_anchor(t->layer, ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT);
    zwlr_layer_surface_v1_set_keyboard_interactivity(t->layer, 0);   // none (the enum of later versions of the protocol)
    zwlr_layer_surface_v1_set_exclusive_zone(t->layer, -1);   // at its place, whatever panels reserve
    t->layerX = static_cast<int32_t>(std::lround(t->x / scale)), t->layerY = static_cast<int32_t>(std::lround(t->y / scale));
    t->layerW = logical(t->w), t->layerH = logical(t->h);
    zwlr_layer_surface_v1_set_margin(t->layer, t->layerY, 0, 0, t->layerX);
    zwlr_layer_surface_v1_set_size(t->layer, static_cast<uint32_t>(t->layerW), static_cast<uint32_t>(t->layerH));
    wl_surface_commit(t->surface);   // no buffer: asks for the first configure
    ALOGI("hwc3-wayland: task %d: a layer surface (top, %s) for %d,%d %dx%d, %.1f ms after its first layers", t->id,
          ns, t->x, t->y, t->w, t->h, static_cast<double>(nowNs() - t->seenAt) / 1e6);
}

// A task's window (mu held): in picture-in-picture a layer above the windows where the compositor has layers, else a toplevel
void State::makeWindow(Task* t, const std::string& title, const std::string& appId) {
    if (pips.count(t->id) != 0 && layerShell != nullptr) {
        createLayer(t, appId.c_str());
        return;
    }
    if (background.count(t->id) != 0) return;
    if (!minimizes && minimized.erase(t->id) != 0) {   // sent away before it had a window
        background.insert(t->id);
        ALOGI("hwc3-wayland: task %d: in the background from the start, no window", t->id);
        tell("unshown %d", t->id);
        return;
    }
    createToplevel(t, title, appId);
    if (pips.count(t->id) != 0) ALOGI("hwc3-wayland: task %d: picture-in-picture as a toplevel (the compositor has no layers)", t->id);
}

// the window's handle for a dialog of the desktop's (xdg-foreign), where the broker asked for it (mu held)
void State::exportWindow(Task* t) {
    if (exporter == nullptr || t->toplevel == nullptr || exportAsked.count(t->id) == 0) return;
    if (t->exported == nullptr) {
        t->exported = zxdg_exporter_v2_export_toplevel(exporter, t->surface);
        zxdg_exported_v2_add_listener(t->exported, &kExported, t);
    } else if (!t->exportHandle.empty()) {
        exportAsked.erase(t->id);
        tell("exported %d %s", t->id, t->exportHandle.c_str());
    }
}

// the task's window in its app's session of the desktop (mu held), where the broker told one: the first window of the app
// takes the app's window's place ("main"), others are new in it
void State::joinSession(Task* t) {
    auto told = sessionOf.find(t->id);
    if (sessionManager == nullptr || told == sessionOf.end() || t->toplevel == nullptr || !t->sessionName.empty()) return;
    auto& a = appSessions[t->appId];
    if (a == nullptr) {
        a = std::make_unique<AppSession>();
        a->appId = t->appId;
        a->st = this;
        a->session = xdg_session_manager_v1_get_session(sessionManager, XDG_SESSION_MANAGER_V1_REASON_LAUNCH,
                                                        told->second == "-" ? nullptr : told->second.c_str());
        xdg_session_v1_add_listener(a->session, &kSession, a.get());
    }
    const std::string name = a->names.count("main") == 0 ? "main" : "task" + std::to_string(t->id);
    a->names.insert(name);
    t->sessionName = name;
    t->sessionApp = t->appId;
    a->windows++;
    t->session = name == "main" ? xdg_session_v1_restore_toplevel(a->session, t->toplevel, name.c_str())
                                : xdg_session_v1_add_toplevel(a->session, t->toplevel, name.c_str());
    xdg_toplevel_session_v1_add_listener(t->session, &kToplevelSession, t);
    ALOGI("hwc3-wayland: task %d: window \"%s\" of %s's session of the desktop", t->id, name.c_str(), t->appId.c_str());
}

void State::leaveSession(Task* t) {
    if (t->sessionName.empty()) return;
    t->sessionName.clear();
    if (t->session != nullptr) xdg_toplevel_session_v1_destroy(t->session);
    t->session = nullptr;
    auto it = appSessions.find(t->sessionApp);
    if (it == appSessions.end()) return;
    if (--it->second->windows > 0) return;   // (a name is not given twice in one session object: it stays taken)
    xdg_session_v1_destroy(it->second->session);   // the desktop keeps it for the app's next window
    appSessions.erase(it);
}

// a window's first configure is answered: its frames show from now on (mu held)
void State::configureFirst(Task* t, uint32_t serial) {
    t->awaitsSize = 0, t->configures.clear();
    xdg_surface_ack_configure(t->xsurface, serial);   // before the first buffer
    ALOGI("hwc3-wayland: task %d: toplevel configured", t->id);
    t->configured = true;
    activateWith(t);   // before its first buffer: the compositor decides with it when it maps the window
}
void State::commitFirst(Task* t) {
    // the frame with its first layers came before this: it is shown now, from what that frame gave (its layers' buffers,
    // which SurfaceFlinger keeps until their next ones). An app that draws once gives no later frame to show it with
    if (t->missingSince == 0) {
        commit(t);
        wl_display_flush(dpy);
    }
}

// The size of the app's window that the desktop keeps in its session, told to the broker when it changes, so that both keep the
// same one: "size ID W H" (pixels). None while the desktop sizes the window or its answer is under way (mu held)
void State::keepSize(Task* t) {
    if (t->sessionName != "main") return;
    if (t->maximized || t->fullscreen || t->tiled || t->resizing || !t->configures.empty() ||
        (t->w == t->keptW && t->h == t->keptH)) return;
    t->keptW = t->w, t->keptH = t->h;
    tell("size %d %d %d", t->id, t->w, t->h);
}

// Whether the user sent the window away (mu held). KWin's state "suspended" says that; Mutter's comes for a covered window as
// well, 3 s late, but only a minimized one leaves its outputs (measured with KWin 6.8, Mutter 51)
void State::updateAway(Task* t) {
    const bool away = !t->system() && t->toplevel != nullptr && !t->activated && (kwin ? t->suspended : t->entered && t->onOutputs == 0);
    if (away == t->away) return;
    t->away = away;
    tellState(t);
    keepPlace(t);
    if (away && t->attention) attention(t->id);
}

// KWin keeps with a window's place that it was minimized, and starts the app's next window minimized, whatever token opens
// it: the session does not have the window while it is, from the request on, as the app may end before KWin tells of it
// (mu held; at each change, as the world may end any time)
void State::keepPlace(Task* t) {
    auto it = appSessions.find(t->appId);
    const bool out = t->away || t->leaving;
    if (!kwin || t->sessionName.empty() || out == (t->session == nullptr) || it == appSessions.end()) return;
    if (out) {
        xdg_session_v1_remove_toplevel(it->second->session, t->sessionName.c_str());
        xdg_toplevel_session_v1_destroy(t->session);
        t->session = nullptr;
    } else {
        t->session = xdg_session_v1_add_toplevel(it->second->session, t->toplevel, t->sessionName.c_str());
        xdg_toplevel_session_v1_add_listener(t->session, &kToplevelSession, t);
    }
}

// A dialog of the system (no task) asks the user, over the app the user works in, as on a device: while a window of an
// app of the world is active, it is activated with a token for the user's last input there (xdg-activation-v1, as an
// app's start from the active window); otherwise the compositor decides (it may show that the window wants attention)
void State::createSystemToplevel(Task* t) {
    if (systemAppId.empty()) return;   // until the broker told the system's app id
    for (auto& [id, other] : tasks)
        if (id > 0 && other->activated) askToken(t->id, id, false);
    tell("dialog %d %d %d", t->id, t->w, t->h);   // the broker's caption of it, where the compositor does not decorate it
    createToplevel(t, systemTitle, systemAppId);
}

// An app's window of no task that is no overlay (mu held): a toplevel of its own named as its app, once the broker told the
// app of the uid, the child of a window of its app where there is one, with the broker's caption where the desktop does not
// decorate it, as a system dialog's (its app's name, a drag moves it). It is not activated: whether it takes the focus is the
// compositor's policy
void State::placeAppWindow(Task* t) {
    if (t->surface != nullptr || t->overlay || outputs.empty()) return;
    Task* any = nullptr;   // the topmost window of its app
    for (auto& [id, o] : tasks)
        if (id > 0 && o->toplevel != nullptr && o->uids.count(t->uid) != 0 && (any == nullptr || o->z > any->z)) any = o.get();
    auto named = owners.find(t->uid);
    if (named == owners.end()) {
        if (ownersAsked.insert(t->uid).second) tell("owner %d", t->uid);
        ALOGI("hwc3-wayland: task %d: no window of uid %d shown: a toplevel of its own once the broker named its app", t->id, t->uid);
        return;
    }
    if (!(t->input & kNotTouchable)) tell("dialog %d %d %d %d", t->id, t->w, t->h, t->uid);   // the broker's caption of it (the app's name), as a system dialog's
    createToplevel(t, named->second.second, named->second.first, any != nullptr ? any->toplevel : nullptr);
    if (t->input != 0) ALOGI("hwc3-wayland: task %d:%s", t->id, inputText(t->input));
    if (any != nullptr) ALOGI("hwc3-wayland: task %d: the child of task %d's window (xdg_toplevel.set_parent)", t->id, any->id);
}

// a window's surfaces go (a task's removed, a window of no task gone); first the overlays on it, which are placed anew
// (placeOverlays)
void State::destroyToplevel(Task* t) {
    if (t->surface == nullptr) return;
    for (auto& [id, o] : tasks)
        if (o->sub != nullptr && o->parent == t->id) destroyToplevel(o.get());
    if (pointerTask == t) {   // the mouse tool leaves with it (the compositor's leave then names no window of a task)
        if (band == 0) pointerOut();
        pointerTask = nullptr, band = 0, hovering = false;
    }
    if (two.on && two.task == t->id) fingersEnd("its window went");   // (after the pointer: mu is held)
    if (activeTask == t->id) {
        activeTask = 0;
        seatFocus();
    }
    for (auto& [id, p] : planes)
        if (p->task == t->id) dropSurface(p.get());
    t->order.clear();
    dropSheets(t);
    for (auto& [id, of] : dialogOf)   // a dialog outlives the window it asked for: a window of its own then
        if (auto o = tasks.find(id); of == t->id && o != tasks.end()) detachDialog(o->second.get());
    detachDialog(t);
    if (t->decoration) zxdg_toplevel_decoration_v1_destroy(t->decoration);
    wp_viewport_destroy(t->targetViewport);
    wl_subsurface_destroy(t->targetSub);
    surfaceGone(t->target, &t->targetSync);
    wl_surface_destroy(t->target);
    dropShadow(t);
    dropMeter(t);
    wp_viewport_destroy(t->viewport);
    if (t->exported != nullptr) zxdg_exported_v2_destroy(t->exported);
    t->exported = nullptr, t->exportHandle.clear();
    if (t->toplevel != nullptr) xdg_toplevel_destroy(t->toplevel);
    // after the toplevel: KWin keeps a window's place in its session when its toplevel goes (XdgToplevelWindow::handleRoleDestroyed),
    // only while the window is still in the session
    leaveSession(t);
    if (t->sub != nullptr) {
        wl_subsurface_destroy(t->sub);
        if (auto on = tasks.find(t->parent); on != tasks.end()) std::erase(on->second->over, t->id);
        if (overlayFocus == t->id) {
            overlayFocus = 0;
            if (activeTask > 0) tell("focus %d", activeTask);
        }
    }
    if (t->layer != nullptr) zwlr_layer_surface_v1_destroy(t->layer);
    if (t->xsurface != nullptr) xdg_surface_destroy(t->xsurface);
    wl_surface_destroy(t->surface);
    ALOGI("hwc3-wayland: task %d: %s destroyed", t->id, t->toplevel != nullptr ? "xdg_toplevel" : t->layer != nullptr ? "layer surface" : "overlay");
    t->surface = nullptr, t->xsurface = nullptr, t->toplevel = nullptr, t->sub = nullptr, t->decoration = nullptr, t->layer = nullptr;
    t->layerX = INT32_MIN, t->framed = false;
    t->viewport = nullptr, t->target = nullptr, t->targetSub = nullptr, t->targetViewport = nullptr;
    t->configured = false, t->shown = false, t->activated = false, t->subsurfaces = 0, t->margin = 0, t->dirty = true;
    t->suspended = false, t->leaving = false, t->entered = false, t->onOutputs = 0;
    // what the desktop asked of this window and waits for goes with it: a layer that comes instead has no xdg_surface to answer with
    t->awaitsSize = 0, t->configures.clear(), t->awaitsFullscreen = t->wantsFullscreen = t->resizing = t->restored = false;
    t->askedW = t->askedH = t->boxW = t->boxH = t->toldW = t->toldH = 0;
    if (!t->system()) tellState(t);
    updateAway(t);   // (of picture-in-picture: what comes instead is shown)
    t->parent = 0, t->over.clear();
    t->overX = t->overY = t->cutX = t->cutY = t->cutW = t->cutH = 0;
}

// A task sent away where the desktop does not minimize (mu held): its window goes, and comes anew once Android shows the task again.
// "unshown": it had not shown a frame yet, and none will come
void State::toBackground(Task* t) {
    const bool drawn = t->shown;
    background.insert(t->id);
    if (t->fullscreen) fullscreens.insert(t->id); else fullscreens.erase(t->id);   // it comes again as it was
    ALOGI("hwc3-wayland: task %d: in the background: the desktop does not minimize, its window goes", t->id);
    destroyToplevel(t);
    t->hidden = false;   // (no window that keeps its last frame)
    tell("gone %d", t->id);
    if (!drawn) tell("unshown %d", t->id);
}

// The task's icon on its toplevel (mu held; applies with the toplevel's next commit): one buffer of the broker's pixels
// (wl_shm, the size the broker drew, scale 1), destroyed with the icon object once it is set (the toplevel keeps its icon)
void State::setIcon(Task* t) {
    auto it = taskIcons.find(t->id);
    if (icons == nullptr || t->toplevel == nullptr || it == taskIcons.end()) return;
    const int32_t size = it->second.size;
    wl_shm_pool* pool = wl_shm_create_pool(shm, it->second.fd.get(), size * size * 4);
    wl_buffer* buffer = wl_shm_pool_create_buffer(pool, 0, size, size, size * 4, WL_SHM_FORMAT_ARGB8888);
    xdg_toplevel_icon_v1* icon = xdg_toplevel_icon_manager_v1_create_icon(icons);
    xdg_toplevel_icon_v1_add_buffer(icon, buffer, 1);
    xdg_toplevel_icon_manager_v1_set_icon(icons, t->toplevel, icon);
    xdg_toplevel_icon_v1_destroy(icon);
    wl_buffer_destroy(buffer);
    wl_shm_pool_destroy(pool);
    ALOGI("hwc3-wayland: task %d: icon %dx%d (xdg-toplevel-icon-v1)", t->id, size, size);
}

// xdg-activation-v1: the bridge asks the compositor to activate a window only with what shows that
// the user wants it: the desktop launcher's token, or a token for the user's input in the window of the app that started
// it (its serial, the seat, that window: what the protocol asks for, xdg_activation_token_v1.set_serial/set_surface).
// Without either it asks for nothing: whether a new window takes the focus is then the compositor's policy (KWin: focus
// stealing prevention; Mutter: focus-new-windows). Called with mu held, once the task's window is configured.
void State::activateWith(Task* t) {
    auto a = asked.find(t->id);
    if (a == asked.end() || a->second.token.empty() || activation == nullptr) return;
    ALOGI("hwc3-wayland: task %d: activation with the token %s", t->id, a->second.token.c_str());
    xdg_activation_v1_activate(activation, a->second.token.c_str(), t->surface);
    asked.erase(a);
    activateId = t->id;
    activateDeadline = nowNs() + 1000000000;
}

// The system's dialog for an app (BiometricPrompt) is the child of the app's window and modal to it (mu held): the desktop keeps
// it above that window and gives it the focus, in whichever order it maps the two or activates them. Told before the dialog's
// first buffer, since the desktop decides on the focus with it, and again once the app's window has its own: xdg-shell takes no
// parent that is not mapped (KWin and Mutter do). Without xdg-dialog the child alone
void State::attachDialog(Task* t) {
    auto of = dialogOf.find(t->id);
    if (of == dialogOf.end() || t->toplevel == nullptr) return;
    auto p = tasks.find(of->second);
    if (p == tasks.end() || p->second->toplevel == nullptr) return;
    xdg_toplevel_set_parent(t->toplevel, p->second->toplevel);
    if (wmDialog != nullptr && t->dialog == nullptr) {
        t->dialog = xdg_wm_dialog_v1_get_xdg_dialog(wmDialog, t->toplevel);
        xdg_dialog_v1_set_modal(t->dialog);
    }
    if (!t->attached) ALOGI("hwc3-wayland: task %d: the dialog of task %d's window%s", t->id, of->second, t->dialog != nullptr ? ", modal" : "");
    t->attached = true;
}

void State::attachDialogsOf(int32_t id) {
    for (auto& [dialog, of] : dialogOf)
        if (auto it = tasks.find(dialog); of == id && it != tasks.end()) attachDialog(it->second.get());
}

void State::detachDialog(Task* t) {
    if (!t->attached) return;
    if (t->dialog != nullptr) xdg_dialog_v1_destroy(t->dialog);   // (not modal any more)
    t->dialog = nullptr, t->attached = false;
    xdg_toplevel_set_parent(t->toplevel, nullptr);
    ALOGI("hwc3-wayland: task %d: a window of its own, no dialog of another", t->id);
}

// a token for the user's last input in the window of task by, whose app started task id: asked for at the start, as the app
// may end that window before the new one is there. grace: only within AOSP's grace period after the input. id 0: for a
// program of the desktop that the app opens, told to the broker ("token BY TOKEN", "-" for none). mu held
void State::askToken(int32_t id, int32_t by, bool grace) {
    auto it = tasks.find(by);
    if (activation == nullptr || seat == nullptr || it == tasks.end() || it->second->surface == nullptr || it->second->inputSerial == 0) {
        ALOGI("hwc3-wayland: task %d: started by task %d, no input of the user there: no activation", id, by);
        if (id == 0) tell("token %d -", by); else attention(id);
        return;
    }
    const Task* from = it->second.get();
    if (const int64_t since = nowNs() - from->inputAt; grace && since >= kStartGraceNs) {
        ALOGI("hwc3-wayland: task %d: started by task %d, no input of the user within %" PRId64 " s (the last %.1f s before): no "
              "activation", id, by, kStartGraceNs / 1000000000, static_cast<double>(since) / 1e9);
        if (id == 0) tell("token %d -", by); else attention(id);
        return;
    }
    if (id != 0) asked.try_emplace(id);
    xdg_activation_token_v1* token = xdg_activation_v1_get_activation_token(activation);
    xdg_activation_token_v1_add_listener(token, &kActivationToken, new TokenFor{this, id, by});
    xdg_activation_token_v1_set_serial(token, from->inputSerial, seat);
    xdg_activation_token_v1_set_surface(token, from->surface);
    if (auto app = told.find(id); app != told.end()) xdg_activation_token_v1_set_app_id(token, app->second.first.c_str());
    xdg_activation_token_v1_commit(token);
    wl_display_flush(dpy);
    ALOGI("hwc3-wayland: task %d: started by task %d: a token for its input (serial %u)", id, by, from->inputSerial);
}

// an activity was started into a task whose window the desktop does not show, and nothing shows that the user wants it: the
// desktop marks the window in its task bar and activates nothing (mu held). Mutter marks it for a token asked for without an
// input of the user's. KWin 6.8 grants such a token (the focus would go there) and marks the window for one it does not know;
// where no window is active it shows it
void State::attention(int32_t id) {
    auto it = tasks.find(id);
    if (activation == nullptr || it == tasks.end() || it->second->toplevel == nullptr) return;
    it->second->attention = !it->second->away;   // (it is on its way out)
    if (!it->second->away) return;
    ALOGI("hwc3-wayland: task %d: attention asked of the desktop", id);
    if (kwin) {
        xdg_activation_v1_activate(activation, "no-input", it->second->surface);
    } else {
        xdg_activation_token_v1* token = xdg_activation_v1_get_activation_token(activation);
        xdg_activation_token_v1_add_listener(token, &kActivationToken, new TokenFor{this, id, -1});
        xdg_activation_token_v1_commit(token);
    }
    wl_display_flush(dpy);
}

// Android focused a task whose window the desktop did not activate: the active window keeps the focus (DesktopTasks)
void State::refuse(int32_t id) {
    int32_t active = 0;
    for (auto& [other, t] : tasks)
        if (t->activated && !t->system()) active = other;
    if (id > 0 && active != 0 && active != id) tell("refused %d %d", id, active);
}

}  // namespace aidl::android::hardware::graphics::composer3::impl

// Which layer is in which window and how: planes, overlays, the client target's part, a window's commit.
#include "Cells.h"
#include "WaylandState.h"

#include <drm_fourcc.h>
#include <inttypes.h>
#include <unistd.h>

namespace aidl::android::hardware::graphics::composer3::impl {

namespace {

constexpr int64_t kTurnNs = 1000000000;   // the tasks' new bounds after the display turned, at the latest
// WindowManager's types of the system's dialogs (WindowManager.LayoutParams): a window of no task of one of them is a
// window of the desktop of its own, as on a device it lies over the apps for the user to answer (the crash and ANR dialogs,
// BaseErrorDialog: TYPE_SYSTEM_ALERT, of a persistent process TYPE_SYSTEM_ERROR; TYPE_SYSTEM_DIALOG, TYPE_KEYGUARD_DIALOG)
constexpr int32_t kTypeSystemAlert = 2003, kTypeSystemDialog = 2008, kTypeKeyguardDialog = 2009, kTypeSystemError = 2010;
constexpr size_t kRefusedMost = 8;   // buffers of a layer the compositor refused: no more are tried
constexpr int32_t kTypeWallpaper = 2013;   // (an app's live wallpaper: behind the home screen, no window of the desktop)

}  // namespace

// an app's uid (Process.FIRST_APPLICATION_UID .. LAST_APPLICATION_UID of any user): its windows of no task (an overlay, its
// own toast view) are windows of the desktop of their app
bool appUid(int32_t uid) { return uid >= 0 && uid % 100000 >= 10000 && uid % 100000 <= 19999; }

namespace {

// an app's window types that lie over other apps on a device (WindowManager.LayoutParams)
bool overlayType(int32_t type) {
    switch (type) {
        case 2002: case 2003: case 2005: case 2006: case 2007: case 2010:   // PHONE, SYSTEM_ALERT, TOAST, SYSTEM_OVERLAY, PRIORITY_PHONE, SYSTEM_ERROR
        case 2032: case 2038:   // ACCESSIBILITY_OVERLAY, APPLICATION_OVERLAY
            return true;
        default: return false;
    }
}

}  // namespace

// the window of the desktop a layer belongs to: its task's (the task id, > 0), a window of no task of its own (minus the id
// of the outermost layer that carries the window's type, WindowManager's window surface, < 0; frameworks/native the-windows-a-host-shows-tasks-in,
// frameworks/base overlay-of-a-window-without-task): a system dialog's, or an app's (its owner's uid an app's: an overlay, a toast view of its own), or
// none (0: a layer of the display). appWindows: the windows of no task that have a layer of an app's uid in this frame; a
// layer of another uid on such a window (the system's overlay on it, the broker's caption: frameworks/base overlay-of-a-window-without-task) is its too
int32_t windowOfLayer(const Layer* layer, const std::set<int32_t>& appWindows) {
    if (layer->getTaskId() != 0) return layer->getTaskId();
    const int32_t window = -static_cast<int32_t>(layer->getWindowId() & 0x7fffffff);
    switch (layer->getWindowType()) {
        case 0:
        case kTypeWallpaper:
            return 0;
        case kTypeSystemAlert:
        case kTypeSystemDialog:
        case kTypeKeyguardDialog:
        case kTypeSystemError:
            return window;
        default:
            return appUid(layer->getOwnerUid()) || appWindows.count(window) != 0 ? window : 0;
    }
}

namespace {

// alpha-modifier-v1's factor
uint32_t multiplier(float alpha) { return static_cast<uint32_t>(std::lround(static_cast<double>(alpha) * UINT32_MAX)); }

// a layer's source crop (its buffer's pixels, w x h) in the transformed buffer, which wp_viewport's source names (surface
// coordinates after the buffer transform): its corners flipped, then turned a quarter clockwise, as the picture is
common::FRect transformedCrop(const common::FRect& c, common::Transform t, float w, float h) {
    const int32_t bits = static_cast<int32_t>(t);
    const auto map = [&](float x, float y) {
        if (bits & 1) x = w - x;
        if (bits & 2) y = h - y;
        if (bits & 4) {
            const float turned = h - y;
            y = x, x = turned;
        }
        return std::pair<float, float>{x, y};
    };
    const auto [x0, y0] = map(c.left, c.top);
    const auto [x1, y1] = map(c.right, c.bottom);
    return {std::min(x0, x1), std::min(y0, y1), std::max(x0, x1), std::max(y0, y1)};
}

}  // namespace

// The apps' overlays (mu held; their layers' and the tasks' bounds are this frame's): each is a subsurface of the active window
// where that is a task's, cut to it, so it lies over Android's apps as on a device and never over another program. Android
// lays them out within that window (the broker's OverlayArea). Without such a window they are on no surface; for their
// apps they stay shown
void State::placeOverlays(const std::map<int32_t, std::array<int32_t, 5>>& seen) {
    auto a = tasks.find(activeTask);
    Task* active = a != tasks.end() && a->first > 0 && a->second->toplevel != nullptr && a->second->shown ? a->second.get() : nullptr;
    std::vector<Task*> on;
    for (auto& [id, t] : tasks) {
        if (!t->overlay) continue;
        const bool shows = active != nullptr && seen.count(id) != 0;
        if (t->surface != nullptr && (!shows || t->parent != active->id)) destroyToplevel(t.get());
        if (!shows) continue;
        if (t->surface == nullptr) {
            makeSurfaces(t.get(), false);
            t->sub = wl_subcompositor_get_subsurface(subcompositor, t->surface, active->surface);
            wl_subsurface_set_desync(t->sub);   // its frames do not wait for the window's
            t->parent = active->id;
            t->configured = true;
            ALOGI("hwc3-wayland: task %d: an overlay of uid %d on task %d's window%s", id, t->uid, active->id, inputText(t->input));
        }
        on.push_back(t.get());
        const int32_t x = static_cast<int32_t>(std::lround((t->x - active->x) / scale)), y = static_cast<int32_t>(std::lround((t->y - active->y) / scale));
        const int32_t left = std::max(x, 0), top = std::max(y, 0);
        const int32_t w = std::max(0, std::min(x + logical(t->w), logical(active->w)) - left), h = std::max(0, std::min(y + logical(t->h), logical(active->h)) - top);
        if (x == t->overX && y == t->overY && left - x == t->cutX && top - y == t->cutY && w == t->cutW && h == t->cutH) continue;
        if (left - x != t->cutX || top - y != t->cutY || w != t->cutW || h != t->cutH) {
            t->dirty = true;
            for (auto& [layer, p] : planes)
                if (p->task == id) p->dirty = true;
        }
        t->overX = x, t->overY = y, t->cutX = left - x, t->cutY = top - y, t->cutW = w, t->cutH = h;
        active->dirty = true;
        ALOGI("hwc3-wayland: task %d: at %d,%d on task %d's window, %dx%d of it from %d,%d within", id, x, y, active->id, w, h, t->cutX, t->cutY);
    }
    if (active == nullptr) return;
    std::stable_sort(on.begin(), on.end(), [](const Task* l, const Task* r) { return l->z < r->z; });
    std::vector<int32_t> ids;
    int32_t focus = 0;   // the topmost that takes the keys has Android's focus, as on a device
    for (const Task* t : on) {
        ids.push_back(t->id);
        if (!(t->input & kNotFocusable)) focus = t->id;
    }
    if (ids != active->over) active->over = std::move(ids), active->dirty = true;
    if (focus != overlayFocus) {
        overlayFocus = focus;
        tell("focus %d", focus != 0 ? focus : active->id);
    }
}

// which task is where: SurfaceFlinger's layers carry their task's id (frameworks/native the-windows-a-host-shows-tasks-in, Layer::getTaskId), a system
// dialog's layers their window (windowOf). A task is its bounds from SurfaceFlinger (WindowManager's, frameworks/native the-windows-a-host-shows-tasks-in,
// Layer::getTaskBounds), whichever of its layers a frame has (an activity made again has no layer for a frame: its window
// keeps its size); a system dialog the bounds of its layers' display frames. On the display: left, top, right, bottom, and
// the highest z of its layers
std::map<int32_t, std::array<int32_t, 5>> State::bounds(Display* display) const {
    std::map<int32_t, std::array<int32_t, 5>> seen;
    for (Layer* layer : display->getOrderedLayers()) {
        const int32_t id = windowOf(layer);
        if (id == 0 || removed.count(id) != 0) continue;
        common::Rect f = id > 0 ? layer->getTaskBounds() : layer->getDisplayFrame();   // within the display: wp_viewport's source must be
        f.left = std::max(f.left, 0), f.top = std::max(f.top, 0), f.right = std::min(f.right, displayWidth), f.bottom = std::min(f.bottom, displayHeight);
        if (f.right <= f.left || f.bottom <= f.top) continue;
        auto [it, fresh] = seen.try_emplace(id, std::array<int32_t, 5>{f.left, f.top, f.right, f.bottom, layer->getZOrder()});
        if (fresh) continue;
        auto& b = it->second;
        b = {std::min(b[0], f.left), std::min(b[1], f.top), std::max(b[2], f.right), std::max(b[3], f.bottom),
             std::max(b[4], layer->getZOrder())};
    }
    return seen;
}

// A task seen the first time gets its toplevel once the broker told its app (now, or later in taskLine); one without layers
// in the frames of kGoneAfterNs is hidden (loop): its window keeps its last frame until its layers come again (Android shows
// the task again: the task above it went, or the desktop's activation or a start brought it to the front). A task hidden
// before it had a window gets one with the name told when its layers come. Android's top task is the one with the highest layer.
void State::layout(Display* display, int64_t now) {
    const std::map<int32_t, std::array<int32_t, 5>> seen = bounds(display);
    std::set<int32_t> beyond;   // the tasks whose bounds the display does not hold
    std::map<int32_t, std::set<int32_t>> uids;   // the app uids of each window's layers (frameworks/native the-windows-a-host-shows-tasks-in)
    std::set<int32_t> overlays;                  // the windows of no task of an overlay's type
    std::map<int32_t, uint32_t> inputs;          // a window of no task: the input flags all of its app's layers have
    for (Layer* layer : display->getOrderedLayers()) {
        const int32_t id = windowOf(layer);
        if (const auto f = layer->getTaskBounds(); id > 0 && (f.right > displayWidth || f.bottom > displayHeight)) beyond.insert(id);
        if (id != 0 && appUid(layer->getOwnerUid())) uids[id].insert(layer->getOwnerUid());
        if (id < 0 && appUid(layer->getOwnerUid())) {
            auto [in, first] = inputs.try_emplace(id, layer->getWindowInput());
            if (!first) in->second &= layer->getWindowInput();
            if (overlayType(layer->getWindowType())) overlays.insert(id);
        }
    }
    for (auto& [id, t] : tasks)
        if (seen.count(id) == 0) {
            background.erase(id);   // its next layers are Android showing it again
            if (t->missingSince == 0) t->missingSince = now;
        }
    int32_t top = 0, topZ = INT32_MIN;
    for (auto& [id, b] : seen) {
        auto& t = tasks[id];
        const bool fresh = t == nullptr;
        if (fresh) {
            t = std::make_unique<Task>();
            t->st = this;
            t->id = id;
            t->seenAt = now;
            t->framesWatched = watched.count(id) != 0;
            t->framesToldAt = now;
        }
        // SurfaceFlinger turns the display a few frames before WindowManager sizes the tasks: cut to the turned display the old
        // bounds would answer the desktop's configure with a size nobody asked for
        // or its bounds are the new size already, cut to the display before the turn (two turns within a few frames), or a next
        // turn is asked for (askDisplay) and they are not the size for it; a window the desktop sizes may have the size for the
        // next turn, cut to this display, before the output tells of it
        const int32_t w = b[2] - b[0], h = b[3] - b[1];
        const int32_t aw = static_cast<int32_t>(std::lround(t->askedW * scale)), ah = static_cast<int32_t>(std::lround(t->askedH * scale));
        const auto cutTo = [&](int32_t width, int32_t height) { return w == std::min(aw, width) && h == std::min(ah, height); };
        const bool cut = (w != aw || h != ah) && (askedPixels.first > 0 || cutTo(displayHeight, displayWidth) ||
                ((t->maximized || t->fullscreen || t->tiled) && cutTo(displayWidth, displayHeight)));
        // shown again: Android's caption comes before the app has drawn, the window would show nothing else
        const bool waits = t->hidden && !t->uids.empty() && uids.count(id) == 0;
        t->stale = waits || (!fresh && (beyond.count(id) != 0 || cut) && now - turnedAt < kTurnNs);
        if (t->stale) {
            if (!waits) t->missingSince = 0;
            continue;
        }
        const int32_t x = b[0], y = b[1];
        if (fresh || x != t->x || y != t->y || b[2] - x != t->w || b[3] - y != t->h) {
            ALOGI("hwc3-wayland: task %d at %d,%d %dx%d", id, x, y, b[2] - x, b[3] - y);
            t->dirty = true;
            for (auto& [layer, p] : planes)   // their places are relative to the task's
                if (p->task == id) p->dirty = true;
        }
        const bool resized = b[2] - x != t->w || b[3] - y != t->h;
        t->x = x, t->y = y, t->w = b[2] - x, t->h = b[3] - y, t->z = b[4], t->missingSince = 0;
        if (auto u = uids.find(id); u != uids.end()) t->uids = u->second;
        // a window of no task of an app's uid (one owner per window: WindowManager's of its content) is the app's; a system
        // dialog's type with it is an app's too (TYPE_SYSTEM_ALERT of an app of target SDK < 26)
        if (fresh && id < 0 && !t->uids.empty()) t->uid = *t->uids.begin(), t->overlay = overlays.count(id) != 0;
        if (auto in = inputs.find(id); t->uid != 0 && in != inputs.end() && in->second != t->input) {
            // its decoration is the one it was made with; what it takes follows at once
            if (!fresh) ALOGI("hwc3-wayland: task %d: input flags%s (were %u)", id, inputText(in->second), t->input);
            t->input = in->second;
            if (t->surface != nullptr) { inputRegion(t.get()); t->dirty = true; }
        }
        if (t->awaitsSize != 0 && resized) {   // the size restored, or the one Android gave it: this frame is its window's first
            t->resizing = false;
            configureFirst(t.get(), t->configures.back().serial);
        }
        if (t->hidden) {   // Android shows the hidden task again: its window shows its frames again
            t->hidden = false;
            ALOGI("hwc3-wayland: task %d: layers again, its window shows them", id);
            tell("shown %d", id);
        }
        if (t->system() && t->toplevel != nullptr && resized) {   // Android's new size (createToplevel)
            xdg_toplevel_set_min_size(t->toplevel, logical(t->w), logical(t->h));
            xdg_toplevel_set_max_size(t->toplevel, logical(t->w), logical(t->h));
            if (t->uid == 0) tell("dialog %d %d %d", id, t->w, t->h);
            else if (!(t->input & kNotTouchable)) tell("dialog %d %d %d %d", id, t->w, t->h, t->uid);
        }
        if (t->uid != 0) {   // an app's window of no task: placed below, once its app's windows are known in this frame
            if (fresh)
                ALOGI("hwc3-wayland: task %d: a window of no task of uid %d, first layers at monotonic %" PRId64 " ms", id, t->uid,
                      now / 1000000);
        } else if (fresh) {   // no window before the broker told its app: the home task gets none
            auto named = told.find(id);
            if (t->system()) {   // a dialog of the system: no broker's word on it, the system's app id
                ALOGI("hwc3-wayland: task %d: a system dialog of no task, first layers at monotonic %" PRId64 " ms", id,
                      now / 1000000);
                createSystemToplevel(t.get());
            } else if (named != told.end()) {
                ALOGI("hwc3-wayland: task %d: first layers at monotonic %" PRId64 " ms, its app told before", id, now / 1000000);
                makeWindow(t.get(), named->second.second, named->second.first);
            } else {
                ALOGI("hwc3-wayland: task %d: first layers at monotonic %" PRId64 " ms, waiting for the broker to tell its app",
                      id, now / 1000000);
            }
        }
        if (auto named = told.find(id); !fresh && id > 0 && t->surface == nullptr && background.count(id) == 0 && named != told.end() && !outputs.empty()) {
            ALOGI("hwc3-wayland: task %d: its window again", id);   // (the desktop had taken its layer away, or it was in the background)
            makeWindow(t.get(), named->second.second, named->second.first);
        }
        if (id > 0 && b[4] > topZ) topZ = b[4], top = id;
    }
    for (auto& [id, t] : tasks)   // when it comes, and anew when its parent's window went
        if (t->uid != 0 && seen.count(id) != 0) placeAppWindow(t.get());
    placeOverlays(seen);
    if (top != 0 && top != topTask) {   // Android brought a task to the front: the desktop decides (activation)
        topTask = top;
        Task* t = tasks[top].get();
        // without a word from the broker how (activateWith), nothing shows that the user wants it: no activation
        if (t->configured && !t->activated && activateId != top && asked.count(top) == 0) refuse(top);
    }
}

// Which of a task's layers the desktop composes: each as a wl_subsurface of its task's
// window, so a window shows the layers of its task and nothing else, wherever the tasks lie on the display. A layer stays
// in SurfaceFlinger's client target (the reason, else nullptr) when SurfaceFlinger composes it itself (shadows, blur and
// the like), when a subsurface cannot show it the same (core Wayland with its buffer transform, wp_viewporter, linux-dmabuf
// and, where the compositor has them, alpha-modifier-v1 for a plane alpha and color-representation-v1 for a YCbCr buffer's
// matrix and range, its dataspace's: no coverage blending, no colour transform, a place off the desktop's logical pixels at
// a fractional scale, a format the compositor does not take, a plane alpha without alpha-modifier-v1, a YCbCr buffer without
// color-representation-v1, of 10 bits or of a matrix and range it does not take), or when it lies over such a layer of its task (the
// client target is the window's top surface).
const char* State::clientReason(Layer* layer, const std::array<int32_t, 5>& task, const std::vector<common::Rect>& below) const {
    const Composition type = layer->getCompositionType();
    if (type == Composition::CLIENT) return "SurfaceFlinger composes it";
    const common::Rect f = layer->getDisplayFrame();
    for (const common::Rect& c : below)
        if (f.left < c.right && c.left < f.right && f.top < c.bottom && c.top < f.bottom) return "over a layer in the client target";
    const auto whole = [this](int32_t pixels) { return std::fabs(pixels / scale - std::round(pixels / scale)) < 1e-3; };
    const int32_t w = f.right - f.left, h = f.bottom - f.top;
    if (!whole(f.left - task[0]) || !whole(f.top - task[1]) || (w != task[2] - task[0] && !whole(w)) ||
        (h != task[3] - task[1] && !whole(h)))
        return "off the desktop's logical pixels";
    if (type == Composition::SOLID_COLOR) return nullptr;
    if (type != Composition::DEVICE) return "its composition type";
    if (layer->getPlaneAlpha() < 1.0f && alphaModifier == nullptr) return "a plane alpha (the compositor has no alpha-modifier-v1)";
    if (layer->getBlendMode() == common::BlendMode::COVERAGE) return "coverage blending";
    if (const auto& m = layer->getColorTransform()) {
        for (size_t i = 0; i < 16; i++)
            if (std::fabs((*m)[i] - (i % 5 == 0 ? 1.0f : 0.0f)) > 1e-6f) return "a colour transform";
    }
    const buffer_handle_t handle = layer->getBuffer().getBuffer();
    if (handle == nullptr) return "no buffer";
    const auto* ch = reinterpret_cast<const cros_gralloc_handle*>(handle);
    const uint32_t format = layer->getBlendMode() == common::BlendMode::NONE ? opaqueFormat(ch->format) : ch->format;
    if (inSharedMemory(ch)) {
        if (isYcbcr(ch->format)) return "a YCbCr buffer in shared memory";
        if (shmFormats.count(format) == 0 && exchangedFormat(format) == 0) return "a format the compositor does not take";
        if (ch->offsets[0] + uint64_t{ch->strides[0]} * ch->height > INT32_MAX) return "larger than a wl_shm buffer";
    } else if (isYcbcr(ch->format)) {
        // the desktop is not told a buffer's transfer, and KWin shows one of 10 bits with another than an SDR video's
        if (ch->format == DRM_FORMAT_P010) return "a YCbCr buffer of 10 bits (its transfer is not told to the compositor)";
        if (colorReps == nullptr) return "a YCbCr buffer (the compositor has no color-representation-v1)";
        const auto cr = ycbcrOf(layer->getDataspace());
        if (cr.first == 0 || ycbcrTaken.count(cr) == 0) return "a YCbCr buffer of a matrix and range the compositor does not take";
    }
    if (!inSharedMemory(ch) && formats.count({format, ch->format_modifier}) == 0) return "a format the compositor does not take";
    if (auto r = refused.find(layer->getId()); r != refused.end()) {
        BufferKey key;
        if (r->second.size() >= kRefusedMost || !keyOf(ch, layer->getBlendMode() == common::BlendMode::NONE, &key) ||
            r->second.count(key) != 0)
            return "the compositor refused its buffer";
    }
    const common::FRect c = layer->getSourceCrop();
    if (c.left < 0 || c.top < 0 || c.right > ch->width || c.bottom > ch->height || c.right - c.left < 1 || c.bottom - c.top < 1)
        return "a source crop outside its buffer";
    return nullptr;
}

void State::dropSheets(Task* t) {
    if (t->sheets == nullptr) return;
    for (Buffer& b : t->sheets->buffers) dropBuffer(&b);
    t->sheets = nullptr, t->separated = false;
}

// Which windows' layers this frame's client target has (validateDisplay; mu held): all, unless one's that are not opaque lie over
// another's. The one that waited longest goes first, of the same the upper one; with it who is not mixed with it. A window
// SurfaceFlinger composes a layer of itself is in every frame. bounds: the windows' places
void State::takeTurns(const std::vector<std::pair<int32_t, Layer*>>& layers, const std::map<int32_t, std::array<int32_t, 5>>& bounds,
                      const std::map<int64_t, const char*>& reasons) {
    waiting.clear();
    const bool asked = std::exchange(turnAsked, false);
    const auto drawn = [&] {
        for (const auto& [id, layer] : layers)
            if (waiting.count(id) == 0)
                clientLayers.push_back({id, layer->getDisplayFrame(), layer->getBlendMode() == common::BlendMode::NONE && layer->getPlaneAlpha() >= 1.0f});
    };
    drawn();
    if (clientTasks.size() < 2) {
        turns.clear();
        return;
    }
    // two windows by themselves: one of a third over both would hide that they are mixed
    std::set<std::pair<int32_t, int32_t>> mixed;
    const auto over = [&](int32_t id, int32_t under) {
        const auto& b = bounds.at(id);
        const int32_t w = b[2] - b[0], h = b[3] - b[1];
        std::vector<Cells::Layer> in;
        bool others = false, own = false;
        for (const ClientLayer& c : clientLayers) {
            if (c.window != id && c.window != under) continue;
            const common::Rect f{std::clamp(c.frame.left - b[0], 0, w), std::clamp(c.frame.top - b[1], 0, h), std::clamp(c.frame.right - b[0], 0, w), std::clamp(c.frame.bottom - b[1], 0, h)};
            if (f.left >= f.right || f.top >= f.bottom) continue;
            in.push_back({f.left, f.top, f.right, f.bottom, c.window == id, c.opaque});
            others |= c.window == under;
            own |= others && c.window == id;   // (above one of the other window)
        }
        return own && Cells(in, w, h).mixed();
    };
    for (auto a = clientTasks.begin(); a != clientTasks.end(); ++a)
        for (auto b = std::next(a); b != clientTasks.end(); ++b) {
            const auto &pa = bounds.at(*a), &pb = bounds.at(*b);
            if (pa[0] < pb[2] && pb[0] < pa[2] && pa[1] < pb[3] && pb[1] < pa[3] && (over(*a, *b) || over(*b, *a))) mixed.insert({*a, *b});
        }
    if (mixed.empty()) {
        turns.clear();
        return;
    }
    const auto apart = [&](int32_t a, int32_t b) { return mixed.count(std::minmax(a, b)) == 0; };
    std::set<int32_t> always;
    std::map<int32_t, size_t> now;
    for (const auto& [id, layer] : layers) {
        if (layer->getCompositionType() == Composition::CLIENT) always.insert(id);
        const common::Rect f = layer->getDisplayFrame();
        const common::FRect c = layer->getSourceCrop();
        size_t& sum = now[id];
        const auto add = [&sum](auto v) { sum = sum * 1000003 + std::hash<decltype(v)>{}(v); };
        add(layer->getId()), add(static_cast<const void*>(layer->getBuffer().getBuffer())), add(layer->getZOrder()), add(layer->getPlaneAlpha());
        add(f.left), add(f.top), add(f.right), add(f.bottom), add(c.left), add(c.top), add(c.right), add(c.bottom), add(static_cast<int32_t>(layer->getTransform()));
    }
    std::vector<int32_t> order;
    for (int32_t id : clientTasks) {
        if (std::none_of(clientTasks.begin(), clientTasks.end(), [&](int32_t o) { return o != id && !apart(id, o); })) {
            turns.erase(id);
            continue;
        }
        Turn& t = turns[id];
        if (!asked || t.layers != now[id]) t.owed = true;
        t.layers = now[id];
        order.push_back(id);
    }
    std::erase_if(turns, [this](const auto& t) { return clientTasks.count(t.first) == 0; });
    std::sort(order.begin(), order.end(), [&](int32_t a, int32_t b) {
        const Turn &ta = turns[a], &tb = turns[b];
        const auto key = [&](int32_t id, const Turn& t) { return std::tuple(always.count(id) == 0, !t.owed, t.drew, -bounds.at(id)[4]); };
        return key(a, ta) < key(b, tb);
    });
    std::vector<int32_t> in;
    ++turn;
    for (int32_t id : order) {
        if (always.count(id) == 0 && std::any_of(in.begin(), in.end(), [&](int32_t o) { return !apart(id, o); })) {
            waiting.insert(id);
            continue;
        }
        in.push_back(id);
        turns[id].drew = turn, turns[id].owed = false;
    }
    if (std::any_of(waiting.begin(), waiting.end(), [&](int32_t id) {
            return turns[id].owed && std::none_of(always.begin(), always.end(), [&](int32_t o) { return o != 0 && !apart(id, o); });
        })) {
        turnAsked = true;
        display->refresh();
    }
    const int64_t at = nowNs();
    if (turnsCost.since == 0) turnsCost.since = at;
    turnsCost.frames++, turnsCost.windows = std::max(turnsCost.windows, order.size());
    for (int32_t id : order) {
        Turn& t = turns[id];
        if (t.waits != 0) turnsCost.longest = std::max(turnsCost.longest, at - t.waits);
        if (waiting.count(id) == 0 || !t.owed) {
            t.waits = 0;
            continue;
        }
        if (t.waits == 0) t.waits = at;
        turnsCost.leftOut++;
        for (const auto& [window, layer] : layers)
            if (auto r = reasons.find(layer->getId()); window == id && r != reasons.end() && r->second != nullptr) turnsCost.kinds[r->second]++;
    }
    clientLayers.clear();
    drawn();
}

// a rare line of what the turns cost, nothing of the windows' contents or apps (mu held)
void State::tellTurns(int64_t now) {
    if (now - turnsCost.since < turnsToldEvery) return;
    std::string kinds;
    for (const auto& [kind, n] : turnsCost.kinds) kinds += (kinds.empty() ? "; layers: " : ", ") + std::to_string(n) + " " + std::string(kind);
    ALOGI("hwc3-wayland: turns in %" PRId64 " s at scale %.3f: %" PRIu64 " frames with windows mixed (%zu at most), %" PRIu64
          " times a window's new frame left out, the longest wait %.1f ms%s",
          (now - turnsCost.since) / 1000000000, scale, turnsCost.frames, turnsCost.windows, turnsCost.leftOut,
          static_cast<double>(turnsCost.longest) / 1e6, kinds.c_str());
    turnsCost = {}, turnsToldEvery = 60000000000;
}

// SurfaceFlinger has one client target for the display, where Android's tasks lie over each other while the desktop shows
// their windows side by side. Where a layer of another window is in this window's part of it (mu held), the window gets a copy
// without it: transparent where the window has no such layer itself, and the last pixels it had where the other one covers its
// own layer (NAMED LIMIT: that part stands still until it is uncovered) or is mixed with it for want of turns (takeTurns). before: the
// client target it showed until now. waits: nothing of the window is in this one, it keeps its picture
void State::separate(Task* t, Buffer* target, Buffer* before, bool waits) {
    const bool was = t->separated;
    if (waits && was && t->sheets != nullptr && t->sheets->w == t->w && t->sheets->h == t->h) return;
    t->separated = false;
    if (t->surface == nullptr || t->w <= 0 || t->h <= 0) return;
    const auto clip = [t](const common::Rect& f) {
        return common::Rect{std::clamp(f.left - t->x, 0, t->w), std::clamp(f.top - t->y, 0, t->h),
                            std::clamp(f.right - t->x, 0, t->w), std::clamp(f.bottom - t->y, 0, t->h)};
    };
    std::vector<Cells::Layer> in;
    bool others = waits;
    if (waits) in = {{0, 0, t->w, t->h, true, false}, {0, 0, t->w, t->h, false, true}};
    for (const ClientLayer& c : clientLayers) {
        if (waits) break;
        const common::Rect f = clip(c.frame);
        if (f.left >= f.right || f.top >= f.bottom) continue;
        in.push_back({f.left, f.top, f.right, f.bottom, c.window == t->id, c.opaque});
        others |= c.window != t->id;
    }
    BufferReader::Source* from = others ? readable(target) : nullptr;
    if (from == nullptr) {
        if (t->sheets != nullptr && !was && std::none_of(std::begin(t->sheets->buffers), std::end(t->sheets->buffers), [](const Buffer& b) { return b.busy; }))
            dropSheets(t);
        return;
    }
    const Cells cells(in, t->w, t->h);
    const auto shows = [](Cells::Cell c) { return c == Cells::kFree || c == Cells::kOwn; };   // what the client target has there
    std::unique_ptr<Sheets> old;   // of another size: its pixels are the last ones still
    if (t->sheets != nullptr && (t->sheets->w != t->w || t->sheets->h != t->h)) old = std::move(t->sheets);
    if (t->sheets == nullptr) {
        auto n = std::make_unique<Sheets>();
        n->w = t->w, n->h = t->h, n->size = static_cast<size_t>(t->w) * static_cast<size_t>(t->h);
        const size_t bytes = n->size * 4;
        ::android::base::unique_fd fd(memfd_create("ahl-sheets", MFD_CLOEXEC));
        void* px = !fd.ok() || bytes * Sheets::kCount > INT32_MAX || ftruncate(fd.get(), static_cast<off_t>(bytes * Sheets::kCount)) != 0
                           ? MAP_FAILED
                           : mmap(nullptr, bytes * Sheets::kCount, PROT_READ | PROT_WRITE, MAP_SHARED, fd.get(), 0);
        if (px != MAP_FAILED) {
            n->px = static_cast<uint32_t*>(px);
            wl_shm_pool* pool = wl_shm_create_pool(shm, fd.get(), static_cast<int32_t>(bytes * Sheets::kCount));
            for (size_t i = 0; i < Sheets::kCount; i++) {
                Buffer& b = n->buffers[i];
                b.wl = wl_shm_pool_create_buffer(pool, static_cast<int32_t>(bytes * i), t->w, t->h, t->w * 4, WL_SHM_FORMAT_ARGB8888);
                byWl[b.wl] = &b;
                wl_buffer_add_listener(b.wl, &kBuffer, this);
            }
            wl_shm_pool_destroy(pool);
            t->sheets = std::move(n);
        }
        if (!was && t->sheets != nullptr)
            ALOGI("hwc3-wayland: task %d: other windows' layers in its part of the client target, shown without them", t->id);
    }
    if (t->sheets != nullptr) {
        Sheets& s = *t->sheets;
        size_t next = 0;
        while (next < Sheets::kCount && (s.buffers[next].busy || (was && old == nullptr && next == s.shown))) next++;
        if (next == Sheets::kCount) {   // the compositor holds them all: the window keeps the last one for this frame
            t->separated = was && old == nullptr;
            return;
        }
        // the window's part of the client target, as far as that reaches
        const int32_t partX = std::max(t->x, 0), partY = std::max(t->y, 0);
        const int32_t partW = std::min(t->x + t->w, static_cast<int32_t>(target->key.width)) - partX;
        const int32_t partH = std::min(t->y + t->h, static_cast<int32_t>(target->key.height)) - partY;
        BufferReader::Pixels part;
        if (partW > 0 && partH > 0) {
            part = reader.read(0, from, static_cast<uint32_t>(partX), static_cast<uint32_t>(partY), static_cast<uint32_t>(partW), static_cast<uint32_t>(partH));
            if (part.px == nullptr) {   // the window keeps its last picture, as above
                t->separated = was && old == nullptr;
                if (old != nullptr)
                    for (Buffer& b : old->buffers) dropBuffer(&b);
                return;
            }
        }
        // the window's last pixels: the last sheet's, else those of the client target it showed directly
        const Sheets* last = old != nullptr ? old.get() : was ? &s : nullptr;
        const uint32_t* kept = nullptr;
        size_t keptStride = 0;
        int32_t keptW = 0, keptH = 0;
        bool swap = false;
        BufferReader::Source* direct = nullptr;
        const auto swapped = [](const Buffer* b) { return b->key.format == DRM_FORMAT_ABGR8888 || b->key.format == DRM_FORMAT_XBGR8888; };
        if (was && last != nullptr) {
            kept = last->px + last->shown * last->size, keptStride = static_cast<size_t>(last->w), keptW = last->w, keptH = last->h;
        } else if (before != nullptr && before != target && t->targetX >= 0 && t->targetY >= 0 && (direct = readable(before)) != nullptr) {
            swap = swapped(before);
            keptW = std::min(t->targetW, static_cast<int32_t>(before->key.width) - t->targetX);
            keptH = std::min(t->targetH, static_cast<int32_t>(before->key.height) - t->targetY);
            if (keptW > 0 && keptH > 0) {
                const auto last = reader.read(1, direct, static_cast<uint32_t>(t->targetX), static_cast<uint32_t>(t->targetY),
                                              static_cast<uint32_t>(keptW), static_cast<uint32_t>(keptH));
                kept = last.px, keptStride = last.stride;
            }
        }
        uint32_t* to = s.px + next * s.size;
        for (size_t row = 0; row + 1 < cells.ys.size(); row++)
            for (int32_t y = cells.ys[row]; y < cells.ys[row + 1]; y++)
                for (size_t column = 0, end; column < cells.columns; column = end) {
                    const Cells::Cell* of = &cells.cells[row * cells.columns];
                    const Cells::Cell cell = of[column];
                    for (end = column + 1; end < cells.columns && (of[end] == cell || (shows(of[end]) && shows(cell)));) end++;
                    const int32_t x = cells.xs[column], n = cells.xs[end] - x;
                    uint32_t* px = to + static_cast<size_t>(y) * static_cast<size_t>(t->w) + x;
                    int32_t got = 0;
                    if (shows(cell)) {   // (free: transparent there, or a shadow of the window's layers)
                        const int32_t dx = t->x + x, dy = t->y + y;
                        const int32_t skip = std::clamp(-dx, 0, n);
                        if (skip > 0) memset(px, 0, static_cast<size_t>(skip) * 4);
                        got = skip;
                        if (dy >= 0 && dy < static_cast<int32_t>(target->key.height)) {
                            const int32_t most = std::clamp(static_cast<int32_t>(target->key.width) - dx - skip, 0, n - skip);
                            if (most > 0)
                                copyPixels(px + skip, part.px + static_cast<size_t>(dy - partY) * part.stride + (dx + skip - partX), static_cast<size_t>(most), swapped(target));
                            got += most;
                        }
                    } else if ((cell == Cells::kCovered || cell == Cells::kMixed) && kept != nullptr && y < keptH && x < keptW) {
                        got = std::min(n, keptW - x);
                        copyPixels(px, kept + static_cast<size_t>(y) * keptStride + x, static_cast<size_t>(got), swap);
                    }
                    if (got < n) memset(px + got, 0, static_cast<size_t>(n - got) * 4);
                }
        s.shown = next, t->separated = true;
    }
    if (old != nullptr)
        for (Buffer& b : old->buffers) dropBuffer(&b);
}

// the part of a source rectangle that shows at `seen` where all of it shows at `at`, in the 1/256 of wp_viewport within it
common::FRect part(const common::FRect& c, const common::Rect& at, const common::Rect& seen) {
    const auto place = [](float from, float to, int32_t a, int32_t b, int32_t v) {
        return v == b ? to : std::floor((from + (to - from) * static_cast<float>(v - a) / static_cast<float>(b - a)) * 256) / 256;
    };
    common::FRect r{place(c.left, c.right, at.left, at.right, seen.left), place(c.top, c.bottom, at.top, at.bottom, seen.top),
                    place(c.left, c.right, at.left, at.right, seen.right), place(c.top, c.bottom, at.top, at.bottom, seen.bottom)};
    if (r.right - r.left < 1.0f / 256) r.left = std::max(c.left, r.right - 1.0f / 256), r.right = r.left + 1.0f / 256;
    if (r.bottom - r.top < 1.0f / 256) r.top = std::max(c.top, r.bottom - 1.0f / 256), r.bottom = r.top + 1.0f / 256;
    return r;
}

// a task's window as the last frame has it, in one commit of its toplevel (mu held; the window is configured): the
// toplevel's own surface is its base (a transparent pixel, or the shadow and band of a window that decorates itself), over it
// its planes and the target surface with the task's part of the client target while layers of the task are in it
// (subsurfaces, synchronised: their state applies with the toplevel's commit). The window lies in its surface at the margin
// of its shadow, its window geometry
void State::commit(Task* t) {
    if (t->layer != nullptr && !t->configured) return;   // (until its first configure)
    if (t->stale) return;
    // a buffer the compositor has not answered for: the window keeps its last frame whole until then
    t->waits = hangs || (t->client && last != nullptr && last->params != nullptr);
    for (auto& [id, p] : planes)
        if (p->task == t->id && !p->colour && p->current != nullptr && p->current->params != nullptr) t->waits = true;
    if (t->waits) return;
    if (t->resizing && (t->w != t->fromW || t->h != t->fromH)) {   // the broker's resize is answered: the next size, if any
        t->resizing = false;
        resize(t);
    }
    answer(t);
    const int32_t m = t->inset();
    const bool moved = m != t->margin;   // the window's place in its surface changed: every subsurface moves with it
    if (moved)
        ALOGI("hwc3-wayland: task %d: %s", t->id, m > 0 ? "decorates itself: a shadow and a resize band around it" : "no shadow");
    t->margin = m;
    if (moved) placeMeter(t);
    const bool within = t->sub == nullptr || t->cutW > 0 && t->cutH > 0;   // of an overlay: something of it is on the window
    std::vector<std::pair<int64_t, Plane*>> order;
    for (auto& [id, p] : planes)
        if (p->task == t->id && (p->colour || (p->current != nullptr && p->current->wl != nullptr))) order.emplace_back(id, p.get());
    std::stable_sort(order.begin(), order.end(), [](const auto& a, const auto& b) { return a.second->z < b.second->z; });
    for (auto& [id, p] : order) {
        if (p->surface == nullptr) {
            p->surface = wl_compositor_create_surface(compositor);
            p->sub = wl_subcompositor_get_subsurface(subcompositor, p->surface, t->surface);
            p->viewport = wp_viewporter_get_viewport(viewporter, p->surface);
            if (alphaModifier != nullptr) p->alphaSurface = wp_alpha_modifier_v1_get_surface(alphaModifier, p->surface);
            wl_region* none = wl_compositor_create_region(compositor);   // the pointer is on the toplevel's surface
            wl_surface_set_input_region(p->surface, none);
            wl_region_destroy(none);
            p->dirty = true;
        }
        if (!p->dirty && !moved) continue;
        // its place on the surface; of an overlay what lies within the cut
        common::Rect at{m + static_cast<int32_t>(std::lround((p->frame.left - t->x) / scale)), m + static_cast<int32_t>(std::lround((p->frame.top - t->y) / scale)), 0, 0};
        at.right = at.left + logical(p->frame.right - p->frame.left), at.bottom = at.top + logical(p->frame.bottom - p->frame.top);
        common::Rect seen = at;
        if (t->sub != nullptr) {
            seen = {std::max(at.left, t->cutX), std::max(at.top, t->cutY), std::min(at.right, t->cutX + t->cutW), std::min(at.bottom, t->cutY + t->cutH)};
            if (seen.left >= seen.right || seen.top >= seen.bottom) {
                wl_surface_attach(p->surface, nullptr, 0, 0);
                wl_surface_commit(p->surface);
                p->attached = nullptr, p->dirty = false;
                continue;
            }
        }
        if (p->colour) {
            if (p->pixel.wl == nullptr && !makePixel(&p->pixel)) continue;
            *p->pixel.at = p->argb;
            attach(p->surface, &p->sync, p->pixel);
            wl_surface_damage_buffer(p->surface, 0, 0, 1, 1);
            wp_viewport_set_source(p->viewport, wl_fixed_from_int(-1), wl_fixed_from_int(-1), wl_fixed_from_int(-1), wl_fixed_from_int(-1));
            wl_surface_set_buffer_transform(p->surface, WL_OUTPUT_TRANSFORM_NORMAL);
            if (p->alphaSurface != nullptr) wp_alpha_modifier_surface_v1_set_multiplier(p->alphaSurface, multiplier(1.0f));
            if (p->colorSurface != nullptr) wp_color_representation_surface_v1_destroy(p->colorSurface);   // RGB
            p->colorSurface = nullptr;
        } else {
            if (p->attached != p->current) {
                attach(p->surface, &p->sync, p->current);
                wl_surface_damage_buffer(p->surface, 0, 0, INT32_MAX, INT32_MAX);
                p->attached = p->current;
            }
            // the crop in the buffer as the transform turns it (the viewport's source is in the surface's coordinates)
            common::FRect c = transformedCrop(p->crop, p->transform, static_cast<float>(p->bufferWidth),
                                                    static_cast<float>(p->bufferHeight));
            wl_surface_set_buffer_transform(p->surface, static_cast<int32_t>(waylandTransform(p->transform)));
            if (t->sub != nullptr) c = part(c, at, seen);
            wp_viewport_set_source(p->viewport, wl_fixed_from_double(c.left), wl_fixed_from_double(c.top),
                                   wl_fixed_from_double(c.right - c.left), wl_fixed_from_double(c.bottom - c.top));
            // a YCbCr buffer's matrix and range (validateDisplay: one the compositor takes); an RGB buffer has none (unset)
            if (p->coefficients != 0) {
                if (p->colorSurface == nullptr) p->colorSurface = wp_color_representation_manager_v1_get_surface(colorReps, p->surface);
                wp_color_representation_surface_v1_set_coefficients_and_range(p->colorSurface, p->coefficients, p->range);
            } else if (p->colorSurface != nullptr) {
                wp_color_representation_surface_v1_destroy(p->colorSurface);
                p->colorSurface = nullptr;
            }
            if (p->alphaSurface != nullptr)   // the plane alpha, as SurfaceFlinger's blending applies it (validateDisplay)
                wp_alpha_modifier_surface_v1_set_multiplier(p->alphaSurface, multiplier(p->alpha));
        }
        wp_viewport_set_destination(p->viewport, seen.right - seen.left, seen.bottom - seen.top);
        wl_subsurface_set_position(p->sub, seen.left - t->cutX, seen.top - t->cutY);
        wl_surface_commit(p->surface);
        p->dirty = false;
    }
    std::vector<int64_t> ids;
    for (auto& [id, p] : order)
        if (p->surface != nullptr) ids.push_back(id);
    if (ids.size() != t->subsurfaces) {   // a layer of the task came or went (all of them stacked, more than one: content twice)
        std::string l;
        for (int64_t id : ids) l += " " + std::to_string(id);
        ALOGI("hwc3-wayland: task %d: %zu subsurfaces (layers%s)", t->id, ids.size(), l.c_str());
        t->subsurfaces = ids.size();
    }
    if (ids != t->order) {   // bottom to top over the base, each over the one before; the target surface over them all
        wl_surface* below = t->surface;
        for (auto& [id, p] : order) {
            if (p->surface == nullptr) continue;
            wl_subsurface_place_above(p->sub, below);
            below = p->surface;
        }
        wl_subsurface_place_above(t->targetSub, below);
        t->order = ids;
    }
    wl_surface* below = t->target;   // the overlays over all of it (theirs are applied with this window's commit)
    for (int32_t id : t->over) {
        Task* o = tasks[id].get();
        wl_subsurface_set_position(o->sub, m + o->overX + o->cutX, m + o->overY + o->cutY);
        wl_subsurface_place_above(o->sub, below);
        below = o->surface;
    }
    const bool separated = t->client && t->separated && t->sheets != nullptr;
    Buffer* target = separated ? &t->sheets->buffers[t->sheets->shown]
                     : t->client && last != nullptr && last->wl != nullptr ? last : nullptr;
    if (target != nullptr && t->sub != nullptr && within) {   // an overlay's: what lies within the cut
        const common::FRect whole{separated ? 0.0f : static_cast<float>(t->x), separated ? 0.0f : static_cast<float>(t->y),
                                  static_cast<float>(t->w + (separated ? 0 : t->x)), static_cast<float>(t->h + (separated ? 0 : t->y))};
        const common::FRect c = part(whole, {0, 0, logical(t->w), logical(t->h)}, {t->cutX, t->cutY, t->cutX + t->cutW, t->cutY + t->cutH});
        attach(t->target, &t->targetSync, target);
        wp_viewport_set_source(t->targetViewport, wl_fixed_from_double(c.left), wl_fixed_from_double(c.top),
                               wl_fixed_from_double(c.right - c.left), wl_fixed_from_double(c.bottom - c.top));
        if (!separated) t->targetX = t->x, t->targetY = t->y, t->targetW = t->w, t->targetH = t->h;
        wp_viewport_set_destination(t->targetViewport, t->cutW, t->cutH);
        wl_surface_damage_buffer(t->target, 0, 0, INT32_MAX, INT32_MAX);
    } else if (target != nullptr && within) {
        attach(t->target, &t->targetSync, target);
        wp_viewport_set_source(t->targetViewport, wl_fixed_from_int(separated ? 0 : t->x), wl_fixed_from_int(separated ? 0 : t->y),
                               wl_fixed_from_int(t->w), wl_fixed_from_int(t->h));
        if (!separated) t->targetX = t->x, t->targetY = t->y, t->targetW = t->w, t->targetH = t->h;
        wp_viewport_set_destination(t->targetViewport, logical(t->w), logical(t->h));
        wl_surface_damage_buffer(t->target, 0, 0, INT32_MAX, INT32_MAX);
    } else {
        wl_surface_attach(t->target, nullptr, 0, 0);   // hidden
    }
    wl_subsurface_set_position(t->targetSub, m, m);
    wl_surface_commit(t->target);
    // the base (a transparent pixel as large as the surface); its commit carries the window's presentation feedback
    // (presentDisplay): it is damaged with every commit. A window that decorates itself has its shadow's pieces below it
    if (t->sub != nullptr) {
        wl_surface_attach(t->surface, within ? clear.wl : nullptr, 0, 0);
        if (within) wp_viewport_set_destination(t->viewport, t->cutW, t->cutH);
        wl_surface_damage_buffer(t->surface, 0, 0, INT32_MAX, INT32_MAX);
    } else if (m > 0) {
        placeShadow(t, m);
        wl_surface_attach(t->surface, clear.wl, 0, 0);
        wp_viewport_set_source(t->viewport, wl_fixed_from_int(-1), wl_fixed_from_int(-1), wl_fixed_from_int(-1), wl_fixed_from_int(-1));
        wp_viewport_set_destination(t->viewport, logical(t->w) + 2 * m, logical(t->h) + 2 * m);
        wl_surface_damage_buffer(t->surface, 0, 0, INT32_MAX, INT32_MAX);
        wl_region* in = wl_compositor_create_region(compositor);   // the window and the band around it
        wl_region_add(in, m - kBand, m - kBand, logical(t->w) + 2 * kBand, logical(t->h) + 2 * kBand);
        wl_surface_set_input_region(t->surface, in);
        wl_region_destroy(in);
    } else {
        // a system dialog's window that changes its size moves by its move on the display (the attach's offset), so its
        // pixels stay while its caption grows it at the top; a move alone is the desktop's to make
        int32_t dx = 0, dy = 0;
        if (t->system() && t->shown && t->toplevel != nullptr && (t->w != t->committedW || t->h != t->committedH)) {
            dx = static_cast<int32_t>(std::lround(t->x / scale) - std::lround(t->placedX / scale));
            dy = static_cast<int32_t>(std::lround(t->y / scale) - std::lround(t->placedY / scale));
            if (dx != 0 || dy != 0) ALOGI("hwc3-wayland: task %d: moved by %d,%d on the desktop, as on the display", t->id, dx, dy);
        }
        t->placedX = t->x, t->placedY = t->y, t->committedW = t->w, t->committedH = t->h;
        wl_surface_attach(t->surface, clear.wl, dx, dy);
        wp_viewport_set_source(t->viewport, wl_fixed_from_int(-1), wl_fixed_from_int(-1), wl_fixed_from_int(-1), wl_fixed_from_int(-1));
        wp_viewport_set_destination(t->viewport, logical(t->w), logical(t->h));
        wl_surface_damage_buffer(t->surface, 0, 0, INT32_MAX, INT32_MAX);
        if (moved) wl_surface_set_input_region(t->surface, nullptr);   // all of it
        dropShadow(t);   // no shadow while maximized, fullscreen, tiled or decorated by the compositor
    }
    if (t->xsurface != nullptr) xdg_surface_set_window_geometry(t->xsurface, m, m, logical(t->w), logical(t->h));
    if (t->layer != nullptr) {   // Android's place on the display and its size: the layer's margins and size
        const int32_t lx = static_cast<int32_t>(std::lround(t->x / scale)), ly = static_cast<int32_t>(std::lround(t->y / scale));
        if (lx != t->layerX || ly != t->layerY || logical(t->w) != t->layerW || logical(t->h) != t->layerH) {
            t->layerX = lx, t->layerY = ly, t->layerW = logical(t->w), t->layerH = logical(t->h);
            zwlr_layer_surface_v1_set_margin(t->layer, ly, 0, 0, lx);
            zwlr_layer_surface_v1_set_size(t->layer, static_cast<uint32_t>(t->layerW), static_cast<uint32_t>(t->layerH));
        }
    }
    wl_surface_commit(t->surface);
    t->dirty = false;
    keepSize(t);
    if (t->shown) return;
    t->shown = true;
    attachDialogsOf(t->id);
    ALOGI("hwc3-wayland: task %d: first frame %.1f ms after its first layers", t->id,
          static_cast<double>(nowNs() - t->seenAt) / 1e6);
    if (t->system()) return;   // the broker knows no such task
    tell("shown %d", t->id);
    // a new window the compositor did not activate (yet): Android's focus, which its start moved there, goes back to
    // the active window; the compositor's activation of it (configure, "focus") moves it again
    if (!t->activated) refuse(t->id);
}

}  // namespace aidl::android::hardware::graphics::composer3::impl

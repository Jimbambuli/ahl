#include "WaylandFrameComposer.h"

#include "WaylandState.h"

#include <android-base/properties.h>
#include <inttypes.h>
#include <linux/dma-buf.h>
#include <sync/sync.h>
#include <sys/ioctl.h>
#include <unistd.h>

#include <chrono>
#include <cstdlib>
#include <thread>
#include <utility>

#ifndef DMA_BUF_IOCTL_EXPORT_SYNC_FILE   // Linux 6.0 uapi, if the headers are older
struct dma_buf_export_sync_file {
    __u32 flags;
    __s32 fd;
};
#define DMA_BUF_IOCTL_EXPORT_SYNC_FILE _IOWR(DMA_BUF_BASE, 2, struct dma_buf_export_sync_file)
#endif

namespace aidl::android::hardware::graphics::composer3::impl {

// The display's dpi is its density (set before the composer starts), as AOSP has it for a display of unknown size
// (DisplayDeviceInfo.setAssumedDensityForExternalDisplay): the one display is on outputs of any size
int32_t displayDpi() {
    static const int32_t dpi = ::android::base::GetIntProperty<int32_t>("ro.sf.lcd_density", kNoOpDpi, 1);
    return dpi;
}

namespace {

constexpr uint32_t kNoOpHz = 30;
constexpr int64_t kReconnectNs = 500000000, kReconnectMostNs = 10000000000, kReconnectQuietNs = 60000000000;   // WaylandFrameComposer::run
constexpr size_t kPlanesMost = 16;   // a window's layers the desktop composes, as a display's hardware has few planes: SurfaceFlinger the others
constexpr int64_t kFeedbackNs = 1000000000;   // a presentation feedback not answered in it: another is asked for

// the logical size and the refresh period (ns, 0: unknown) of the desktop's output (init), for the display finder
std::atomic<int32_t> gOutputWidth{0}, gOutputHeight{0};
std::atomic<int64_t> gOutputPeriod{0};

}  // namespace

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
            next->displayPeriod = old->displayPeriod, next->outputPeriod = old->outputPeriod, next->times = old->times;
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

// the display's configs at a vsync period: as large as the output, and with the sides swapped, for the output turned. The first
// is the one of w x h; no two calls give the same ids, so SurfaceFlinger never takes a config for one it had
std::vector<DisplayConfig> displayConfigs(int32_t w, int32_t h, int64_t period) {
    static std::atomic<int32_t> next{0};
    const int32_t id = next.fetch_add(2);
    std::vector<DisplayConfig> configs = {DisplayConfig(id, w, h, displayDpi(), displayDpi(), static_cast<int32_t>(period))};
    if (w != h) configs.emplace_back(id + 1, h, w, displayDpi(), displayDpi(), static_cast<int32_t>(period));
    DisplayConfig::addConfigGroups(&configs);
    return configs;
}

HWC3::Error findWaylandDisplays(std::vector<DisplayMultiConfigs>* outDisplays) {
    const int32_t w = gOutputWidth > 0 ? gOutputWidth.load() : kNoOpWidth, h = gOutputHeight > 0 ? gOutputHeight.load() : kNoOpHeight;
    // the vsync period of the output's mode; without a desktop (or a rate of its output) the no-op display's
    const int64_t period = gOutputPeriod > 0 ? gOutputPeriod.load() : HertzToPeriodNanos(kNoOpHz);
    std::vector<DisplayConfig> configs = displayConfigs(w, h, period);
    outDisplays->push_back(DisplayMultiConfigs{.displayId = 0, .activeConfigId = configs.front().getId(), .configs = std::move(configs)});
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
    mState->displayPeriod = period, mState->outputPeriod = period;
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
    mState->askedPixels = {};
    if (mState->outputPixels.first > 0 && mState->outputPixels != std::pair(w, h)) mState->askDisplay();   // the output turned meanwhile
    for (auto& [id, t] : mState->tasks) mState->resize(t.get());   // the sizes that waited for it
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
        t->paced++;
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
    const int32_t times = s.timesNow(nowNs());
    if (s.newPeriod == 0 && times == s.times) return HWC3::Error::None;
    // the display at the desktop's rate, as a device's display that is connected with other modes (here SurfaceFlinger holds the display)
    if (s.newPeriod != 0) s.outputPeriod = std::exchange(s.newPeriod, 0);
    const int64_t period = s.outputPeriod / times;
    const auto configs = displayConfigs(s.displayWidth, s.displayHeight, period);
    ALOGI("hwc3-wayland: the display's vsync period %d -> %" PRId64 " ns: %d in one of the active window's output", s.displayPeriod, period, times);
    s.displayPeriod = static_cast<int32_t>(period), s.times = times;
    s.tellRate();
    l.unlock();   // (onActiveConfigChange takes it)
    return display->setConfigs(configs, configs.front().getId());
}

}  // namespace aidl::android::hardware::graphics::composer3::impl

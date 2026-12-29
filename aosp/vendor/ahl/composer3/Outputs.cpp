// The desktop's outputs: their size, scale and rate.
#include "WaylandState.h"

namespace aidl::android::hardware::graphics::composer3::impl {

namespace {

// ---- outputs: the first one's current mode and scale give the display's size and its first refresh rate; every one's
// rate is the vsync period of a window on it when the compositor's feedback has none

void outputGeometry(void*, wl_output*, int32_t, int32_t, int32_t, int32_t, int32_t, const char*, const char*, int32_t) {}
void outputMode(void* data, wl_output*, uint32_t flags, int32_t width, int32_t height, int32_t mhz) {
    auto* o = static_cast<State::Output*>(data);
    if (flags & WL_OUTPUT_MODE_CURRENT) o->width = width, o->height = height, o->mhz = std::max(mhz, 0);
}
void outputDone(void* data, wl_output*) {
    auto* o = static_cast<State::Output*>(data);
    if (o->st->xdgOutputs == nullptr) o->st->outputDone(o);   // (with xdg-output: its done, after its logical size)
}
void outputScale(void* data, wl_output*, int32_t factor) { static_cast<State::Output*>(data)->scale = std::max(factor, 1); }

}  // namespace

const wl_output_listener kOutput = {outputGeometry, outputMode, outputDone, outputScale};

namespace {

void xdgOutputPosition(void*, zxdg_output_v1*, int32_t, int32_t) {}
void xdgOutputLogicalSize(void* data, zxdg_output_v1*, int32_t width, int32_t height) {
    auto* o = static_cast<State::Output*>(data);
    o->logicalWidth = width, o->logicalHeight = height;
}
void xdgOutputDone(void* data, zxdg_output_v1*) {
    auto* o = static_cast<State::Output*>(data);
    o->st->outputDone(o);
}
void xdgOutputName(void* data, zxdg_output_v1*, const char* name) {
    auto* o = static_cast<State::Output*>(data);
    o->st->outputNamed(o, name);
}
void xdgOutputDescription(void*, zxdg_output_v1*, const char*) {}

}  // namespace

const zxdg_output_v1_listener kXdgOutput = {xdgOutputPosition, xdgOutputLogicalSize, xdgOutputDone, xdgOutputName,
                                            xdgOutputDescription};

// "display W H": the display is to take the first output's size (mu held). One turn at a time, the next once the display has this
// one's size (onActiveConfigChange): SurfaceFlinger (synced_resolution_switch) keeps the mode it waits for when the active one is
// asked for meanwhile, tells DisplayManager of no later change to it, and the display would turn no more
void State::askDisplay() {
    if (outputPixels != std::pair(displayWidth, displayHeight)) askedPixels = outputPixels, turnedAt = nowNs();
    tell("display %d %d", outputPixels.first, outputPixels.second);
}

// The first output told its state anew (done; the event thread): a new scale of it is the desktop's (init found the first),
// the display keeps its pixels. The density follows ("scale"); each window keeps its logical size: its task is resized to
// the pixels of that size at the new scale (resize, as the desktop's configure would ask), a system dialog's keeps Android's
// size (its minimal and maximal size anew). A turned output turns the display: the broker chooses the display's mode of that
// size ("display"). Other pixels of the output are not followed: the display keeps the size init found. Its rate is
// (Presentation.cpp)
void State::outputDone(Output* o) {
    std::scoped_lock l(mu);
    if (display != nullptr && std::any_of(tasks.begin(), tasks.end(), [](const auto& t) { return t.second->surface == nullptr; }))
        display->refresh();   // a window waits for an output (layout), also when nothing draws
    if (!outputsKnown || outputs.empty() || outputs.front().get() != o || o->width <= 0) return;
    if (std::minmax(o->width, o->height) != std::minmax(displayWidth, displayHeight)) {
        ALOGW("hwc3-wayland: the first output's mode is %dx%d now, the display keeps %dx%d", o->width, o->height, displayWidth,
              displayHeight);
    } else if (o->pixels() != outputPixels) {
        outputPixels = o->pixels();
        ALOGI("hwc3-wayland: the first output is %dx%d now: the display turns", outputPixels.first, outputPixels.second);
        if (askedPixels.first == 0) askDisplay();
    }
    const double now = o->desktopScale();
    if (std::fabs(now - scale) < 1e-3) return;
    const double before = scale;
    ALOGI("hwc3-wayland: the desktop's scale %.3f -> %.3f (logical %dx%d): the density follows, the windows keep their size",
          before, now, o->logicalWidth, o->logicalHeight);
    scale = now;
    tell("scale %ld", std::lround(scale * 120));
    for (auto& [id, t] : tasks) {
        if (t->surface == nullptr) continue;
        t->dirty = true;
        for (auto& [layer, p] : planes)
            if (p->task == id) p->dirty = true;
        if (t->overlay) {   // its place and size anew (placeOverlays)
        } else if (t->system()) {
            xdg_toplevel_set_min_size(t->toplevel, logical(t->w), logical(t->h));
            xdg_toplevel_set_max_size(t->toplevel, logical(t->w), logical(t->h));
        } else if (t->toplevel != nullptr && !t->maximized && !t->fullscreen && !t->tiled) {   // (the desktop's configure sizes those, Android a layer)
            t->askedW = std::max(1, static_cast<int32_t>(std::lround(t->w / before)));
            t->askedH = std::max(1, static_cast<int32_t>(std::lround(t->h / before)));
            resize(t.get());
        }
        if (t->shown && t->configureSerial == 0) commit(t.get());   // the window at its new logical size now
    }
}

void State::outputNamed(Output* o, const char* name) {
    std::scoped_lock l(mu);
    o->name = name;
    if (!outputsKnown || o->name != firstOutput) return;
    auto it = std::find_if(outputs.begin(), outputs.end(), [&](const auto& q) { return q.get() == o; });
    std::rotate(outputs.begin(), it, it + 1);
}

// An output was unplugged or switched off: the next one is the first then. Without any the last scale stays
void State::outputGone(uint32_t global) {
    Output* next = nullptr;
    {
        std::scoped_lock l(mu);
        auto it = std::find_if(outputs.begin(), outputs.end(), [&](const auto& q) { return q->global == global; });
        if (it == outputs.end()) return;
        if (feedbackOutput == it->get()) feedbackOutput = nullptr;
        if ((*it)->xdg != nullptr) zxdg_output_v1_destroy((*it)->xdg);
        wl_output_destroy((*it)->wl);
        const bool first = it == outputs.begin();
        outputs.erase(it);
        if (first && !outputs.empty()) next = outputs.front().get();
    }
    if (next != nullptr) outputDone(next);
}

}  // namespace aidl::android::hardware::graphics::composer3::impl

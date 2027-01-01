// Description: a window's buffer stays with the desktop until newer frames were shown
//  NVIDIA's driver gives memory to another allocation while others still use it
//  (nvidia-exported-memory-twice.diff, which keeps the memory while anyone has
//  its dma-buf open). With KWin that is not enough: on wl_buffer.destroy it
//  destroys its EGLImage of the buffer, released as it is, and the card falls
//  out of use (Xid 31). Its dma-buf kept open beyond that does not help, the
//  wl_buffer kept does. So the composer destroys a wl_buffer it has dropped
//  only once the window has shown three newer frames (without wp_presentation:
//  the desktop has painted them) and 200 ms are over, or after a longer time, as
//  a window that is hidden or gone shows none.
//  Measured with 3DMark's Solar Bay, 580.196.11 and KWin 5.27 at 60 Hz: two frames
//  alone lost the card in 3 of 3 runs; 3, 4 and 8 in none of 8, two and 100 ms in
//  none of 2, 60 ms alone in none of 2, 40 ms alone in the only one. So it may be
//  the time that counts, and three frames are short on a fast display: both, and
//  200 ms as a reserve that is chosen. Not measured: three frames with 200 ms,
//  KWin 6 with this driver, other rates.
//  Only with NVIDIA's driver. Not covered: the composer's end, and more than
//  512 MB at once.
// Author: Jimbambuli <30672094+Jimbambuli@users.noreply.github.com>
// Bug: none known
// Applied-Upstream: not fixed
// Affects: NVIDIA's own driver, seen with 580.196.11 and KWin 5.27
// Test: none of its own; a benchmark of a minute on a desktop, with such a driver

#include <stdlib.h>
#include <string.h>

#include "WaylandState.h"

namespace aidl::android::hardware::graphics::composer3::impl {

namespace {

constexpr int32_t kFrames = 3;
constexpr int64_t kLeastNs = 200000000;
constexpr int64_t kUnshownNs = 5000000000;   // so long without these (an app that loads shows one a second)
constexpr size_t kBytesMost = 512 << 20;   // a window that is resized has new ones with each size

struct Held {
    uint64_t id;
    wl_buffer* wl;
    size_t bytes;
    int64_t since = nowNs();
    int64_t until = since + kUnshownNs;
    size_t surfaces = 0;   // that have not shown their newer frames yet
};
struct All {
    std::vector<Held> held;   // the newest last
    uint64_t last = 0;
    size_t bytes = 0;
};
struct Wait {   // for the next frames of a surface
    State* st;
    uint64_t id;
    int64_t layer;
    int32_t task;
    int32_t frames = kFrames;
};

All* all(State* st) { return static_cast<All*>(st->heldBuffers.get()); }

std::vector<Held>::iterator letGo(All* a, std::vector<Held>::iterator h) {
    wl_buffer_destroy(h->wl);
    a->bytes -= h->bytes;
    return a->held.erase(h);
}

bool waitFor(const Wait& w);
void done(void* data, bool shown) {
    const std::unique_ptr<Wait> w(static_cast<Wait*>(data));
    std::scoped_lock l(w->st->mu);
    All* a = all(w->st);
    const auto h = std::find_if(a->held.begin(), a->held.end(), [&w](const Held& e) { return e.id == w->id; });
    if (h == a->held.end()) return;
    if (!shown || --w->frames > 0) {
        waitFor(*w);
    } else if (--h->surfaces == 0) {
        h->until = std::min(h->until, h->since + kLeastNs);
    }
}
void syncOutput(void*, struct wp_presentation_feedback*, wl_output*) {}
// (a buffer that an output shows itself is in no texture: the one before it still may be)
void presented(void* data, struct wp_presentation_feedback* f, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t flags) {
    wp_presentation_feedback_destroy(f);
    done(data, (flags & WP_PRESENTATION_FEEDBACK_KIND_ZERO_COPY) == 0);
}
// a newer frame took its place before it was shown: nothing was painted
void discarded(void* data, struct wp_presentation_feedback* f) {
    wp_presentation_feedback_destroy(f);
    done(data, false);
}
const wp_presentation_feedback_listener kShown = {syncOutput, presented, discarded};
// (of a desktop without wp_presentation, as KWin 5: it has painted a frame)
void painted(void* data, wl_callback* callback, uint32_t) {
    wl_callback_destroy(callback);
    done(data, true);
}
const wl_callback_listener kPainted = {painted};

// asks with the surface's next commit: the layer's own surface, else its window's, which is painted with all below it
bool waitFor(const Wait& w) {
    State* st = w.st;
    const auto t = st->tasks.find(w.task);
    if (st->hangs || t == st->tasks.end()) return false;
    const auto p = st->planes.find(w.layer);
    wl_surface* surface = p != st->planes.end() && p->second->surface != nullptr ? p->second->surface : t->second->surface;
    if (surface == nullptr) return false;
    if (st->presentation != nullptr) {
        wp_presentation_feedback_add_listener(wp_presentation_feedback(st->presentation, surface), &kShown, new Wait(w));
    } else {
        wl_callback_add_listener(wl_surface_frame(surface), &kPainted, new Wait(w));
    }
    return true;
}

}  // namespace

bool quirkKeepBuffer(State* st, State::Buffer* b) {
    static const bool nvidia = getenv("AHL_NVIDIA_DRIVER") != nullptr;
    if (!nvidia || !b->gpu) return false;
    if (st->heldBuffers == nullptr) st->heldBuffers = std::make_shared<All>();
    All* a = all(st);
    Held h{.id = ++a->last, .wl = b->wl, .bytes = size_t{b->key.strides[0]} * b->key.height};
    const auto p = st->planes.find(b->layer);
    for (const auto& [id, t] : st->tasks) {   // the client target is of every window
        if (b->layer >= 0 && (p == st->planes.end() || p->second->task != id)) continue;
        h.surfaces += waitFor({st, h.id, b->layer, id});
    }
    a->bytes += h.bytes;
    a->held.push_back(h);
    while (a->bytes > kBytesMost) letGo(a, a->held.begin());
    return true;
}

// (the connection has a round with every answer of the desktop, and every 100 ms at least)
void quirkKeptBuffers(State* st) {
    All* a = all(st);
    if (a == nullptr) return;
    for (auto h = a->held.begin(); h != a->held.end();) h = h->until <= nowNs() ? letGo(a, h) : h + 1;
}

}  // namespace aidl::android::hardware::graphics::composer3::impl

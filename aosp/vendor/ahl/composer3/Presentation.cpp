// When frames were shown (wp_presentation), and the display's vsyncs from it.
#include "WaylandState.h"

#include <android-base/properties.h>
#include <inttypes.h>

namespace aidl::android::hardware::graphics::composer3::impl {

namespace {

// ---- presentation: the display's vsyncs on the grid of the output the window is shown on, and its rate

constexpr int64_t kRateStandsNs = 300000000;
constexpr int64_t kPacedNs = 500000000;   // a window's frames are counted over it
constexpr int64_t kLivelyFps = 20, kStillFps = 5;   // from so many on it draws all the time, below so few no longer

}  // namespace

int64_t periodOfMhz(int32_t mhz) { return mhz > 0 ? 1000000000000LL / mhz : 0; }

namespace {

void presentationClockId(void* data, wp_presentation*, uint32_t clock) {
    static_cast<State*>(data)->presentationClock = clock;
}

}  // namespace

const wp_presentation_listener kPresentation = {presentationClockId};

namespace {

void feedbackSyncOutput(void* data, struct wp_presentation_feedback*, wl_output* output) {
    auto* st = static_cast<State*>(data);
    st->feedbackOutput = output ? static_cast<State::Output*>(wl_output_get_user_data(output)) : nullptr;
}
void feedbackPresented(void* data, struct wp_presentation_feedback* f, uint32_t secHi, uint32_t secLo, uint32_t nsec,
                       uint32_t refresh, uint32_t seqHi, uint32_t seqLo, uint32_t flags) {
    auto* st = static_cast<State*>(data);
    wp_presentation_feedback_destroy(f);
    int64_t shownAt = static_cast<int64_t>((static_cast<uint64_t>(secHi) << 32) | secLo) * 1000000000 + nsec;
    if (st->presentationClock != CLOCK_MONOTONIC) {   // the compositor's clock, mapped to Android's (CLOCK_MONOTONIC)
        timespec c;
        if (clock_gettime(static_cast<clockid_t>(st->presentationClock), &c) != 0) {
            std::scoped_lock l(st->mu);
            if (st->feedback == f) st->feedback = nullptr;
            return;
        }
        shownAt += nowNs() - (static_cast<int64_t>(c.tv_sec) * 1000000000 + c.tv_nsec);
    }
    const uint64_t seq = (static_cast<uint64_t>(seqHi) << 32) | seqLo;
    // the period: the compositor's refresh of the output; without one (0: unknown or variable), that output's mode
    const int64_t period = refresh > 0 ? refresh : st->feedbackOutput ? periodOfMhz(st->feedbackOutput->mhz) : 0;
    std::scoped_lock l(st->mu);
    if (st->feedback == f) st->feedback = nullptr;
    st->grid.presented++;
    if (st->grid.lastPresented != 0 && seq > st->grid.lastSeq && shownAt > st->grid.lastPresented)
        st->grid.measured = (shownAt - st->grid.lastPresented) / static_cast<int64_t>(seq - st->grid.lastSeq);
    st->grid.lastPresented = shownAt, st->grid.lastSeq = seq;
    const int64_t displayPeriod = st->outputPeriod;
    if (period <= 0 || st->display == nullptr || displayPeriod <= 0) return;
    if (std::llabs(period - displayPeriod) > displayPeriod / 200) {
        // another rate than the display's mode: the window is on another output, or the output's mode changed. A window moved
        // across two outputs is on either for a moment: the display follows (presentDisplay) once the rate stands
        if (std::llabs(period - st->grid.offRate) > period / 200) st->grid.offRate = period, st->grid.offSince = shownAt;
        if (shownAt - st->grid.offSince >= kRateStandsNs && st->newPeriod != period) {
            st->newPeriod = period;
            st->display->refresh();
        }
        return;
    }
    st->grid.offRate = 0;
    // the grid: snapped to a presentation that is off by more than a quarter period, else moved an eighth of the way
    // (the times of one output are on its grid; a single late one does not move it)
    const int64_t off = st->grid.phase == 0 ? period : (shownAt - st->grid.phase) % period;
    const int64_t error = off > period / 2 ? off - period : off < -period / 2 ? off + period : off;
    if (st->grid.phase == 0 || std::llabs(error) > period / 4) {
        st->grid.phase = shownAt;
    } else {
        st->grid.phase = shownAt - error + error / 8;
    }
    if (st->display->setVsyncTimeline(st->grid.phase, period / st->times) == HWC3::Error::None) st->grid.anchored++;
    if (st->grid.anchored == 1)
        ALOGI("hwc3-wayland: vsync from the desktop: presentation clock %u, refresh %u ns (output mode %d mHz), flags 0x%x:"
              " the display's vsyncs every %" PRId64 " ns on the output's grid",
              st->presentationClock, refresh, st->feedbackOutput ? st->feedbackOutput->mhz : 0, flags, period);
    if (st->grid.presented % 120 == 1) {   // with the output's mean period since the last line: the desktop's pace (tests: under load)
        const uint64_t over = st->grid.meanFrom != 0 && seq > st->grid.meanSeq ? seq - st->grid.meanSeq : 0;   // 0: none since (another output)
        const int64_t mean = over > 0 ? (shownAt - st->grid.meanFrom) / static_cast<int64_t>(over) : 0;
        ALOGI("hwc3-wayland: vsync: presented %" PRIu64 " (discarded %" PRIu64 "), anchored %" PRIu64 ", period %" PRId64
              " ns, measured %" PRId64 " ns, phase error %" PRId64 " ns, mean %" PRId64 " ns over %" PRIu64,
              st->grid.presented, st->grid.discarded, st->grid.anchored, period, st->grid.measured, error, mean, over);
        st->grid.meanFrom = shownAt, st->grid.meanSeq = seq;
    }
}
void feedbackDiscarded(void* data, struct wp_presentation_feedback* f) {
    auto* st = static_cast<State*>(data);
    wp_presentation_feedback_destroy(f);
    std::scoped_lock l(st->mu);
    if (st->feedback == f) st->feedback = nullptr;
    st->grid.discarded++;
}

}  // namespace

const wp_presentation_feedback_listener kFeedback = {feedbackSyncOutput, feedbackPresented, feedbackDiscarded};

namespace {

void frameSyncOutput(void*, struct wp_presentation_feedback*, wl_output*) {}
void framePresented(void* data, struct wp_presentation_feedback* f, uint32_t secHi, uint32_t secLo, uint32_t nsec,
                    uint32_t, uint32_t, uint32_t, uint32_t) {
    std::unique_ptr<FrameFeedback> fb(static_cast<FrameFeedback*>(data));
    wp_presentation_feedback_destroy(f);
    int64_t shownAt = static_cast<int64_t>((static_cast<uint64_t>(secHi) << 32) | secLo) * 1000000000 + nsec;
    if (fb->st->presentationClock != CLOCK_MONOTONIC) {
        timespec c;
        if (clock_gettime(static_cast<clockid_t>(fb->st->presentationClock), &c) != 0) return;
        shownAt += nowNs() - (static_cast<int64_t>(c.tv_sec) * 1000000000 + c.tv_nsec);
    }
    fb->st->frameShown(fb->task, shownAt, fb->input);
}
void frameDiscarded(void* data, struct wp_presentation_feedback* f) {
    std::unique_ptr<FrameFeedback> fb(static_cast<FrameFeedback*>(data));
    wp_presentation_feedback_destroy(f);
    fb->st->frameShown(fb->task, -1, 0);
}

}  // namespace

const wp_presentation_feedback_listener kFrameFeedback = {frameSyncOutput, framePresented, frameDiscarded};

// (mu held) how many vsyncs the display has in one of the output: more than one only while the active window's app wants it and
// draws all the time, as each costs SurfaceFlinger and the broker work
int32_t State::timesNow(int64_t now) {
    auto it = tasks.find(activeTask);
    if (it == tasks.end() || fast.count(activeTask) == 0 || it->second->covered()) return 1;
    Task* t = it->second.get();
    if (const int64_t span = now - t->pacedAt; span >= kPacedNs) {
        const int64_t fps = int64_t{t->paced} * 1000000000 / span;
        t->lively = fps >= (t->lively ? kStillFps : kLivelyFps);
        t->pacedAt = now, t->paced = 0;
    }
    static const int64_t enough = ::android::base::GetIntProperty("ro.vendor.ahl.vsync_fast_hz", 0);
    // so many that the display has at least that rate (59.99 Hz: as 60); a desktop that has it already gains nothing
    return t->lively ? static_cast<int32_t>(std::max<int64_t>(1, (enough * outputPeriod + 990000000) / 1000000000)) : 1;
}

// the desktop's rate and how many vsyncs of the display are in one of it, for the apps' limits (ahl.GameModes)
void State::tellRate() { tell("rate %" PRId64 " %d", outputPeriod, times); }

// (the event thread) told in batches: at most every 250 ms or 40 frames
void State::frameShown(int32_t task, int64_t shownAt, int64_t input) {
    std::string line;
    {
        std::scoped_lock l(mu);
        auto it = tasks.find(task);
        if (it == tasks.end() || !it->second->framesWatched) return;
        Task* t = it->second.get();
        if (shownAt < 0) {
            t->framesDiscarded++;
        } else {
            t->framesShown += " " + std::to_string(shownAt / 1000);
            if (input > 0 && shownAt > input) t->framesLatency += " " + std::to_string((shownAt - input) / 1000);
        }
        if (++t->framesCount < 40 && nowNs() - t->framesToldAt < 250000000) return;
        line = "frames " + std::to_string(task) + " " + std::to_string(t->framesDiscarded) + t->framesShown +
               (t->framesLatency.empty() ? "" : " |" + t->framesLatency);
        t->framesShown.clear(), t->framesLatency.clear();
        t->framesCount = 0, t->framesDiscarded = 0, t->framesToldAt = nowNs();
    }
    tellRaw(line);
}

}  // namespace aidl::android::hardware::graphics::composer3::impl

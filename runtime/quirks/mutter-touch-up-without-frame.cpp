// Description: a finger that Mutter lifts is lifted at once
//  Mutter sends wl_touch.up without the frame that ends every group of touch
//  events (meta-wayland-touch.c takes the point away before it looks for the
//  surfaces of the frame): the app saw the finger up only with the next event.
//  The events of one round of the connection are one report.
// Author: Jimbambuli <30672094+Jimbambuli@users.noreply.github.com>
// Bug: none known
// Applied-Upstream: not fixed (Mutter 51.2 and main, December 2026)
// Affects: GNOME, Mutter
// Test: tests/smoke/parts/touchmutter.part

#include "WaylandState.h"

namespace aidl::android::hardware::graphics::composer3::impl {

void quirkTouchRound(State* st) {
    if (st->touchReport) touchFrame(st, st->touch);
}

}  // namespace aidl::android::hardware::graphics::composer3::impl

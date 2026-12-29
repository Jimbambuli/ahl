// The overlay of measured values in an app's window (the broker draws it, ahl.Meter): a subsurface over all of it, which takes no input.
#include "WaylandState.h"

#include <sys/stat.h>

namespace aidl::android::hardware::graphics::composer3::impl {

namespace {

constexpr int32_t kMeterPlace = 12;   // from the window's corner (logical)

// each picture is a buffer of its own: it goes once the compositor has read it
void meterRelease(void*, wl_buffer* buffer) { wl_buffer_destroy(buffer); }
const wl_buffer_listener kMeterBuffer = {meterRelease};

}  // namespace

// "meter ID W H Y" with a memfd of W x H premultiplied ARGB8888 pixels, Y logical pixels below the window's top (its bar); "meter ID off".
// It is desynchronised: a new picture needs no frame of the app
void State::meterLine(int32_t id, int32_t w, int32_t h, int32_t y, const ::android::base::unique_fd& fd) {
    std::scoped_lock l(mu);
    auto it = tasks.find(id);
    if (it == tasks.end()) return;
    Task* t = it->second.get();
    if (w == 0) {
        dropMeter(t);
        return;
    }
    struct stat sb;
    if (w < 0 || h <= 0 || w > 4096 || h > 4096 || fstat(fd.get(), &sb) != 0 || sb.st_size < int64_t{w} * h * 4) {
        ALOGE("hwc3-wayland: task %d: an overlay of %dx%d without its pixels", id, w, h);
        return;
    }
    if (t->surface == nullptr || !t->configured || hangs) return;
    Meter& m = t->meter;
    const bool fresh = m.surface == nullptr;
    if (fresh) {
        m.surface = wl_compositor_create_surface(compositor);
        m.sub = wl_subcompositor_get_subsurface(subcompositor, m.surface, t->surface);
        m.viewport = wp_viewporter_get_viewport(viewporter, m.surface);
        wl_subsurface_set_desync(m.sub);
        wl_region* none = wl_compositor_create_region(compositor);
        wl_surface_set_input_region(m.surface, none);
        wl_region_destroy(none);
    }
    wl_shm_pool* pool = wl_shm_create_pool(shm, fd.get(), w * h * 4);
    wl_buffer* buffer = wl_shm_pool_create_buffer(pool, 0, w, h, w * 4, WL_SHM_FORMAT_ARGB8888);
    wl_shm_pool_destroy(pool);
    wl_buffer_add_listener(buffer, &kMeterBuffer, nullptr);
    wl_surface_attach(m.surface, buffer, 0, 0);
    wl_surface_damage_buffer(m.surface, 0, 0, w, h);
    wp_viewport_set_destination(m.viewport, logical(w), logical(h));
    wl_surface_commit(m.surface);
    if (fresh || y != m.y) {   // (its place is the window's state)
        m.y = y;
        placeMeter(t);
        wl_surface_commit(t->surface);
    }
    if (fresh) ALOGI("hwc3-wayland: task %d: overlay %dx%d", id, w, h);
}

void State::placeMeter(Task* t) {
    if (t->meter.surface != nullptr) wl_subsurface_set_position(t->meter.sub, t->margin + kMeterPlace, t->margin + kMeterPlace + t->meter.y);
}

void State::dropMeter(Task* t) {
    if (t->meter.surface == nullptr) return;
    wp_viewport_destroy(t->meter.viewport);
    wl_subsurface_destroy(t->meter.sub);
    wl_surface_destroy(t->meter.surface);
    t->meter = {};
    ALOGI("hwc3-wayland: task %d: no overlay", t->id);
}

}  // namespace aidl::android::hardware::graphics::composer3::impl

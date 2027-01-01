// The wl_buffers of Android's buffers, the formats and colours the compositor takes.
#include "WaylandState.h"

#include <drm_fourcc.h>
#include <fcntl.h>
#include <inttypes.h>
#include <linux/dma-buf.h>
#include <sync/sync.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <unistd.h>

#include <utility>

namespace aidl::android::hardware::graphics::composer3::impl {

namespace {

constexpr int64_t kReleaseNs = 50000000;   // so long a frame waits for the buffers it replaced
constexpr uint64_t kUnusedFrames = 600;   // a buffer not used in so many frames goes (State::dropUnused)

}  // namespace

// the DRM format of the same pixels without their alpha (a layer with BlendMode NONE)
uint32_t opaqueFormat(uint32_t format) {
    switch (format) {
        case DRM_FORMAT_ABGR8888: return DRM_FORMAT_XBGR8888;
        case DRM_FORMAT_ARGB8888: return DRM_FORMAT_XRGB8888;
        case DRM_FORMAT_ABGR2101010: return DRM_FORMAT_XBGR2101010;
        case DRM_FORMAT_ABGR16161616F: return DRM_FORMAT_XBGR16161616F;
        default: return format;
    }
}

// the format every compositor takes in shared memory that has the same pixels with red and blue exchanged, 0 without one
uint32_t exchangedFormat(uint32_t format) {
    switch (format) {
        case DRM_FORMAT_ABGR8888: return DRM_FORMAT_ARGB8888;
        case DRM_FORMAT_XBGR8888: return DRM_FORMAT_XRGB8888;
        default: return 0;
    }
}

// n pixels of 32 bits, exchange: with their first and third byte exchanged (RGBA and BGRA)
void copyPixels(uint32_t* to, const uint32_t* px, size_t n, bool exchange) {
    if (!exchange) { memcpy(to, px, n * 4); return; }
    for (size_t i = 0; i < n; i++) to[i] = (px[i] & 0xff00ff00) | ((px[i] & 0xff) << 16) | ((px[i] >> 16) & 0xff);
}

// a buffer without a GPU is a memfd (vendor/ahl/gralloc), which the desktop takes as wl_shm
bool inSharedMemory(const cros_gralloc_handle* ch) { return fcntl(ch->fds[0], F_GET_SEALS) >= 0; }

// a format of luma and chroma (YCbCr): its colours depend on the matrix and range of the layer's dataspace (BT.601 for a
// video of standard definition), which core Wayland and linux-dmabuf do not tell the desktop: a compositor converts with
// one of its own (KWin: BT.709, the media part's quadrants)
bool isYcbcr(uint32_t format) {
    switch (format) {
        case DRM_FORMAT_NV12: case DRM_FORMAT_NV21: case DRM_FORMAT_NV16: case DRM_FORMAT_NV61: case DRM_FORMAT_P010:
        case DRM_FORMAT_YUV420: case DRM_FORMAT_YVU420: case DRM_FORMAT_YUYV: case DRM_FORMAT_UYVY:
            return true;
        default:
            return false;
    }
}

// A YCbCr layer's matrix coefficients and range (color-representation-v1) from its dataspace: its standard (BT.709, the
// BT.601 ones, BT.2020 and its constant luminance, BT.470 M as FCC's) and range; an unspecified standard or range as BT.601
// and limited (the video's convention, EGL's YUV default, EXT_yuv_surface), the legacy dataspaces (V0 values without their
// fields: JFIF full, the BT.601 ones and BT.709 limited). {0, 0}: none fits (another standard, the extended range)
std::pair<uint32_t, uint32_t> ycbcrOf(common::Dataspace dataspace) {
    constexpr uint32_t kStandardMask = 0x3fu << 16, kRangeMask = 0x7u << 27;
    const uint32_t d = static_cast<uint32_t>(dataspace);
    switch (d) {
        case 0x101: return {WP_COLOR_REPRESENTATION_SURFACE_V1_COEFFICIENTS_BT601, WP_COLOR_REPRESENTATION_SURFACE_V1_RANGE_FULL};
        case 0x102:
        case 0x103: return {WP_COLOR_REPRESENTATION_SURFACE_V1_COEFFICIENTS_BT601, WP_COLOR_REPRESENTATION_SURFACE_V1_RANGE_LIMITED};
        case 0x104: return {WP_COLOR_REPRESENTATION_SURFACE_V1_COEFFICIENTS_BT709, WP_COLOR_REPRESENTATION_SURFACE_V1_RANGE_LIMITED};
        default: break;
    }
    uint32_t coefficients = 0;
    switch ((d & kStandardMask) >> 16) {
        case 0: case 2: case 3: case 4: case 5: coefficients = WP_COLOR_REPRESENTATION_SURFACE_V1_COEFFICIENTS_BT601; break;
        case 1: coefficients = WP_COLOR_REPRESENTATION_SURFACE_V1_COEFFICIENTS_BT709; break;
        case 6: coefficients = WP_COLOR_REPRESENTATION_SURFACE_V1_COEFFICIENTS_BT2020; break;
        case 7: coefficients = WP_COLOR_REPRESENTATION_SURFACE_V1_COEFFICIENTS_BT2020_CL; break;
        case 8: coefficients = WP_COLOR_REPRESENTATION_SURFACE_V1_COEFFICIENTS_FCC; break;
        default: return {0, 0};
    }
    switch ((d & kRangeMask) >> 27) {
        case 1: return {coefficients, WP_COLOR_REPRESENTATION_SURFACE_V1_RANGE_FULL};
        case 0: case 2: return {coefficients, WP_COLOR_REPRESENTATION_SURFACE_V1_RANGE_LIMITED};
        default: return {0, 0};
    }
}

// Android's buffer transform of a layer (HWC, as ui::Transform composes it: the buffer's flips, then a quarter turn clockwise)
// as Wayland's (wl_surface.set_buffer_transform: what the client says it did to its picture; the compositor shows the buffer
// with the inverse of it): the transform that shows the same picture. Wayland's quarter turns are counter-clockwise for the
// client's side, so the compositor's turn is clockwise, as Android's
uint32_t waylandTransform(common::Transform t) {
    switch (static_cast<int32_t>(t)) {
        case 1: return WL_OUTPUT_TRANSFORM_FLIPPED;        // FLIP_H
        case 2: return WL_OUTPUT_TRANSFORM_FLIPPED_180;    // FLIP_V
        case 3: return WL_OUTPUT_TRANSFORM_180;            // ROT_180
        case 4: return WL_OUTPUT_TRANSFORM_90;             // ROT_90
        case 5: return WL_OUTPUT_TRANSFORM_FLIPPED_270;    // FLIP_H, then ROT_90
        case 6: return WL_OUTPUT_TRANSFORM_FLIPPED_90;     // FLIP_V, then ROT_90
        case 7: return WL_OUTPUT_TRANSFORM_270;            // ROT_270
        default: return WL_OUTPUT_TRANSFORM_NORMAL;
    }
}

namespace {

void bufferRelease(void* data, wl_buffer* wl) {
    auto* st = static_cast<State*>(data);
    {
        std::scoped_lock l(st->mu);
        auto b = st->byWl.find(wl);
        if (b == st->byWl.end()) return;
        b->second->busy = false;
    }
    st->released.notify_all();
}

}  // namespace

const wl_buffer_listener kBuffer = {bufferRelease};

namespace {

void bufferTaken(void* data, zwp_linux_buffer_params_v1* params, wl_buffer* wl) {
    auto* st = static_cast<State*>(data);
    std::scoped_lock l(st->mu);
    zwp_linux_buffer_params_v1_destroy(params);
    State::Buffer* b = st->asking[params];
    st->asking.erase(params);
    if (b == nullptr) {
        wl_buffer_destroy(wl);
        return;
    }
    b->params = nullptr, b->wl = wl;
    st->byWl[wl] = b;
    wl_buffer_add_listener(wl, &kBuffer, st);
    st->commitWaiting();
}
void bufferRefused(void* data, zwp_linux_buffer_params_v1* params) {
    auto* st = static_cast<State*>(data);
    std::scoped_lock l(st->mu);
    zwp_linux_buffer_params_v1_destroy(params);
    State::Buffer* b = st->asking[params];
    st->asking.erase(params);
    if (b == nullptr) return;
    b->params = nullptr;
    ALOGW("hwc3-wayland: layer %" PRId64 ": the compositor refused a buffer %ux%u fourcc %.4s stride %u", b->layer, b->key.width,
          b->key.height, reinterpret_cast<const char*>(&b->key.format), b->key.strides[0]);
    if (b->layer >= 0) {   // SurfaceFlinger composes it, also when the app draws no other frame
        st->refused[b->layer].insert(b->key);
        if (st->display != nullptr) st->display->refresh();
    }
    st->commitWaiting();
}
const zwp_linux_buffer_params_v1_listener kBufferParams = {bufferTaken, bufferRefused};

// ---- the dma-buf formats the compositor takes (zwp_linux_dmabuf_v1 version 3: told at the bind)

void dmabufFormat(void*, zwp_linux_dmabuf_v1*, uint32_t) {}
void dmabufModifier(void* data, zwp_linux_dmabuf_v1*, uint32_t format, uint32_t hi, uint32_t lo) {
    static_cast<State*>(data)->formats.emplace(format, (static_cast<uint64_t>(hi) << 32) | lo);
}

}  // namespace

const zwp_linux_dmabuf_v1_listener kDmabuf = {dmabufFormat, dmabufModifier};

namespace {

// ---- the formats it takes in shared memory (wl_shm; its two first codes are not DRM's)

void shmFormat(void* data, wl_shm*, uint32_t format) {
    static_cast<State*>(data)->shmFormats.insert(format == WL_SHM_FORMAT_ARGB8888   ? DRM_FORMAT_ARGB8888
                                                 : format == WL_SHM_FORMAT_XRGB8888 ? DRM_FORMAT_XRGB8888
                                                                                    : format);
}

}  // namespace

const wl_shm_listener kShm = {shmFormat};

namespace {

// ---- color-representation-v1: the matrix coefficients and ranges the compositor takes for YCbCr buffers (at the bind)

void colorAlphaMode(void*, wp_color_representation_manager_v1*, uint32_t) {}
void colorCoefficients(void* data, wp_color_representation_manager_v1*, uint32_t coefficients, uint32_t range) {
    static_cast<State*>(data)->ycbcrTaken.insert({coefficients, range});
}
void colorDone(void*, wp_color_representation_manager_v1*) {}

}  // namespace

const wp_color_representation_manager_v1_listener kColorReps = {colorAlphaMode, colorCoefficients, colorDone};

bool State::makePixel(Pixel* p) {
    ::android::base::unique_fd fd(memfd_create("ahl-pixel", MFD_CLOEXEC));
    if (!fd.ok() || ftruncate(fd.get(), sizeof(uint32_t)) != 0) return false;
    void* at = mmap(nullptr, sizeof(uint32_t), PROT_READ | PROT_WRITE, MAP_SHARED, fd.get(), 0);
    if (at == MAP_FAILED) return false;
    wl_shm_pool* pool = wl_shm_create_pool(shm, fd.get(), sizeof(uint32_t));
    p->wl = wl_shm_pool_create_buffer(pool, 0, 1, 1, sizeof(uint32_t), WL_SHM_FORMAT_ARGB8888);
    wl_shm_pool_destroy(pool);
    p->at = static_cast<uint32_t*>(at);
    *p->at = 0;
    return true;
}

bool State::keyOf(const cros_gralloc_handle* ch, bool opaque, BufferKey* key) {
    if (ch->num_planes == 0 || ch->num_planes > DRV_MAX_PLANES) return false;
    key->planes = ch->num_planes, key->width = ch->width, key->height = ch->height;
    key->format = opaque ? opaqueFormat(ch->format) : ch->format, key->modifier = ch->format_modifier;
    for (uint32_t i = 0; i < ch->num_planes; i++) {
        struct stat st{};
        if (fstat(ch->fds[i], &st) != 0) return false;
        key->inodes[i] = st.st_ino, key->strides[i] = ch->strides[i], key->offsets[i] = ch->offsets[i];
    }
    return true;
}

// the wl_buffer of a buffer in shared memory: of its own memory, or of a copy where the compositor does not take its format.
// Neither in b if it cannot be had
void State::importShm(Buffer* b) {
    const BufferKey& k = b->key;
    const bool direct = shmFormats.count(k.format) != 0;
    const uint32_t format = direct ? k.format : exchangedFormat(k.format);
    const uint64_t stride = direct ? k.strides[0] : uint64_t{k.width} * 4, offset = direct ? k.offsets[0] : 0;
    const uint64_t size = offset + stride * k.height;
    if (format == 0 || k.planes != 1 || size == 0 || size > INT32_MAX) return;
    ::android::base::unique_fd copy;
    if (!direct) {
        copy.reset(memfd_create("ahl-exchanged", MFD_CLOEXEC));
        void* at = copy.ok() && ftruncate(copy.get(), static_cast<off_t>(size)) == 0
                           ? mmap(nullptr, size, PROT_READ | PROT_WRITE, MAP_SHARED, copy.get(), 0)
                           : MAP_FAILED;
        if (at == MAP_FAILED) return;
        b->exchanged = static_cast<uint32_t*>(at), b->exchangedSize = size;
    }
    wl_shm_pool* pool = wl_shm_create_pool(shm, direct ? b->fd.get() : copy.get(), static_cast<int32_t>(size));
    b->wl = wl_shm_pool_create_buffer(pool, static_cast<int32_t>(offset), static_cast<int32_t>(k.width), static_cast<int32_t>(k.height),
                                      static_cast<int32_t>(stride),
                                      format == DRM_FORMAT_ARGB8888   ? WL_SHM_FORMAT_ARGB8888
                                      : format == DRM_FORMAT_XRGB8888 ? WL_SHM_FORMAT_XRGB8888
                                                                      : format);
    wl_shm_pool_destroy(pool);
    byWl[b->wl] = b;
    wl_buffer_add_listener(b->wl, &kBuffer, this);
    ALOGI("hwc3-wayland: buffer %ux%u fourcc %.4s in shared memory%s", k.width, k.height, reinterpret_cast<const char*>(&k.format),
          direct ? "" : ", copied with red and blue exchanged: the compositor does not take it");
}

// the copy of a buffer (importShm) as the buffer is now
void State::exchange(Buffer* b) {
    if (b->exchanged == nullptr) return;
    const auto from = reader.read(0, readable(b), 0, 0, b->key.width, b->key.height);
    if (from.px == nullptr) return;
    for (uint32_t y = 0; y < b->key.height; y++)
        copyPixels(b->exchanged + size_t{y} * b->key.width, from.px + y * from.stride, b->key.width, true);
}

// the wl_buffer of a gralloc buffer (the handle of a buffer differs between imports), asked for once
State::Buffer* State::import(std::map<BufferKey, std::unique_ptr<Buffer>>* cache, const cros_gralloc_handle* ch, bool opaque, int64_t layer) {
    BufferKey key;
    if (!keyOf(ch, opaque, &key)) return nullptr;
    auto& b = (*cache)[key];
    if (b != nullptr) {
        b->used = frames;
        return b.get();
    }
    b = std::make_unique<Buffer>();
    b->key = key;
    b->used = frames;
    b->layer = layer;
    b->fd.reset(dup(ch->fds[0]));   // keeps the inode, and gives the buffer's fences
    if (inSharedMemory(ch)) {
        importShm(b.get());
        if (b->wl == nullptr && layer >= 0) {   // SurfaceFlinger composes it, as with a refused one
            refused[layer].insert(key);
            if (display != nullptr) display->refresh();
        }
        return b.get();
    }
    b->gpu = true;
    if (dmabuf == nullptr) {
        ALOGE("hwc3-wayland: the compositor has no linux-dmabuf for a buffer of the GPU: it is not shown");
        return b.get();
    }
    zwp_linux_buffer_params_v1* params = b->params = zwp_linux_dmabuf_v1_create_params(dmabuf);
    asking[params] = b.get();
    zwp_linux_buffer_params_v1_add_listener(params, &kBufferParams, this);
    for (uint32_t i = 0; i < ch->num_planes; i++)
        zwp_linux_buffer_params_v1_add(params, ch->fds[i], i, ch->offsets[i], ch->strides[i],
                                       static_cast<uint32_t>(ch->format_modifier >> 32),
                                       static_cast<uint32_t>(ch->format_modifier & 0xffffffff));
    zwp_linux_buffer_params_v1_create(params, static_cast<int32_t>(ch->width), static_cast<int32_t>(ch->height), key.format, 0);
    return b.get();
}

// ---- explicit synchronization

void State::openSync() {
    if (syncManager == nullptr) return;
    uint32_t handle;
    ::android::base::unique_fd fd;
    syncs = SyncObjects::open();
    if (syncs == nullptr || !syncs->make(&handle, &fd) || !syncs->signal({handle, 1})) {
        ALOGI("hwc3-wayland: no sync objects from the render server: the compositor waits for the buffers' implicit fences");
        syncs = nullptr;
        return;
    }
    finished = wp_linux_drm_syncobj_manager_v1_import_timeline(syncManager, fd.get());
    ALOGI("hwc3-wayland: buffers with explicit synchronization (linux-drm-syncobj-v1)");
}

// where the compositor tells that it let go of the buffer on this surface
State::Buffer::Release* State::releaseOn(Buffer* b, wl_surface* surface) {
    for (Buffer::Release& r : b->releases)
        if (r.surface == surface) return &r;
    uint32_t handle;
    ::android::base::unique_fd fd;
    if (!syncs->make(&handle, &fd)) {
        ALOGE("hwc3-wayland: the render server gives no more sync objects: buffers without explicit synchronization");
        return nullptr;
    }
    return &b->releases.emplace_back(Buffer::Release{surface, wp_linux_drm_syncobj_manager_v1_import_timeline(syncManager, fd.get()), handle});
}

// a surface with the object needs points with every buffer, and takes only dma-bufs
void State::attach(wl_surface* surface, wp_linux_drm_syncobj_surface_v1** sync, Buffer* b) {
    Buffer::Release* r = b->gpu && syncs != nullptr && syncs->works() ? releaseOn(b, surface) : nullptr;
    wl_surface_attach(surface, b->wl, 0, 0);
    if (r == nullptr) {
        b->busy = true;
        if (*sync != nullptr) wp_linux_drm_syncobj_surface_v1_destroy(std::exchange(*sync, nullptr));
        return;
    }
    if (*sync == nullptr) *sync = wp_linux_drm_syncobj_manager_v1_get_surface(syncManager, surface);
    r->pending = true, r->point++;
    wp_linux_drm_syncobj_surface_v1_set_acquire_point(*sync, finished, 0, 1);
    wp_linux_drm_syncobj_surface_v1_set_release_point(*sync, r->line, static_cast<uint32_t>(r->point >> 32), static_cast<uint32_t>(r->point));
}

void State::attach(wl_surface* surface, wp_linux_drm_syncobj_surface_v1** sync, const Pixel& pixel) {
    if (*sync != nullptr) wp_linux_drm_syncobj_surface_v1_destroy(std::exchange(*sync, nullptr));
    wl_surface_attach(surface, pixel.wl, 0, 0);
}

void State::drop(const Buffer::Release& r) {
    wp_linux_drm_syncobj_timeline_v1_destroy(r.line);
    syncs->drop(r.handle);
}

// (a buffer the compositor still has keeps its timeline until it is given back: releaseFences, dropBuffer)
void State::surfaceGone(wl_surface* surface, wp_linux_drm_syncobj_surface_v1** sync) {
    if (*sync != nullptr) wp_linux_drm_syncobj_surface_v1_destroy(std::exchange(*sync, nullptr));
    const auto gone = [this, surface](auto& buffers) {
        for (auto& [key, b] : buffers)
            std::erase_if(b->releases, [&](Buffer::Release& r) {
                if (r.surface != surface) return false;
                r.surface = nullptr;
                if (!r.pending) drop(r);
                return !r.pending;
            });
    };
    gone(buffers);
    for (auto& [id, p] : planes) gone(p->buffers);
}

// whether the compositor still has the buffer, as far as it is known now
bool State::held(Buffer* b) {
    std::vector<SyncObjects::Point> points;
    for (const Buffer::Release& r : b->releases)
        if (r.pending) points.push_back({r.handle, r.point});
    return b->busy || (!points.empty() && syncs->works() && !syncs->wait(points, 0));
}

// The fence of each buffer that a frame replaced, none for one that the compositor does not give back in time: a buffer with points
// has the compositor's own there; any other one is given back with wl_buffer.release, and the dma-buf has the fences of its reads
// (mu held, but for the wait)
std::vector<::android::base::unique_fd> State::releaseFences(std::unique_lock<std::mutex>* l, const std::vector<std::pair<int64_t, Buffer*>>& replaced) {
    const int64_t until = nowNs() + kReleaseNs;
    std::vector<::android::base::unique_fd> out(replaced.size());
    std::vector<SyncObjects::Point> points;
    std::vector<size_t> of;   // the buffer of a point
    for (size_t i = 0; i < replaced.size(); i++)
        for (const Buffer::Release& r : replaced[i].second->releases)
            if (r.pending) points.push_back({r.handle, r.point}), of.push_back(i);
    bool inTime = true;
    if (!points.empty()) {
        std::vector<::android::base::unique_fd> fences;
        l->unlock();
        inTime = syncs->wait(points, until) && syncs->fences(points, &fences);
        l->lock();
        for (size_t n = 0; inTime && n < points.size(); n++) {
            auto& to = out[of[n]];
            to.reset(to.ok() ? sync_merge("released", to.get(), fences[n].get()) : fences[n].release());
            std::erase_if(replaced[of[n]].second->releases, [&](Buffer::Release& r) {
                if (r.handle != points[n].handle || r.point != points[n].point) return false;   // (given to the compositor again)
                r.pending = false;
                if (r.surface == nullptr) drop(r);
                return r.surface == nullptr;
            });
        }
    }
    if (!inTime)   // a surface that is gone is waited for once
        for (const auto& [layer, b] : replaced)
            std::erase_if(b->releases, [this](const Buffer::Release& r) {
                if (r.surface == nullptr) drop(r);
                return r.surface == nullptr;
            });
    // The app gets its buffer back no earlier than the GPU's queue at this commit is done, as the new buffer's fences tell: one that
    // fills the GPU else has its next frames there before the compositor's work, which then comes too late for the output
    for (size_t i = 0; inTime && i < replaced.size(); i++) {
        auto p = planes.find(replaced[i].first);
        if (!out[i].ok() || p == planes.end() || p->second->current == nullptr) continue;
        dma_buf_export_sync_file e{.flags = DMA_BUF_SYNC_READ, .fd = -1};
        if (ioctl(p->second->current->fd.get(), DMA_BUF_IOCTL_EXPORT_SYNC_FILE, &e) != 0) continue;
        const ::android::base::unique_fd queue(e.fd);
        if (const int32_t both = sync_merge("released", out[i].get(), queue.get()); both >= 0) out[i].reset(both);
    }
    const auto idle = [&replaced] {
        return std::none_of(replaced.begin(), replaced.end(), [](const auto& r) { return r.second->busy; });
    };
    inTime &= released.wait_for(*l, std::chrono::nanoseconds(std::max<int64_t>(0, until - nowNs())), idle);
    if (inTime) releasedInTime++;
    for (size_t i = 0; i < replaced.size(); i++) {
        if (out[i].ok()) continue;
        dma_buf_export_sync_file e{.flags = DMA_BUF_SYNC_WRITE, .fd = -1};
        if (ioctl(replaced[i].second->fd.get(), DMA_BUF_IOCTL_EXPORT_SYNC_FILE, &e) == 0) out[i].reset(e.fd);
    }
    return out;
}

void State::dropSurface(Plane* p) {
    if (p->surface == nullptr) return;
    if (p->alphaSurface != nullptr) wp_alpha_modifier_surface_v1_destroy(p->alphaSurface);
    if (p->colorSurface != nullptr) wp_color_representation_surface_v1_destroy(p->colorSurface);
    p->alphaSurface = nullptr, p->colorSurface = nullptr;
    wp_viewport_destroy(p->viewport);
    wl_subsurface_destroy(p->sub);
    surfaceGone(p->surface, &p->sync);
    wl_surface_destroy(p->surface);
    p->surface = nullptr, p->sub = nullptr, p->viewport = nullptr, p->attached = nullptr;
    p->dirty = true;
}

void State::dropBuffer(Buffer* b) {
    if (b->params != nullptr) asking[b->params] = nullptr;
    for (const Buffer::Release& r : b->releases) drop(r);
    b->releases.clear();
    if (b->wl == nullptr) return;
    byWl.erase(b->wl);
    if (quirkKeepBuffer == nullptr || !quirkKeepBuffer(this, b)) wl_buffer_destroy(b->wl);
}

void State::dropBuffers(Plane* p) {
    for (auto& [key, b] : p->buffers) dropBuffer(b.get());
    p->buffers.clear();
    p->current = p->attached = nullptr;
}

// The buffers no window shows and none will: of another size or format than the one in use (its queue made new ones), or not used
// for long. Each keeps its memory, also after its queue let go of it
void State::dropUnused(std::map<BufferKey, std::unique_ptr<Buffer>>* cache, const Buffer* use, const Buffer* attached) {
    if (use == nullptr) return;
    std::erase_if(*cache, [&](const auto& e) {
        Buffer* b = e.second.get();
        if (b == use || b == attached) return false;
        if (b->key.width == use->key.width && b->key.height == use->key.height && b->key.format == use->key.format &&
            frames - b->used < kUnusedFrames)
            return false;
        if (held(b)) return false;
        dropBuffer(b);
        return true;
    });
}

// what SurfaceFlinger gave for a layer the desktop composes, into its plane (mu held); a buffer that another one replaced
// goes to `replaced` (its release fence, presentDisplay)
void State::update(Plane* p, Layer* layer, std::vector<std::pair<int64_t, Buffer*>>* replaced) {
    const int32_t task = windowOf(layer);
    if (p->task != task) {   // a subsurface belongs to one window
        dropSurface(p);
        for (int32_t id : {p->task, task}) {
            auto it = tasks.find(id);
            if (it != tasks.end()) it->second->dirty = true;
        }
        p->task = task;
    }
    const common::Rect f = layer->getDisplayFrame();
    if (f != p->frame || layer->getZOrder() != p->z) p->frame = f, p->z = layer->getZOrder(), p->dirty = true;
    if (layer->getCompositionType() == Composition::SOLID_COLOR) {
        const Color c = layer->getColor();
        const float a = std::clamp(c.a * layer->getPlaneAlpha(), 0.0f, 1.0f);
        const auto part = [a](float v) { return static_cast<uint32_t>(std::lround(std::clamp(v, 0.0f, 1.0f) * a * 255)); };
        const uint32_t argb = (part(1.0f) << 24) | (part(c.r) << 16) | (part(c.g) << 8) | part(c.b);
        if (!p->colour || argb != p->argb) p->dirty = true;
        if (!p->colour) dropBuffers(p);
        p->colour = true, p->argb = argb;
    } else {
        const auto* ch = reinterpret_cast<const cros_gralloc_handle*>(layer->getBuffer().getBuffer());
        const bool opaque = layer->getBlendMode() == common::BlendMode::NONE;
        if (p->colour || opaque != p->opaque) dropBuffers(p);
        p->colour = false, p->opaque = opaque;
        Buffer* b = import(&p->buffers, ch, opaque, layer->getId());
        if (b != nullptr && b != p->current) {
            if (p->current != nullptr) replaced->emplace_back(layer->getId(), p->current);
            exchange(b);
            p->current = b, p->dirty = true;
        }
        const common::FRect c = layer->getSourceCrop();
        if (c != p->crop) p->crop = c, p->dirty = true;
        if (ch != nullptr && (ch->width != p->bufferWidth || ch->height != p->bufferHeight))
            p->bufferWidth = ch->width, p->bufferHeight = ch->height, p->dirty = true;
        const auto cr = ch != nullptr && isYcbcr(ch->format) ? ycbcrOf(layer->getDataspace()) : std::pair<uint32_t, uint32_t>{0, 0};
        if (cr.first != p->coefficients || cr.second != p->range) {
            ALOGI("hwc3-wayland: layer %" PRId64 ": YCbCr matrix %u range %u (color-representation-v1; dataspace 0x%x)",
                  layer->getId(), cr.first, cr.second, static_cast<uint32_t>(layer->getDataspace()));
            p->coefficients = cr.first, p->range = cr.second, p->dirty = true;
        }
        const common::Transform transform = layer->getTransform();
        const float alpha = std::clamp(layer->getPlaneAlpha(), 0.0f, 1.0f);
        if (transform != p->transform || alpha != p->alpha) {
            if (transform != p->transform)
                ALOGI("hwc3-wayland: layer %" PRId64 ": buffer transform %d (Wayland's %u)", layer->getId(),
                      static_cast<int32_t>(transform), waylandTransform(transform));
            if ((alpha < 1.0f) != (p->alpha < 1.0f))   // (not each step of an animation)
                ALOGI("hwc3-wayland: layer %" PRId64 ": plane alpha %.2f (alpha-modifier-v1)", layer->getId(),
                      static_cast<double>(alpha));
            p->transform = transform, p->alpha = alpha, p->dirty = true;
        }
    }
    if (p->dirty) {
        auto it = tasks.find(task);
        if (it != tasks.end()) it->second->dirty = true;
    }
}

// The client target to read its pixels, nullptr if they are not 32 bits a pixel or neither the CPU nor the GPU can read it (mu held)
BufferReader::Source* State::readable(Buffer* b) {
    switch (b->key.format) {
        case DRM_FORMAT_ABGR8888: case DRM_FORMAT_XBGR8888: case DRM_FORMAT_ARGB8888: case DRM_FORMAT_XRGB8888: break;
        default: return nullptr;
    }
    if (b->source == nullptr && !b->unreadable) {
        b->source = reader.open(b->fd.get(), b->key.width, b->key.height, b->key.modifier, b->key.offsets[0], b->key.strides[0]);
        b->unreadable = b->source == nullptr;
        if (b->unreadable) ALOGW("hwc3-wayland: a client target that cannot be read: windows show other windows' layers over them");
    }
    return b->source.get();
}

}  // namespace aidl::android::hardware::graphics::composer3::impl

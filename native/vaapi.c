/*
 * ahl_vaapi_codec FD PARENT: the codec process of the VA-API helper of AHL's Codec2 HAL (protocol ahl_vaapi.h). The helper
 * (vaapi_helper.c) starts it with the control socket at FD; it ends with the helper, or when idle for AHL_VAAPI_IDLE_MS, so
 * FFmpeg, libva and the GPU driver load only while a codec is in use. Decodes with FFmpeg's VA-API decoders (hardware only,
 * no software path) into the dma-buf of the HAL's graphic block via the video processor; encodes H.264 and HEVC from the
 * HAL's input block, the bitstream going back in a memfd per packet.
 *
 * NAMED DEVIATION: each encoder session is a process of its own (`ahl_vaapi_codec --encoder KIND PID`, session socket at
 * AHL_VAAPI_SESSION_FD, dies with the codec process). Reason: on AMD VCN an encoder created after another one was destroyed
 * in the same process hangs the ring (Mesa issue #16824, MR !46500: the session buffer is not cleared); goes away with a
 * Mesa or VCN firmware fix. At most AHL_VAAPI_MAX_ENCODERS encoder sessions run at once; decoders are threads.
 *
 * NAMED DEVIATION: FFmpeg's VA-API encoders take the bit rate and frame rate only when they open, VA-API with every picture.
 * This program's vaEndPicture, which libavcodec calls, adds the changed rates to the picture; goes away when FFmpeg does it.
 *
 * NAMED DEVIATION: FFmpeg makes a new VA-API context when the picture size of a VP9 stream changes, Mesa's (radeonsi) has the
 * references in the context: a picture predicted from one of another size (WebRTC's streams have them) came out as garbage.
 * This program's vaDestroyContext keeps a VP9 decoder's context for the next vaCreateContext; goes away when FFmpeg keeps it.
 *
 * NAMED DEVIATION: FFmpeg's AV1 decoder keeps its surfaces when a sequence of another size or bit depth begins (av1dec.c,
 * get_pixel_format: the format is VA-API already): larger pictures failed, 10-bit ones went into 8-bit surfaces and ended this
 * process; and it keeps the HDR metadata of the sequence before. A new sequence header flushes it and takes the format from it
 * first, so that it asks again; goes away when FFmpeg compares.
 *
 * NAMED DEVIATION: FFmpeg's HEVC decoder keeps an alternative transfer SEI message (HLG's) for all later sequences. Before
 * each SPS one that names none is put in; the stream's own follows it. Goes away when FFmpeg ends it with its sequence.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <spawn.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include <libavcodec/avcodec.h>
#include <libavutil/hwcontext.h>
#include <libavutil/opt.h>
#include <libavutil/hwcontext_vaapi.h>
#include <libavutil/mastering_display_metadata.h>
#include <va/va.h>
#include <va/va_drmcommon.h>
#include <va/va_vpp.h>

#include "ahl_vaapi.h"

#define LOG(...) fprintf(stderr, "ahl_vaapi: " __VA_ARGS__)
#define MAX_PICTURES 64u
#define AHL_VAAPI_SESSION_FD 3   /* an encoder instance's end of its session socket */
/* the codec process ends when idle for this long (checked at this interval, so at the latest after twice the time) */
#define AHL_VAAPI_IDLE_MS 10000

extern char** environ;

/* FFmpeg's own decoder of each kind by name (those have the VA-API hwaccel; for AV1 the default is libdav1d, without) and the VA-API profiles of its 8 and 10 bit streams (VAProfileNone: none) */
static const struct { const char* decoder; VAProfile profile, profile10; } kinds[AHL_VAAPI_KINDS] = {
    [AHL_VAAPI_AVC] = {"h264", VAProfileH264High, VAProfileNone},
    [AHL_VAAPI_HEVC] = {"hevc", VAProfileHEVCMain, VAProfileHEVCMain10},
    [AHL_VAAPI_VP9] = {"vp9", VAProfileVP9Profile0, VAProfileVP9Profile2},
    [AHL_VAAPI_AV1] = {"av1", VAProfileAV1Profile0, VAProfileAV1Profile0},
};

static const struct { const char* encoder; VAProfile profile; } encoders[AHL_VAAPI_KINDS] = {
    [AHL_VAAPI_AVC] = {"h264_vaapi", VAProfileH264Main},
    [AHL_VAAPI_HEVC] = {"hevc_vaapi", VAProfileHEVCMain},
    [AHL_VAAPI_VP9] = {NULL, VAProfileNone},
    [AHL_VAAPI_AV1] = {NULL, VAProfileNone},
};

static AVBufferRef* device;   /* the VA-API device of the render node, NULL without one */

static VADisplay display(void) { return ((AVVAAPIDeviceContext*)((AVHWDeviceContext*)device->data)->hwctx)->display; }

static int32_t send_msg(int32_t s, const ahl_vaapi_msg* m, int32_t fd) {
    struct iovec io = {.iov_base = (void*)m, .iov_len = sizeof *m};
    union { char buf[CMSG_SPACE(sizeof(int32_t))]; struct cmsghdr align; } c;
    struct msghdr h = {.msg_iov = &io, .msg_iovlen = 1};
    if (fd >= 0) {
        h.msg_control = c.buf; h.msg_controllen = sizeof c.buf;
        struct cmsghdr* cm = CMSG_FIRSTHDR(&h);
        cm->cmsg_level = SOL_SOCKET; cm->cmsg_type = SCM_RIGHTS; cm->cmsg_len = CMSG_LEN(sizeof(int32_t));
        memcpy(CMSG_DATA(cm), &fd, sizeof(int32_t));
    }
    return sendmsg(s, &h, MSG_NOSIGNAL) == (ssize_t)sizeof *m ? 0 : -1;
}

static int32_t recv_msg(int32_t s, ahl_vaapi_msg* m, int32_t* fd) {
    struct iovec io = {.iov_base = m, .iov_len = sizeof *m};
    union { char buf[CMSG_SPACE(sizeof(int32_t))]; struct cmsghdr align; } c;
    struct msghdr h = {.msg_iov = &io, .msg_iovlen = 1, .msg_control = c.buf, .msg_controllen = sizeof c.buf};
    *fd = -1;
    const ssize_t n = recvmsg(s, &h, MSG_CMSG_CLOEXEC);
    for (struct cmsghdr* cm = CMSG_FIRSTHDR(&h); cm != NULL; cm = CMSG_NXTHDR(&h, cm))
        if (cm->cmsg_level == SOL_SOCKET && cm->cmsg_type == SCM_RIGHTS) memcpy(fd, CMSG_DATA(cm), sizeof(int32_t));
    if (n != (ssize_t)sizeof *m) { if (*fd >= 0) close(*fd); *fd = -1; return -1; }
    return 0;
}

static int32_t done(int32_t s, int32_t status) {
    ahl_vaapi_msg m = {.type = AHL_VAAPI_DONE, .status = status};
    return send_msg(s, &m, -1);
}

static int32_t decodes(VAProfile profile) {
    VAEntrypoint ep[32];
    int32_t n = 0;
    if (profile == VAProfileNone || vaMaxNumEntrypoints(display()) > 32
            || vaQueryConfigEntrypoints(display(), profile, ep, &n) != VA_STATUS_SUCCESS) return 0;
    for (int32_t i = 0; i < n; i++) if (ep[i] == VAEntrypointVLD) return 1;
    return 0;
}

static int32_t encodes(VAProfile profile) {
    VAEntrypoint ep[32];
    int32_t n = 0;
    if (profile == VAProfileNone || vaMaxNumEntrypoints(display()) > 32
            || vaQueryConfigEntrypoints(display(), profile, ep, &n) != VA_STATUS_SUCCESS) return 0;
    for (int32_t i = 0; i < n; i++) if (ep[i] == VAEntrypointEncSlice || ep[i] == VAEntrypointEncSliceLP) return 1;
    return 0;
}

/* the picture sizes the driver's encoder of profile takes (as FFmpeg checks them): the smallest into m's size, the largest into max_*; 0 or -errno */
static int32_t encode_limits(VAProfile profile, ahl_vaapi_msg* m) {
    VAEntrypoint ep[32], use = (VAEntrypoint)0;
    int32_t n = 0;
    if (profile == VAProfileNone || vaMaxNumEntrypoints(display()) > 32
            || vaQueryConfigEntrypoints(display(), profile, ep, &n) != VA_STATUS_SUCCESS) return -ENOSYS;
    for (int32_t i = 0; i < n; i++) if (ep[i] == VAEntrypointEncSlice || (use == 0 && ep[i] == VAEntrypointEncSliceLP)) use = ep[i];
    VAConfigID config;
    if (use == 0 || vaCreateConfig(display(), profile, use, NULL, 0, &config) != VA_STATUS_SUCCESS) return -ENOSYS;
    unsigned int count = 0;
    VASurfaceAttrib* a = NULL;
    int32_t r = -EIO;
    if (vaQuerySurfaceAttributes(display(), config, NULL, &count) == VA_STATUS_SUCCESS && count > 0
            && (a = calloc(count, sizeof *a)) != NULL && vaQuerySurfaceAttributes(display(), config, a, &count) == VA_STATUS_SUCCESS) {
        m->width = m->height = 1; m->max_width = m->max_height = 0;
        for (unsigned int i = 0; i < count; i++) {
            const uint32_t v = (uint32_t)a[i].value.value.i;
            if (a[i].type == VASurfaceAttribMinWidth) m->width = v;
            else if (a[i].type == VASurfaceAttribMinHeight) m->height = v;
            else if (a[i].type == VASurfaceAttribMaxWidth) m->max_width = v;
            else if (a[i].type == VASurfaceAttribMaxHeight) m->max_height = v;
        }
        r = m->max_width != 0 && m->max_height != 0 ? 0 : -ENODATA;
        LOG("encoder of profile %d: %ux%u to %ux%u\n", (int32_t)profile, m->width, m->height, m->max_width, m->max_height);
    }
    free(a);
    vaDestroyConfig(display(), config);
    return r;
}

static uint32_t probe(void) {
    static int32_t probed = 0;
    static uint32_t mask = 0;
    if (probed) return mask;
    probed = 1;
    if (device == NULL && av_hwdevice_ctx_create(&device, AV_HWDEVICE_TYPE_VAAPI, NULL, NULL, 0) < 0) {
        device = NULL;
        LOG("no VA-API device\n");
        return 0;
    }
    for (uint32_t k = 0; k < AHL_VAAPI_KINDS; k++)
        if (decodes(kinds[k].profile)) mask |= 1u << k | (uint32_t)decodes(kinds[k].profile10) << (AHL_VAAPI_10BIT + k);
    for (uint32_t k = 0; k < AHL_VAAPI_KINDS; k++)
        if (encoders[k].encoder != NULL && encodes(encoders[k].profile)) mask |= 1u << (AHL_VAAPI_ENCODES + k);
    LOG("%s: mask 0x%x\n", vaQueryVendorString(display()), mask);
    return mask;
}

/* an encoder's rate settings; a stream begins with those of its first picture */
typedef struct rates { uint32_t bitrate, rate_num, rate_den; } rates;

typedef struct session {
    int32_t sock;
    uint32_t kind;
    int32_t encoder;
    AVCodecContext* ctx;    /* an encoder's: from its first picture to the end of the stream */
    AVBufferRef* frames;    /* an encoder's pictures (NV12 surfaces) */
    uint8_t* in;            /* the input memfd, mapped */
    uint32_t in_size;
    rates opened;           /* an encoder's: what FFmpeg opened with */
    int32_t adjusted;       /* the driver has had others since */
    int32_t ended;          /* an encoder's stream has ended: the instance encodes no other (see the head) */
    AVFrame* pictures[MAX_PICTURES];
    uint32_t next_id;
    VAConfigID vpp_config;
    VAContextID vpp;
    int32_t keeps;          /* a VP9 decoder on Mesa: its context outlives a change of the picture size (see the head) */
    VAContextID kept;       /* that context while FFmpeg has none */
    int32_t profile;        /* the profile it is for */
    uint8_t sequence[128];  /* an AV1 decoder's last sequence header OBU */
    uint32_t sequence_size;
} session;

static __thread session* keeper;   /* the session FFmpeg decodes for in this thread, if it keeps its context */

static enum AVPixelFormat hw_format(AVCodecContext* ctx, const enum AVPixelFormat* formats) {
    (void)ctx;
    for (const enum AVPixelFormat* f = formats; *f != AV_PIX_FMT_NONE; f++) if (*f == AV_PIX_FMT_VAAPI) return *f;
    LOG("the stream needs a format VA-API does not decode\n");
    return AV_PIX_FMT_NONE;
}

VAStatus vaDestroyContext(VADisplay d, VAContextID c) {
    static VAStatus (*next)(VADisplay, VAContextID);
    if (next == NULL) next = (VAStatus (*)(VADisplay, VAContextID))dlsym(RTLD_NEXT, "vaDestroyContext");
    if (keeper == NULL || keeper->kept != VA_INVALID_ID) return next(d, c);
    keeper->kept = c;
    return VA_STATUS_SUCCESS;
}

VAStatus vaCreateContext(VADisplay d, VAConfigID config, int w, int h, int flag, VASurfaceID* targets, int n, VAContextID* out) {
    static VAStatus (*next)(VADisplay, VAConfigID, int, int, int, VASurfaceID*, int, VAContextID*);
    if (next == NULL) next = (VAStatus (*)(VADisplay, VAConfigID, int, int, int, VASurfaceID*, int, VAContextID*))dlsym(RTLD_NEXT, "vaCreateContext");
    session* s = keeper;
    if (s != NULL && s->kept != VA_INVALID_ID) {
        const VAContextID kept = s->kept;
        if (s->profile == s->ctx->profile) { s->kept = VA_INVALID_ID; *out = kept; return VA_STATUS_SUCCESS; }
        vaDestroyContext(d, kept);   /* of another profile: s->kept is set, so for real */
        s->kept = VA_INVALID_ID;
    }
    if (s != NULL) s->profile = s->ctx->profile;
    return next(d, config, w, h, flag, targets, n, out);
}

static int32_t open_decoder(session* s) {
    const AVCodec* c = avcodec_find_decoder_by_name(kinds[s->kind].decoder);
    if (c == NULL || (s->ctx = avcodec_alloc_context3(c)) == NULL) return -ENOSYS;
    s->ctx->hw_device_ctx = av_buffer_ref(device);
    s->ctx->get_format = hw_format;
    s->ctx->extra_hw_frames = 8;   /* pictures the HAL has not taken yet */
    s->ctx->thread_count = 1;
    s->ctx->max_pixels = (int64_t)AHL_VAAPI_MAX_SIZE * AHL_VAAPI_MAX_SIZE;   /* else the bitstream alone says how much GPU memory it takes */
    const char* vendor = vaQueryVendorString(display());
    s->keeps = s->kind == AHL_VAAPI_VP9 && vendor != NULL && strstr(vendor, "Mesa") != NULL;
    return avcodec_open2(s->ctx, c, NULL) < 0 ? -EINVAL : 0;
}

static void drop_pictures(session* s) {
    for (uint32_t i = 0; i < MAX_PICTURES; i++) av_frame_free(&s->pictures[i]);
}

/* the frame's HDR metadata; FFmpeg gives a stream's to each picture they are for */
static void hdr_metadata(const AVFrame* f, ahl_vaapi_hdr* h) {
    const AVFrameSideData* d = av_frame_get_side_data(f, AV_FRAME_DATA_MASTERING_DISPLAY_METADATA);
    if (d != NULL) {
        const AVMasteringDisplayMetadata* m = (const AVMasteringDisplayMetadata*)d->data;
        for (uint32_t i = 0; m->has_primaries && i < 8; i++) {
            const double v = av_q2d(i < 6 ? m->display_primaries[i / 2][i % 2] : m->white_point[i % 2]);
            h->xy[i / 2][i % 2] = (uint16_t)((v < 1 ? v * 50000 : 50000) + 0.5);
        }
        if (m->has_luminance) {
            h->max_luminance = (uint32_t)(av_q2d(m->max_luminance) * 10000 + 0.5);
            h->min_luminance = (uint32_t)(av_q2d(m->min_luminance) * 10000 + 0.5);
        }
    }
    if ((d = av_frame_get_side_data(f, AV_FRAME_DATA_CONTENT_LIGHT_LEVEL)) != NULL) {
        const AVContentLightMetadata* l = (const AVContentLightMetadata*)d->data;
        h->max_cll = (uint16_t)l->MaxCLL;
        h->max_fall = (uint16_t)l->MaxFALL;
    }
}

static int32_t receive(session* s) {
    for (;;) {
        AVFrame* f = av_frame_alloc();
        const int32_t r = avcodec_receive_frame(s->ctx, f);
        if (r < 0) { av_frame_free(&f); return r == AVERROR(EAGAIN) || r == AVERROR_EOF ? 0 : -EIO; }
        const uint32_t id = s->next_id++ % MAX_PICTURES;
        av_frame_free(&s->pictures[id]);   /* one the HAL never took: dropped */
        s->pictures[id] = f;
        const AVHWFramesContext* frames = (const AVHWFramesContext*)f->hw_frames_ctx->data;
        ahl_vaapi_msg m = {.type = AHL_VAAPI_FRAME, .tag = (uint64_t)f->pts, .id = id, .width = (uint32_t)f->width, .height = (uint32_t)f->height,
                           .flags = frames->sw_format == AV_PIX_FMT_P010 ? AHL_VAAPI_FLAG_FRAME_10BIT : 0u,
                           .primaries = (uint8_t)f->color_primaries, .transfer = (uint8_t)f->color_trc,
                           .matrix = (uint8_t)f->colorspace, .range = (uint8_t)f->color_range};
        /* VP9 names a whole colour space, FFmpeg gives only its matrix: BT.709, BT.601 (625, 525) or BT.2020 */
        if (s->kind == AHL_VAAPI_VP9 && m.primaries == AVCOL_PRI_UNSPECIFIED
                && (m.matrix == AVCOL_SPC_BT709 || m.matrix == AVCOL_SPC_BT470BG || m.matrix == AVCOL_SPC_SMPTE170M || m.matrix == AVCOL_SPC_BT2020_NCL))
            m.primaries = m.matrix;   /* H.273 has the same number for both */
        hdr_metadata(f, &m.hdr);
        if (send_msg(s->sock, &m, -1) != 0) return -EPIPE;
    }
}

/* whether the temporal unit has a sequence header other than the last one */
static int32_t new_sequence(session* s, const uint8_t* p, uint32_t size) {
    for (uint32_t at = 0; at < size;) {
        const uint32_t type = p[at] >> 3 & 15u, head = 1u + (p[at] >> 2 & 1u);
        const int32_t sized = p[at] & 2u;
        uint64_t n = 0;
        uint32_t o = at + head;
        for (uint32_t shift = 0; sized && o < size && shift < 56u; shift += 7) {   /* leb128 */
            n |= (uint64_t)(p[o] & 127u) << shift;
            if ((p[o++] & 128u) == 0) break;
        }
        if (o > size) return 0;
        if (!sized || n > size - o) n = size - o;
        if (type == 1u) {   /* OBU_SEQUENCE_HEADER */
            if (n == s->sequence_size && memcmp(s->sequence, p + o, n) == 0) return 0;
            s->sequence_size = n <= sizeof s->sequence ? (uint32_t)n : 0u;
            memcpy(s->sequence, p + o, s->sequence_size);
            return 1;
        }
        at = o + (uint32_t)n;
    }
    return 0;
}

/* whether an SPS is among the NAL units before the first slice (Annex B) */
static int32_t has_sps(const uint8_t* p, uint32_t size) {
    for (uint32_t i = 0; i + 3 < size; i++) {
        if (p[i] != 0 || p[i + 1] != 0 || p[i + 2] != 1) continue;
        const uint32_t type = p[i + 3] >> 1 & 63u;
        if (type == 33u) return 1;
        if (type < 32u) return 0;
        i += 3;
    }
    return 0;
}

static int32_t decode_input(session* s, const ahl_vaapi_msg* m) {
    if (m->size > s->in_size) return -EINVAL;
    int32_t r = 0;
    if (m->size > 0) {
        /* prefix SEI message 147, alternative_transfer_characteristics, 2: unspecified */
        static const uint8_t no_transfer[] = {0, 0, 0, 1, 39 << 1, 1, 147, 1, 2, 0x80};
        const uint32_t head = s->kind == AHL_VAAPI_HEVC && has_sps(s->in, m->size) ? sizeof no_transfer : 0u;
        AVPacket* p = av_packet_alloc();
        if (p == NULL || av_new_packet(p, (int32_t)(head + m->size)) < 0) { av_packet_free(&p); return -ENOMEM; }
        memcpy(p->data, no_transfer, head);
        memcpy(p->data + head, s->in, m->size);
        if (s->kind == AHL_VAAPI_AV1 && new_sequence(s, p->data, m->size)) {
            avcodec_flush_buffers(s->ctx);   /* every picture before is out */
            s->ctx->pix_fmt = AV_PIX_FMT_NONE;
        }
        p->pts = (int64_t)m->tag;
        r = avcodec_send_packet(s->ctx, p);
        av_packet_free(&p);
        /* broken data: the decoder skips it as a device's would */
        if (r < 0 && r != AVERROR_INVALIDDATA) return -EIO;
        if ((r = receive(s)) < 0) return r;
    }
    if (m->flags & AHL_VAAPI_FLAG_EOS) {
        if (avcodec_send_packet(s->ctx, NULL) < 0) return -EIO;
        if ((r = receive(s)) < 0) return r;
        avcodec_flush_buffers(s->ctx);   /* ready for more input after the end */
    }
    return 0;
}

static int32_t decode(session* s, const ahl_vaapi_msg* m) {
    keeper = s->keeps ? s : NULL;
    const int32_t r = decode_input(s, m);
    keeper = NULL;
    return r;
}

#define DRM_R8 0x20203852u
#define DRM_GR88 0x38385247u
#define DRM_R16 0x20363152u
#define DRM_GR1616 0x32335247u

/* whether plane i of a picture (layers[i]: its format, chroma of 4:2:0 after the first) lies within size bytes */
static bool plane_fits(off_t size, uint32_t i, uint32_t layer, uint32_t width, uint32_t height, uint32_t offset, uint32_t pitch) {
    const uint32_t bytes = layer == DRM_R8 ? 1 : layer == DRM_GR88 || layer == DRM_R16 ? 2 : 4;
    const uint64_t w = i == 0 ? width : (width + 1ull) / 2, h = i == 0 ? height : (height + 1ull) / 2;
    return w > 0 && h > 0 && w * bytes <= pitch && offset + (h - 1) * pitch + w * bytes <= (uint64_t)size;
}

/* a VA surface on the linear dma-buf fd, one layer per plane (DRM PRIME 2: layers[i] format, offset[i], pitch[i]); 0 or -errno */
static int32_t import_surface(int32_t fd, uint32_t va_fourcc, uint32_t rt_format, uint32_t width, uint32_t height,
                              uint32_t n, const uint32_t layers[], const uint32_t offset[], const uint32_t pitch[], VASurfaceID* out) {
    const off_t size = lseek(fd, 0, SEEK_END);
    if (size <= 0) return -EINVAL;
    for (uint32_t i = 0; i < n; i++) {
        if (plane_fits(size, i, layers[i], width, height, offset[i], pitch[i])) continue;
        LOG("a buffer of %lld bytes has no plane %u of %ux%u at %u with %u bytes a row\n", (long long)size, i, width, height, offset[i], pitch[i]);
        return -EINVAL;
    }
    VADRMPRIMESurfaceDescriptor d = {0};
    d.fourcc = va_fourcc; d.width = width; d.height = height; d.num_objects = 1;
    d.objects[0].fd = fd; d.objects[0].size = (uint32_t)size; d.objects[0].drm_format_modifier = 0;   /* DRM_FORMAT_MOD_LINEAR */
    d.num_layers = n;
    for (uint32_t i = 0; i < n; i++) {
        d.layers[i].drm_format = layers[i]; d.layers[i].num_planes = 1;
        d.layers[i].offset[0] = offset[i]; d.layers[i].pitch[0] = pitch[i];
    }
    VASurfaceAttrib a[2] = {0};
    a[0].type = VASurfaceAttribMemoryType; a[0].flags = VA_SURFACE_ATTRIB_SETTABLE;
    a[0].value.type = VAGenericValueTypeInteger; a[0].value.value.i = VA_SURFACE_ATTRIB_MEM_TYPE_DRM_PRIME_2;
    a[1].type = VASurfaceAttribExternalBufferDescriptor; a[1].flags = VA_SURFACE_ATTRIB_SETTABLE;
    a[1].value.type = VAGenericValueTypePointer; a[1].value.value.p = &d;
    return vaCreateSurfaces(display(), rt_format, width, height, out, 1, a, 2) == VA_STATUS_SUCCESS ? 0 : -EINVAL;
}

static int32_t vpp_copy(session* s, VASurfaceID src, VASurfaceID dst, uint32_t width, uint32_t height) {
    if (s->vpp == VA_INVALID_ID) {
        if (vaCreateConfig(display(), VAProfileNone, VAEntrypointVideoProc, NULL, 0, &s->vpp_config) != VA_STATUS_SUCCESS
                || vaCreateContext(display(), s->vpp_config, (int32_t)width, (int32_t)height, VA_PROGRESSIVE, NULL, 0, &s->vpp) != VA_STATUS_SUCCESS) {
            s->vpp = VA_INVALID_ID;
            return -ENOSYS;
        }
    }
    int32_t r = 0;
    const VARectangle region = {.x = 0, .y = 0, .width = (uint16_t)width, .height = (uint16_t)height};
    VAProcPipelineParameterBuffer pp = {0};
    pp.surface = src;
    pp.surface_region = &region;
    pp.output_region = &region;
    VABufferID b;
    if (vaCreateBuffer(display(), s->vpp, VAProcPipelineParameterBufferType, sizeof pp, 1, &pp, &b) != VA_STATUS_SUCCESS) return -ENOMEM;
    if (vaBeginPicture(display(), s->vpp, dst) != VA_STATUS_SUCCESS || vaRenderPicture(display(), s->vpp, &b, 1) != VA_STATUS_SUCCESS
            || vaEndPicture(display(), s->vpp) != VA_STATUS_SUCCESS || vaSyncSurface(display(), dst) != VA_STATUS_SUCCESS) r = -EIO;
    vaDestroyBuffer(display(), b);
    return r;
}

static int32_t output(session* s, const ahl_vaapi_msg* m, int32_t fd) {
    AVFrame* f = m->id < MAX_PICTURES ? s->pictures[m->id] : NULL;
    if (f == NULL) return -ENOENT;
    const int32_t p010 = (m->flags & AHL_VAAPI_FLAG_OUTPUT_P010) != 0;
    const uint32_t layers[2] = {p010 ? DRM_R16 : DRM_R8, p010 ? DRM_GR1616 : DRM_GR88};
    VASurfaceID dst;
    /* an odd size is copied up to the even one (if the buffer has the room), else the video processor scales the chroma plane */
    const uint32_t w = (m->width + 1u) & ~1u;
    const uint32_t h = m->offset[1] >= m->offset[0] + m->pitch[0] * (m->height + 1u) ? (m->height + 1u) & ~1u : m->height;
    int32_t r = import_surface(fd, p010 ? VA_FOURCC_P010 : VA_FOURCC_NV12, p010 ? VA_RT_FORMAT_YUV420_10 : VA_RT_FORMAT_YUV420,
                               w, h, 2, layers, m->offset, m->pitch, &dst);
    if (r != 0) return r;
    r = vpp_copy(s, (VASurfaceID)(uintptr_t)f->data[3], dst, w, h);
    vaDestroySurfaces(display(), &dst, 1);
    av_frame_free(&s->pictures[m->id]);
    return r;
}

/* the rates of the picture FFmpeg encodes now, NULL if the driver has had no others than those it opened with (an encoder process has one session) */
static const rates* changed;

static VAStatus render_misc(VADisplay d, VAContextID c, VAEncMiscParameterType type, const void* data, uint32_t size) {
    union { VAEncMiscParameterBuffer head; uint8_t bytes[sizeof(VAEncMiscParameterBuffer) + 128]; } b = {.head = {.type = type}};
    if (size > 128u) return VA_STATUS_ERROR_INVALID_PARAMETER;
    memcpy(b.head.data, data, size);
    VABufferID id;
    VAStatus r = vaCreateBuffer(d, c, VAEncMiscParameterBufferType, (unsigned int)(sizeof(VAEncMiscParameterBuffer) + size), 1, &b, &id);
    if (r != VA_STATUS_SUCCESS) return r;
    r = vaRenderPicture(d, c, &id, 1);
    vaDestroyBuffer(d, id);
    return r;
}

/* after FFmpeg's own parameters, which on an IDR picture have the rates it opened with; the values as in its vaapi_encode.c */
VAStatus vaEndPicture(VADisplay d, VAContextID c) {
    static VAStatus (*next)(VADisplay, VAContextID);
    if (next == NULL) next = (VAStatus (*)(VADisplay, VAContextID))dlsym(RTLD_NEXT, "vaEndPicture");
    if (changed != NULL) {
        const VAEncMiscParameterRateControl rc = {.bits_per_second = changed->bitrate, .target_percentage = 100, .window_size = 1000,
                                                  .ICQ_quality_factor = 1, .rc_flags.bits.mb_rate_control = 2};
        const VAEncMiscParameterHRD hrd = {.initial_buffer_fullness = (uint32_t)((uint64_t)changed->bitrate * 3 / 4), .buffer_size = changed->bitrate};
        int32_t num, den;
        av_reduce(&num, &den, changed->rate_num, changed->rate_den, 65535);
        const VAEncMiscParameterFrameRate fr = {.framerate = (uint32_t)den << 16 | (uint32_t)num};
        if (render_misc(d, c, VAEncMiscParameterTypeRateControl, &rc, sizeof rc) != VA_STATUS_SUCCESS
                || render_misc(d, c, VAEncMiscParameterTypeHRD, &hrd, sizeof hrd) != VA_STATUS_SUCCESS
                || render_misc(d, c, VAEncMiscParameterTypeFrameRate, &fr, sizeof fr) != VA_STATUS_SUCCESS)
            LOG("the driver takes no new rates\n");
    }
    return next(d, c);
}

static void close_encoder(session* s) {
    avcodec_free_context(&s->ctx);
    av_buffer_unref(&s->frames);
}

static rates picture_rates(const ahl_vaapi_msg* m) {
    return (rates){m->bitrate, m->rate_num && m->rate_den ? m->rate_num : 30u, m->rate_num && m->rate_den ? m->rate_den : 1u};
}

static int32_t open_encoder(session* s, const ahl_vaapi_msg* m) {
    const AVCodec* c = avcodec_find_encoder_by_name(encoders[s->kind].encoder);
    if (c == NULL || (s->ctx = avcodec_alloc_context3(c)) == NULL) return -ENOSYS;
    if ((s->frames = av_hwframe_ctx_alloc(device)) == NULL) return -ENOMEM;
    AVHWFramesContext* fc = (AVHWFramesContext*)s->frames->data;
    fc->format = AV_PIX_FMT_VAAPI; fc->sw_format = AV_PIX_FMT_NV12; fc->width = (int32_t)m->width; fc->height = (int32_t)m->height;
    if (av_hwframe_ctx_init(s->frames) < 0) return -EINVAL;
    AVCodecContext* x = s->ctx;
    x->width = (int32_t)m->width; x->height = (int32_t)m->height;
    x->pix_fmt = AV_PIX_FMT_VAAPI; x->hw_frames_ctx = av_buffer_ref(s->frames);
    s->opened = picture_rates(m);
    x->framerate = (AVRational){(int32_t)s->opened.rate_num, (int32_t)s->opened.rate_den};
    x->time_base = av_inv_q(x->framerate);   /* the tags count pictures */
    x->max_b_frames = 0;                     /* as AOSP's software encoders by default: every packet in input order */
    x->gop_size = m->gop ? (int32_t)m->gop : 1 << 20;   /* 0: only the first a sync frame */
    x->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;   /* the headers apart, the codec specific data of the format */
    /* the profile by its profile_idc (H.264: 66 constrained baseline, 77 main, 100 high; HEVC: 1 main) */
    x->profile = s->kind == AHL_VAAPI_HEVC ? AV_PROFILE_HEVC_MAIN
               : m->profile == 100u ? AV_PROFILE_H264_HIGH : m->profile == 77u ? AV_PROFILE_H264_MAIN
               : AV_PROFILE_H264_CONSTRAINED_BASELINE;
    if (m->level != 0) x->level = (int32_t)m->level;
    static const char* const modes[] = {[AHL_VAAPI_RATE_VBR] = "VBR", [AHL_VAAPI_RATE_CBR] = "CBR", [AHL_VAAPI_RATE_CQP] = "CQP"};
    av_opt_set(x->priv_data, "rc_mode", modes[m->rate <= AHL_VAAPI_RATE_CQP ? m->rate : AHL_VAAPI_RATE_VBR], 0);
    if (m->rate == AHL_VAAPI_RATE_CQP) av_opt_set_int(x->priv_data, "qp", m->qp ? m->qp : 26, 0);
    else { x->bit_rate = m->bitrate; x->rc_max_rate = m->bitrate; }
    av_opt_set_int(x->priv_data, "async_depth", 1, 0);   /* each picture's packet before the next picture */
    x->color_primaries = (enum AVColorPrimaries)m->primaries;
    x->color_trc = (enum AVColorTransferCharacteristic)m->transfer;
    x->colorspace = (enum AVColorSpace)m->matrix;
    x->color_range = (enum AVColorRange)m->range;
    if (avcodec_open2(x, c, NULL) < 0) return -EINVAL;
    LOG("encoder %s %ux%u %u/%u fps, gop %d, %s %u bit/s, profile %d\n", c->name, m->width, m->height, x->framerate.num,
        x->framerate.den, x->gop_size, modes[m->rate <= AHL_VAAPI_RATE_CQP ? m->rate : 0], m->bitrate, x->profile);
    return 0;
}

static int32_t send_packet(session* s, const uint8_t* data, uint32_t n, uint64_t tag, uint32_t flags) {
    const int32_t fd = memfd_create("ahl-vaapi-packet", MFD_CLOEXEC);
    if (fd < 0) return -ENOMEM;
    int32_t r = 0;
    for (uint32_t done_bytes = 0; done_bytes < n && r == 0;) {
        const ssize_t w = write(fd, data + done_bytes, n - done_bytes);
        if (w <= 0) r = -EIO; else done_bytes += (uint32_t)w;
    }
    ahl_vaapi_msg p = {.type = AHL_VAAPI_PACKET, .tag = tag, .size = n, .flags = flags};
    if (r == 0 && send_msg(s->sock, &p, fd) != 0) r = -EPIPE;
    close(fd);
    return r;
}

static int32_t send_packets(session* s) {
    AVPacket* p = av_packet_alloc();
    if (p == NULL) return -ENOMEM;
    int32_t r;
    while ((r = avcodec_receive_packet(s->ctx, p)) == 0) {
        r = send_packet(s, p->data, (uint32_t)p->size, (uint64_t)p->pts, (p->flags & AV_PKT_FLAG_KEY) ? AHL_VAAPI_FLAG_PACKET_KEY : 0u);
        av_packet_unref(p);
        if (r != 0) break;
    }
    av_packet_free(&p);
    return r == AVERROR(EAGAIN) || r == AVERROR_EOF ? 0 : r < 0 && r > -4096 ? r : -EIO;
}

static int32_t input_format(uint32_t fourcc, uint32_t* va_fourcc, uint32_t* rt, uint32_t* n, uint32_t layers[3]) {
    switch (fourcc) {
    case AHL_VAAPI_FOURCC_NV12: *va_fourcc = VA_FOURCC_NV12; *rt = VA_RT_FORMAT_YUV420; *n = 2; layers[0] = DRM_R8; layers[1] = DRM_GR88; return 0;
    case AHL_VAAPI_FOURCC_YUV420:   /* Y, Cb, Cr */
        *va_fourcc = VA_FOURCC_I420; *rt = VA_RT_FORMAT_YUV420; *n = 3; layers[0] = layers[1] = layers[2] = DRM_R8; return 0;
    case AHL_VAAPI_FOURCC_ABGR8888: *va_fourcc = VA_FOURCC_RGBA; *rt = VA_RT_FORMAT_RGB32; *n = 1; layers[0] = fourcc; return 0;
    case AHL_VAAPI_FOURCC_XBGR8888: *va_fourcc = VA_FOURCC_RGBX; *rt = VA_RT_FORMAT_RGB32; *n = 1; layers[0] = fourcc; return 0;
    default: return -EINVAL;
    }
}

static int32_t encode(session* s, const ahl_vaapi_msg* m, int32_t fd) {
    int32_t r = 0;
    if (fd >= 0) {
        if (s->ended) return -ESTALE;
        uint32_t va_fourcc, rt, n, layers[3];
        if ((r = input_format(m->fourcc, &va_fourcc, &rt, &n, layers)) != 0) return r;
        if (s->ctx == NULL) {
            if ((r = open_encoder(s, m)) != 0) { close_encoder(s); return r; }
            if ((r = send_packet(s, s->ctx->extradata, (uint32_t)s->ctx->extradata_size, m->tag, AHL_VAAPI_FLAG_PACKET_CONFIG)) != 0) return r;
        }
        /* its surfaces have the first picture's size */
        if ((int64_t)m->width != s->ctx->width || (int64_t)m->height != s->ctx->height) return -EINVAL;
        AVFrame* f = av_frame_alloc();
        if (f == NULL || av_hwframe_get_buffer(s->frames, f, 0) < 0) { av_frame_free(&f); return -ENOMEM; }
        VASurfaceID src;
        if ((r = import_surface(fd, va_fourcc, rt, m->width, m->height, n, layers, m->offset, m->pitch, &src)) == 0) {
            r = vpp_copy(s, src, (VASurfaceID)(uintptr_t)f->data[3], m->width, m->height);
            vaDestroySurfaces(display(), &src, 1);
        }
        f->pts = (int64_t)m->tag;
        f->pict_type = (m->flags & AHL_VAAPI_FLAG_SYNC) ? AV_PICTURE_TYPE_I : AV_PICTURE_TYPE_NONE;   /* forced: an IDR */
        const rates now = picture_rates(m);
        if (m->rate != AHL_VAAPI_RATE_CQP && memcmp(&now, &s->opened, sizeof now) != 0) s->adjusted = 1;
        if (s->adjusted) changed = &now;
        if (r == 0 && avcodec_send_frame(s->ctx, f) < 0) r = -EIO;
        av_frame_free(&f);
        if (r == 0) r = send_packets(s);
        changed = NULL;
        if (r != 0) return r;
    }
    if ((m->flags & AHL_VAAPI_FLAG_EOS) && s->ctx != NULL) {
        if (avcodec_send_frame(s->ctx, NULL) < 0) return -EIO;
        if ((r = send_packets(s)) != 0) return r;
        close_encoder(s);
        s->ended = 1;   /* a new stream is a new session */
    }
    return 0;
}

static void* serve_session(void* arg) {
    session* s = arg;
    ahl_vaapi_msg m;
    int32_t fd;
    while (recv_msg(s->sock, &m, &fd) == 0) {
        int32_t r = 0;
        switch (m.type) {
        case AHL_VAAPI_INPUT:
            if (s->in != NULL) munmap(s->in, s->in_size);
            s->in = fd < 0 ? MAP_FAILED : mmap(NULL, m.size, PROT_READ, MAP_SHARED, fd, 0);
            if (s->in == MAP_FAILED) { s->in = NULL; s->in_size = 0; } else s->in_size = m.size;
            break;
        case AHL_VAAPI_DECODE:
            r = s->encoder ? -EINVAL : decode(s, &m);
            if (done(s->sock, r) != 0) goto end;
            break;
        case AHL_VAAPI_OUTPUT:
            if (fd < 0) { if (m.id < MAX_PICTURES) av_frame_free(&s->pictures[m.id]); break; }
            r = output(s, &m, fd);
            if (done(s->sock, r) != 0) goto end;
            break;
        case AHL_VAAPI_ENCODE:
            r = s->encoder ? encode(s, &m, fd) : -EINVAL;
            if (r != 0) LOG("encode: %s\n", strerror(-r));
            if (done(s->sock, r) != 0) goto end;
            break;
        case AHL_VAAPI_FLUSH:
            if (s->encoder) { s->ended = s->ended || s->ctx != NULL; close_encoder(s); }
            else { drop_pictures(s); avcodec_flush_buffers(s->ctx); }
            if (done(s->sock, 0) != 0) goto end;
            break;
        default:
            LOG("session: unknown message %u\n", m.type);
            goto end;
        }
        if (fd >= 0) close(fd);
    }
end:
    if (fd >= 0) close(fd);
    drop_pictures(s);
    if (s->vpp != VA_INVALID_ID) { vaDestroyContext(display(), s->vpp); vaDestroyConfig(display(), s->vpp_config); }
    close_encoder(s);
    if (s->kept != VA_INVALID_ID) vaDestroyContext(display(), s->kept);
    if (s->in != NULL) munmap(s->in, s->in_size);
    close(s->sock);
    free(s);
    return NULL;
}

static _Atomic uint32_t decoder_sessions;   /* the decoder sessions (threads) of this process */

static void* serve_decoder(void* arg) {
    serve_session(arg);
    atomic_fetch_sub(&decoder_sessions, 1u);
    return NULL;
}

static pthread_mutex_t encoders_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t encoder_ended = PTHREAD_COND_INITIALIZER;
static uint32_t encoder_instances;

static void encoder_gone(void) {
    pthread_mutex_lock(&encoders_lock);
    encoder_instances--;
    pthread_cond_signal(&encoder_ended);
    pthread_mutex_unlock(&encoders_lock);
}

static uint32_t encoders_running(void) {
    pthread_mutex_lock(&encoders_lock);
    const uint32_t n = encoder_instances;
    pthread_mutex_unlock(&encoders_lock);
    return n;
}

static void* reap(void* pid) {
    waitpid((pid_t)(intptr_t)pid, NULL, 0);
    encoder_gone();
    return NULL;
}

static int32_t spawn_encoder(uint32_t kind, int32_t sv1) {
    /* the HAL opens no more than AHL_VAAPI_MAX_ENCODERS: if all are taken, one it closed is still ending */
    struct timespec end;
    clock_gettime(CLOCK_REALTIME, &end);
    end.tv_sec += 2;
    int32_t w = 0;
    pthread_mutex_lock(&encoders_lock);
    while (encoder_instances >= AHL_VAAPI_MAX_ENCODERS && w == 0) w = pthread_cond_timedwait(&encoder_ended, &encoders_lock, &end);
    const int32_t full = encoder_instances >= AHL_VAAPI_MAX_ENCODERS;
    if (!full) encoder_instances++;
    pthread_mutex_unlock(&encoders_lock);
    if (full) return -ENOSPC;
    char k[12], parent[12];
    snprintf(k, sizeof k, "%u", kind);
    snprintf(parent, sizeof parent, "%d", (int)getpid());
    char* const args[] = {"ahl_vaapi_codec", "--encoder", k, parent, NULL};
    posix_spawn_file_actions_t fa;
    posix_spawn_file_actions_init(&fa);
    posix_spawn_file_actions_adddup2(&fa, sv1, AHL_VAAPI_SESSION_FD);   /* not close-on-exec there */
    pid_t pid;
    const int32_t e = posix_spawn(&pid, "/proc/self/exe", &fa, NULL, args, environ);
    posix_spawn_file_actions_destroy(&fa);
    pthread_t t;
    if (e == 0 && pthread_create(&t, NULL, reap, (void*)(intptr_t)pid) == 0) { pthread_detach(t); return 0; }
    if (e == 0) { kill(pid, SIGKILL); waitpid(pid, NULL, 0); }
    encoder_gone();
    LOG("no encoder instance: %s\n", strerror(e != 0 ? e : EAGAIN));
    return e != 0 ? -e : -EAGAIN;
}

static int32_t open_session(uint32_t kind, int32_t encoder, int32_t* out) {
    const uint32_t mask = probe();   /* a codec process' first message may be an OPEN: the HAL probed an earlier one */
    if (kind >= AHL_VAAPI_KINDS || device == NULL || !(mask & (1u << ((encoder ? AHL_VAAPI_ENCODES : 0) + kind)))) return -ENOSYS;
    int32_t sv[2];
    if (socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, sv) != 0) return -errno;
    if (encoder) {
        const int32_t r = spawn_encoder(kind, sv[1]);
        close(sv[1]);
        if (r != 0) { close(sv[0]); return r; }
        *out = sv[0];
        return 0;
    }
    session* s = calloc(1, sizeof *s);
    s->sock = sv[1]; s->kind = kind; s->vpp = s->kept = VA_INVALID_ID;
    int32_t r = open_decoder(s);
    pthread_t t;
    atomic_fetch_add(&decoder_sessions, 1u);
    if (r == 0 && pthread_create(&t, NULL, serve_decoder, s) == 0) { pthread_detach(t); *out = sv[0]; return 0; }
    atomic_fetch_sub(&decoder_sessions, 1u);
    avcodec_free_context(&s->ctx); free(s); close(sv[0]); close(sv[1]);
    return r != 0 ? r : -EAGAIN;
}

/* serves the control socket until the HAL closes it or this process was idle; it ends only between two messages, so later ones wait for the next codec process */
static void serve(int32_t control) {
    ahl_vaapi_msg m;
    int32_t fd, idle = 0;
    for (;;) {
        struct pollfd p = {.fd = control, .events = POLLIN};
        const int32_t n = poll(&p, 1, AHL_VAAPI_IDLE_MS);
        if (n < 0 && errno == EINTR) continue;
        if (n == 0) {
            if (atomic_load(&decoder_sessions) != 0u || encoders_running() != 0u) { idle = 0; continue; }
            if (!idle) { idle = 1; continue; }   /* a session may have ended just now */
            LOG("idle: ends\n");
            return;
        }
        idle = 0;
        if (recv_msg(control, &m, &fd) != 0) return;
        if (fd >= 0) close(fd);
        ahl_vaapi_msg reply = {.type = AHL_VAAPI_DONE, .tag = m.tag};
        int32_t session_fd = -1;
        if (m.type == AHL_VAAPI_PROBE) reply.status = (int32_t)probe();
        else if (m.type == AHL_VAAPI_LIMITS)
            reply.status = m.status >= 0 && m.status < AHL_VAAPI_KINDS && (probe() & (1u << (AHL_VAAPI_ENCODES + (uint32_t)m.status)))
                         ? encode_limits(encoders[m.status].profile, &reply) : -EINVAL;
        else if (m.type == AHL_VAAPI_OPEN)
            reply.status = open_session((uint32_t)m.status, (m.flags & AHL_VAAPI_FLAG_OPEN_ENCODER) != 0, &session_fd);
        else reply.status = -EINVAL;
        const int32_t r = send_msg(control, &reply, session_fd);
        if (session_fd >= 0) close(session_fd);
        if (r != 0) break;
    }
}

/* an encoder instance: the session at AHL_VAAPI_SESSION_FD on its own VA-API device; ends with the socket or the helper */
static int32_t encoder_main(uint32_t kind, pid_t parent) {
    prctl(PR_SET_PDEATHSIG, SIGKILL);
    if (getppid() != parent) return 0;
    if (kind >= AHL_VAAPI_KINDS || !(probe() & (1u << (AHL_VAAPI_ENCODES + kind)))) return 1;
    session* s = calloc(1, sizeof *s);
    if (s == NULL) return 1;
    s->sock = AHL_VAAPI_SESSION_FD; s->kind = kind; s->encoder = 1; s->vpp = s->kept = VA_INVALID_ID;
    serve_session(s);   /* an encoder opens with its first picture's settings */
    return 0;
}

int main(int argc, char** argv) {
    if (argc == 4 && strcmp(argv[1], "--encoder") == 0) {
        syscall(SYS_close_range, AHL_VAAPI_SESSION_FD + 1, ~0u, 0);   /* what the libraries of the process before left open (musl has no closefrom for posix_spawn) */
        return encoder_main((uint32_t)atoi(argv[2]), (pid_t)atoi(argv[3]));
    }
    if (argc != 3) { fprintf(stderr, "usage: ahl_vaapi_codec FD PARENT\n"); return 2; }
    const int32_t control = atoi(argv[1]);
    prctl(PR_SET_PDEATHSIG, SIGKILL);   /* ends with the helper */
    if (getppid() != (pid_t)atoi(argv[2])) return 0;
    fcntl(control, F_SETFD, FD_CLOEXEC);   /* not for the encoder instances */
    serve(control);
    return 0;
}

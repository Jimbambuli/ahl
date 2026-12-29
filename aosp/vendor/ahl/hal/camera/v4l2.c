/*
 * libahl_v4l2: the V4L2 capture devices of AHL's camera HAL (the cameras are the desktop's, through PipeWire).
 *
 * AOSP's external camera HAL (hardware/interfaces/camera/provider/default, device/default) runs unchanged. It finds its
 * cameras as V4L2 capture devices /dev/videoN (a scan of /dev and inotify for those that come and go) and reads them with
 * the V4L2 calls of a USB camera's driver. On a device the kernel provides both; here this library does, loaded into the
 * HAL's process (LD_PRELOAD, ahl sandbox hal):
 *  - a camera of the desktop, named by the camera helper (rust/camera, protocol ahl_camera.h), is a file /dev/videoN
 *    in the HAL's own /dev, made when the camera appears and removed when it goes;
 *  - ioctl() on such a file is answered here as a capture driver answers it: one format, Motion-JPEG (the format the HAL
 *    reads), with the camera's sizes and frame rates, memory-mapped buffers and a stream;
 *  - the buffers are parts of the file itself, so the HAL's mmap() of the device at a buffer's offset is the kernel's own:
 *    the helper, which gets the file's descriptor with the stream's start, writes the frames there.
 * Every other ioctl() goes to the kernel.
 *
 * A camera's format, buffers and stream belong to the open file that set them up, as with a driver: another open file of
 * the device gets EBUSY, and they end with that file. Nothing tells this library of a close(); it knows the owning file by
 * its position, which is the open file's own and of no other use on a device (owner_mark), and sees that it is closed at
 * the next call on the camera: until then a stream of a file closed without VIDIOC_STREAMOFF goes on (the HAL stops its
 * stream before it closes).
 *
 * A device on the back or the front names that as the driver of a camera built into a device does, in the read-only
 * control V4L2_CID_CAMERA_ORIENTATION; an external camera has no such control (as a USB camera's driver has none).
 * The devices of one camera have the same bus_info. What a
 * kernel driver has and this has not: the other controls, poll().
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>
#include <linux/version.h>
#include <linux/videodev2.h>
#include <log/log.h>

#include "ahl_camera.h"

#undef LOG_TAG
#define LOG_TAG "ahl_v4l2"

enum { BUF_CALLER = 0, BUF_QUEUED = 1, BUF_FILLED = 2 };

struct mode { uint32_t width, height, fps_num, fps_den; };
struct frame { uint32_t index, size, sequence; uint64_t timestamp; };

struct camera {
    bool present;                /* between READY and REMOVED: its file is in /dev */
    dev_t dev; ino_t ino;        /* its file, also after REMOVED: descriptors of a camera that is gone answer ENODEV */
    char name[32];
    uint32_t location;           /* enum ahl_camera_location */
    uint32_t hardware;           /* the camera it is a device of */
    struct mode modes[AHL_CAMERA_MODES];
    uint32_t n_modes;
    uint32_t width, height, fps_num, fps_den;   /* the format (VIDIOC_S_FMT, VIDIOC_S_PARM); width 0: none set */
    uint32_t n_buffers, buffer_size;            /* VIDIOC_REQBUFS */
    bool streaming;
    bool refused;                               /* the user refused the camera for this format's stream (until VIDIOC_S_FMT) */
    int32_t owner_fd; off_t owner_mark;         /* the open file the format, the buffers and the stream belong to: a descriptor of
                                                   it and its position; mark 0: none */
    uint8_t state[AHL_CAMERA_BUFFERS];
    struct frame filled[AHL_CAMERA_BUFFERS];    /* the frames to dequeue, oldest first */
    uint32_t n_filled, sequence;
};

static struct camera cameras[AHL_CAMERA_MAX];
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;        /* cameras, calls */
static pthread_cond_t changed = PTHREAD_COND_INITIALIZER;
/* one request at a time per device: the user's consent to one keeps no other waiting */
static struct { pthread_mutex_t lock; bool answered; int32_t status; } calls[AHL_CAMERA_MAX] = {
    [0 ... AHL_CAMERA_MAX - 1] = {.lock = PTHREAD_MUTEX_INITIALIZER}};
static bool started;

static void node_path(char* path, size_t size, uint32_t camera) { snprintf(path, size, "/dev/video%u", camera); }

static void remove_camera(struct camera* c, uint32_t camera) {   /* with lock */
    if (c->present) {
        char path[32];
        node_path(path, sizeof path, camera);
        unlink(path);
    }
    c->present = false; c->streaming = false; c->n_filled = 0;
}

static bool send_msg(const struct ahl_camera_msg* m, int32_t fd) {
    struct iovec iov = {.iov_base = (void*)m, .iov_len = sizeof *m};
    union { char buf[CMSG_SPACE(sizeof(int32_t))]; struct cmsghdr align; } u;
    struct msghdr h = {.msg_iov = &iov, .msg_iovlen = 1};
    if (fd >= 0) {
        memset(&u, 0, sizeof u);
        h.msg_control = u.buf; h.msg_controllen = sizeof u.buf;
        struct cmsghdr* c = CMSG_FIRSTHDR(&h);
        c->cmsg_level = SOL_SOCKET; c->cmsg_type = SCM_RIGHTS; c->cmsg_len = CMSG_LEN(sizeof(int32_t));
        memcpy(CMSG_DATA(c), &fd, sizeof(int32_t));
    }
    return TEMP_FAILURE_RETRY(sendmsg(AHL_CAMERA_FD, &h, MSG_NOSIGNAL)) == (ssize_t)sizeof *m;
}

/* A request and its answer: the helper's status (0 or a negative errno). Without lock. */
static int32_t call(const struct ahl_camera_msg* m, int32_t fd) {
    int32_t status = -ENODEV;
    pthread_mutex_lock(&calls[m->camera].lock);
    pthread_mutex_lock(&lock);
    calls[m->camera].answered = false;
    if (send_msg(m, fd)) {
        while (!calls[m->camera].answered) pthread_cond_wait(&changed, &lock);
        status = calls[m->camera].status;
    }
    pthread_mutex_unlock(&lock);
    pthread_mutex_unlock(&calls[m->camera].lock);
    return status;
}

static void* reader(void* unused) {
    (void)unused;
    struct ahl_camera_msg m;
    for (;;) {
        const ssize_t n = TEMP_FAILURE_RETRY(recv(AHL_CAMERA_FD, &m, sizeof m, 0));
        if (n != (ssize_t)sizeof m) break;
        pthread_mutex_lock(&lock);
        struct camera* c = m.camera < AHL_CAMERA_MAX ? &cameras[m.camera] : NULL;
        switch (m.type) {
            case AHL_CAMERA_ADDED:
                if (c == NULL) break;
                remove_camera(c, m.camera);
                memset(c, 0, sizeof *c);
                memcpy(c->name, m.name, sizeof c->name); c->name[sizeof c->name - 1] = 0;
                c->location = m.location; c->hardware = m.index;
                break;
            case AHL_CAMERA_MODE:
                if (c != NULL && !c->present && c->n_modes < AHL_CAMERA_MODES && m.width != 0 && m.height != 0 && m.fps_num != 0 && m.fps_den != 0)
                    c->modes[c->n_modes++] = (struct mode){m.width, m.height, m.fps_num, m.fps_den};
                break;
            case AHL_CAMERA_READY: {
                if (c == NULL || c->present || c->n_modes == 0) break;
                char path[32];
                node_path(path, sizeof path, m.camera);
                unlink(path);
                struct stat st;
                const int32_t fd = open(path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
                if (fd < 0 || fstat(fd, &st) != 0) ALOGE("%s: %s", path, strerror(errno));
                else { c->dev = st.st_dev; c->ino = st.st_ino; c->present = true; ALOGI("%s: %s, %u modes", path, c->name, c->n_modes); }
                if (fd >= 0) close(fd);
                break;
            }
            case AHL_CAMERA_REMOVED:
                if (c != NULL) { ALOGI("/dev/video%u: gone", m.camera); remove_camera(c, m.camera); }
                break;
            case AHL_CAMERA_FRAME:
                if (c != NULL && c->present && c->streaming && m.index < c->n_buffers && c->state[m.index] == BUF_QUEUED && m.size <= c->buffer_size) {
                    c->state[m.index] = BUF_FILLED;
                    c->filled[c->n_filled++] = (struct frame){m.index, m.size, c->sequence++, m.timestamp};
                }
                break;
            case AHL_CAMERA_DONE:
                if (c != NULL) { calls[m.camera].status = m.status; calls[m.camera].answered = true; }
                break;
            default:
                break;
        }
        pthread_cond_broadcast(&changed);
        pthread_mutex_unlock(&lock);
    }
    pthread_mutex_lock(&lock);
    for (uint32_t i = 0; i < AHL_CAMERA_MAX; i++) remove_camera(&cameras[i], i);
    ALOGE("the camera helper ended");
    _exit(1);   /* the broker starts both again */
}

__attribute__((constructor)) static void start(void) {
    int32_t type = 0;
    socklen_t len = sizeof type;
    if (getsockopt(AHL_CAMERA_FD, SOL_SOCKET, SO_TYPE, &type, &len) != 0 || type != SOCK_SEQPACKET) return;   /* no helper: no cameras */
    fcntl(AHL_CAMERA_FD, F_SETFD, FD_CLOEXEC);
    pthread_t t;
    if (pthread_create(&t, NULL, reader, NULL) != 0) return;
    pthread_setname_np(t, "ahl_v4l2");
    pthread_detach(t);
    started = true;
}

/* the camera whose file fd is, or NULL; with lock */
static struct camera* device_of(int32_t fd) {
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode)) return NULL;
    for (uint32_t i = 0; i < AHL_CAMERA_MAX; i++)
        if (cameras[i].ino != 0 && cameras[i].ino == st.st_ino && cameras[i].dev == st.st_dev) return &cameras[i];
    return NULL;
}

static void release(struct camera* c) {   /* with lock: no stream, no buffers, no owner; the format stays the device's */
    c->streaming = false; c->refused = false; c->n_buffers = 0; c->n_filled = 0; c->owner_mark = 0;
    memset(c->state, BUF_CALLER, sizeof c->state);
    pthread_cond_broadcast(&changed);
}

/* The open file fd is the one the camera's stream state belongs to, taking it if it belongs to none; with lock */
static bool owns(struct camera* c, int32_t fd) {
    static off_t marks = (off_t)1 << 40;
    if (c->owner_mark != 0) return lseek(fd, 0, SEEK_CUR) == c->owner_mark;
    c->owner_fd = fd; c->owner_mark = ++marks;
    return lseek(fd, c->owner_mark, SEEK_SET) == c->owner_mark;
}

static bool first_of_size(const struct camera* c, uint32_t j) {
    for (uint32_t k = 0; k < j; k++)
        if (c->modes[k].width == c->modes[j].width && c->modes[k].height == c->modes[j].height) return false;
    return true;
}

/* the mode of the size whose rate is nearest to num/den (no rate asked for with num 0: its fastest), or NULL */
static const struct mode* mode_for(const struct camera* c, uint32_t width, uint32_t height, uint32_t num, uint32_t den) {
    const struct mode* best = NULL;
    double best_distance = 0;
    for (uint32_t j = 0; j < c->n_modes; j++) {
        const struct mode* m = &c->modes[j];
        if (m->width != width || m->height != height) continue;
        const double fps = (double)m->fps_num / m->fps_den;
        const double distance = num == 0 ? -fps : (fps > (double)num / den ? fps - (double)num / den : (double)num / den - fps);
        if (best == NULL || distance < best_distance) { best = m; best_distance = distance; }
    }
    return best;
}

static void fill_buffer(const struct camera* c, struct v4l2_buffer* b, uint32_t index) {
    b->index = index;
    b->type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    b->memory = V4L2_MEMORY_MMAP;
    b->field = V4L2_FIELD_NONE;
    b->flags = V4L2_BUF_FLAG_TIMESTAMP_MONOTONIC | (c->state[index] == BUF_QUEUED ? V4L2_BUF_FLAG_QUEUED : 0) |
               (c->state[index] == BUF_FILLED ? V4L2_BUF_FLAG_DONE : 0);
    b->m.offset = index * c->buffer_size;
    b->length = c->buffer_size;
}

static int32_t fail(int32_t error) { errno = error; return -1; }

/* A V4L2 call on a camera's file; with lock, which it gives up while it waits */
static int32_t device_ioctl(struct camera* c, int32_t fd, uint32_t request, void* arg) {
    const uint32_t camera = (uint32_t)(c - cameras);
    if (!c->present) return fail(ENODEV);
    switch (request) {
        case VIDIOC_QUERYCAP: {
            struct v4l2_capability* cap = arg;
            memset(cap, 0, sizeof *cap);
            strlcpy((char*)cap->driver, "ahl_camera", sizeof cap->driver);
            strlcpy((char*)cap->card, c->name, sizeof cap->card);
            snprintf((char*)cap->bus_info, sizeof cap->bus_info, "pipewire:%u", c->hardware);   /* the same for the devices of one camera */
            cap->version = LINUX_VERSION_CODE;
            cap->device_caps = V4L2_CAP_VIDEO_CAPTURE | V4L2_CAP_STREAMING;
            cap->capabilities = cap->device_caps | V4L2_CAP_DEVICE_CAPS;
            return 0;
        }
        case VIDIOC_ENUM_FMT: {
            struct v4l2_fmtdesc* f = arg;
            if (f->type != V4L2_BUF_TYPE_VIDEO_CAPTURE || f->index != 0) return fail(EINVAL);
            f->flags = V4L2_FMT_FLAG_COMPRESSED;
            strlcpy((char*)f->description, "Motion-JPEG", sizeof f->description);
            f->pixelformat = V4L2_PIX_FMT_MJPEG;
            return 0;
        }
        case VIDIOC_ENUM_FRAMESIZES: {
            struct v4l2_frmsizeenum* s = arg;
            if (s->pixel_format != V4L2_PIX_FMT_MJPEG) return fail(EINVAL);
            uint32_t n = 0;
            for (uint32_t j = 0; j < c->n_modes; j++) {
                if (!first_of_size(c, j)) continue;
                if (n++ != s->index) continue;
                s->type = V4L2_FRMSIZE_TYPE_DISCRETE;
                s->discrete.width = c->modes[j].width; s->discrete.height = c->modes[j].height;
                return 0;
            }
            return fail(EINVAL);
        }
        case VIDIOC_ENUM_FRAMEINTERVALS: {
            struct v4l2_frmivalenum* v = arg;
            if (v->pixel_format != V4L2_PIX_FMT_MJPEG) return fail(EINVAL);
            uint32_t n = 0;
            for (uint32_t j = 0; j < c->n_modes; j++) {
                if (c->modes[j].width != v->width || c->modes[j].height != v->height) continue;
                if (n++ != v->index) continue;
                v->type = V4L2_FRMIVAL_TYPE_DISCRETE;
                v->discrete.numerator = c->modes[j].fps_den; v->discrete.denominator = c->modes[j].fps_num;
                return 0;
            }
            return fail(EINVAL);
        }
        case VIDIOC_S_FMT: {
            struct v4l2_format* f = arg;
            if (f->type != V4L2_BUF_TYPE_VIDEO_CAPTURE) return fail(EINVAL);
            if (!owns(c, fd) || c->n_buffers != 0) return fail(EBUSY);
            /* the size asked for, at the rate so far if it is the size so far, else at its fastest; for a size it does not
               have a driver takes its nearest: here the camera's first mode */
            const bool same = f->fmt.pix.width == c->width && f->fmt.pix.height == c->height;
            const struct mode* m = mode_for(c, f->fmt.pix.width, f->fmt.pix.height, same ? c->fps_num : 0, c->fps_den);
            if (m == NULL) m = mode_for(c, c->modes[0].width, c->modes[0].height, 0, 1);
            memset(&f->fmt, 0, sizeof f->fmt);
            f->fmt.pix.width = m->width; f->fmt.pix.height = m->height;
            f->fmt.pix.pixelformat = V4L2_PIX_FMT_MJPEG;
            f->fmt.pix.field = V4L2_FIELD_NONE;
            f->fmt.pix.sizeimage = (m->width * m->height * 2 + 4095) & ~4095u;   /* a frame's bound, as USB cameras name it */
            f->fmt.pix.colorspace = V4L2_COLORSPACE_JPEG;
            c->width = m->width; c->height = m->height; c->fps_num = m->fps_num; c->fps_den = m->fps_den;
            c->buffer_size = f->fmt.pix.sizeimage; c->refused = false;
            return 0;
        }
        case VIDIOC_G_PARM:
        case VIDIOC_S_PARM: {
            struct v4l2_streamparm* p = arg;
            if (p->type != V4L2_BUF_TYPE_VIDEO_CAPTURE) return fail(EINVAL);
            if (c->width == 0) { const struct mode* m = mode_for(c, c->modes[0].width, c->modes[0].height, 0, 1); c->width = m->width; c->height = m->height; c->fps_num = m->fps_num; c->fps_den = m->fps_den; }
            if (request == VIDIOC_S_PARM) {
                if (!owns(c, fd) || c->streaming) return fail(EBUSY);
                const struct v4l2_fract t = p->parm.capture.timeperframe;   /* the time per frame: the rate is its inverse */
                const struct mode* m = mode_for(c, c->width, c->height, t.numerator == 0 ? 0 : t.denominator, t.numerator);
                c->fps_num = m->fps_num; c->fps_den = m->fps_den;
            }
            memset(&p->parm, 0, sizeof p->parm);
            p->parm.capture.capability = V4L2_CAP_TIMEPERFRAME;
            p->parm.capture.timeperframe.numerator = c->fps_den; p->parm.capture.timeperframe.denominator = c->fps_num;
            return 0;
        }
        case VIDIOC_REQBUFS: {
            struct v4l2_requestbuffers* r = arg;
            if (r->type != V4L2_BUF_TYPE_VIDEO_CAPTURE || r->memory != V4L2_MEMORY_MMAP) return fail(EINVAL);
            if (r->count == 0 && c->owner_mark == 0) return 0;
            if (!owns(c, fd) || c->streaming) return fail(EBUSY);
            if (r->count != 0 && c->buffer_size == 0) return fail(EINVAL);   /* no format set */
            const uint32_t count = r->count < AHL_CAMERA_BUFFERS ? r->count : AHL_CAMERA_BUFFERS;
            if (ftruncate(fd, (off_t)count * c->buffer_size) != 0) return fail(ENOMEM);
            release(c);   /* without buffers the device is any open file's again */
            if (count != 0 && !owns(c, fd)) return fail(EBUSY);
            c->n_buffers = count;
            r->count = count; r->capabilities = V4L2_BUF_CAP_SUPPORTS_MMAP;
            return 0;
        }
        case VIDIOC_QUERYBUF: {
            struct v4l2_buffer* b = arg;
            if (b->type != V4L2_BUF_TYPE_VIDEO_CAPTURE || b->index >= c->n_buffers) return fail(EINVAL);
            const uint32_t index = b->index;
            memset(b, 0, sizeof *b);
            fill_buffer(c, b, index);
            return 0;
        }
        case VIDIOC_QBUF: {
            struct v4l2_buffer* b = arg;
            if (c->owner_mark == 0 || !owns(c, fd)) return fail(EBUSY);
            if (b->type != V4L2_BUF_TYPE_VIDEO_CAPTURE || b->memory != V4L2_MEMORY_MMAP || b->index >= c->n_buffers ||
                c->state[b->index] != BUF_CALLER) return fail(EINVAL);
            c->state[b->index] = BUF_QUEUED;
            if (c->streaming) {
                const struct ahl_camera_msg m = {.type = AHL_CAMERA_QUEUE, .camera = camera, .index = b->index};
                if (!send_msg(&m, -1)) return fail(ENODEV);
            }
            fill_buffer(c, b, b->index);
            return 0;
        }
        case VIDIOC_DQBUF: {
            struct v4l2_buffer* b = arg;
            if (b->type != V4L2_BUF_TYPE_VIDEO_CAPTURE || b->memory != V4L2_MEMORY_MMAP) return fail(EINVAL);
            if (c->owner_mark == 0 || !owns(c, fd)) return fail(EBUSY);
            for (;;) {   /* waits for a frame, as a device opened without O_NONBLOCK */
                if (!c->present) return fail(ENODEV);
                if (!c->streaming) return fail(EINVAL);
                if (c->n_filled != 0) break;
                pthread_cond_wait(&changed, &lock);
            }
            const struct frame f = c->filled[0];
            memmove(&c->filled[0], &c->filled[1], --c->n_filled * sizeof c->filled[0]);
            c->state[f.index] = BUF_CALLER;
            memset(b, 0, sizeof *b);
            fill_buffer(c, b, f.index);
            b->bytesused = f.size; b->sequence = f.sequence;
            b->timestamp.tv_sec = (time_t)(f.timestamp / 1000000000u); b->timestamp.tv_usec = (suseconds_t)(f.timestamp % 1000000000u / 1000u);
            return 0;
        }
        case VIDIOC_STREAMON: {
            if (*(const uint32_t*)arg != V4L2_BUF_TYPE_VIDEO_CAPTURE) return fail(EINVAL);
            if (c->owner_mark == 0 || !owns(c, fd)) return fail(EBUSY);
            if (c->streaming) return 0;
            if (c->n_buffers == 0) return fail(EINVAL);
            if (c->refused) return fail(EACCES);
            const struct ahl_camera_msg m = {.type = AHL_CAMERA_START, .camera = camera, .index = c->n_buffers, .size = c->buffer_size,
                    .width = c->width, .height = c->height, .fps_num = c->fps_num, .fps_den = c->fps_den};
            pthread_mutex_unlock(&lock);   /* the helper may ask the user */
            const int32_t status = call(&m, fd);
            pthread_mutex_lock(&lock);
            if (status != 0) { c->refused = status == -EACCES; return fail(-status); }
            if (!c->present) return fail(ENODEV);
            c->streaming = true; c->n_filled = 0; c->sequence = 0;
            for (uint32_t i = 0; i < c->n_buffers; i++) {
                if (c->state[i] == BUF_FILLED) c->state[i] = BUF_QUEUED;
                const struct ahl_camera_msg q = {.type = AHL_CAMERA_QUEUE, .camera = camera, .index = i};
                if (c->state[i] == BUF_QUEUED) send_msg(&q, -1);
            }
            return 0;
        }
        case VIDIOC_STREAMOFF: {
            if (*(const uint32_t*)arg != V4L2_BUF_TYPE_VIDEO_CAPTURE) return fail(EINVAL);
            if (c->owner_mark == 0) return 0;
            if (!owns(c, fd)) return fail(EBUSY);
            const bool was = c->streaming;
            c->streaming = false; c->n_filled = 0;   /* every buffer is the caller's again */
            memset(c->state, BUF_CALLER, sizeof c->state);
            pthread_cond_broadcast(&changed);
            if (was) {
                const struct ahl_camera_msg m = {.type = AHL_CAMERA_STOP, .camera = camera};
                pthread_mutex_unlock(&lock);
                call(&m, -1);
                pthread_mutex_lock(&lock);
            }
            return 0;
        }
        case VIDIOC_QUERYCTRL: {   /* the one control: a menu, read-only, as the kernel's */
            struct v4l2_queryctrl* q = arg;
            if (q->id != V4L2_CID_CAMERA_ORIENTATION || c->location == AHL_CAMERA_EXTERNAL) return fail(EINVAL);
            memset(q, 0, sizeof *q);
            q->id = V4L2_CID_CAMERA_ORIENTATION;
            q->type = V4L2_CTRL_TYPE_MENU;
            strlcpy((char*)q->name, "Camera Orientation", sizeof q->name);
            q->minimum = V4L2_CAMERA_ORIENTATION_FRONT; q->maximum = V4L2_CAMERA_ORIENTATION_EXTERNAL; q->step = 1;
            q->default_value = c->location == AHL_CAMERA_FRONT ? V4L2_CAMERA_ORIENTATION_FRONT : V4L2_CAMERA_ORIENTATION_BACK;
            q->flags = V4L2_CTRL_FLAG_READ_ONLY;
            return 0;
        }
        case VIDIOC_QUERYMENU: {
            static const char* const names[] = {"Front", "Back", "External"};
            struct v4l2_querymenu* q = arg;
            if (q->id != V4L2_CID_CAMERA_ORIENTATION || c->location == AHL_CAMERA_EXTERNAL || q->index > V4L2_CAMERA_ORIENTATION_EXTERNAL) return fail(EINVAL);
            strlcpy((char*)q->name, names[q->index], sizeof q->name);
            q->reserved = 0;
            return 0;
        }
        case VIDIOC_G_CTRL: {
            struct v4l2_control* v = arg;
            if (v->id != V4L2_CID_CAMERA_ORIENTATION || c->location == AHL_CAMERA_EXTERNAL) return fail(EINVAL);
            v->value = c->location == AHL_CAMERA_FRONT ? V4L2_CAMERA_ORIENTATION_FRONT : V4L2_CAMERA_ORIENTATION_BACK;
            return 0;
        }
        default:
            return fail(ENOTTY);   /* no other controls and nothing else of the V4L2 API */
    }
}

int ioctl(int fd, int request, ...) {   /* libc's prototype */
    va_list ap;
    va_start(ap, request);
    void* arg = va_arg(ap, void*);
    va_end(ap);
    if (started && _IOC_TYPE((uint32_t)request) == 'V') {
        pthread_mutex_lock(&lock);
        struct camera* c = device_of(fd);
        if (c != NULL) {
            if (c->owner_mark != 0 && lseek(c->owner_fd, 0, SEEK_CUR) != c->owner_mark) {   /* its owner was closed: released, as at a file's release */
                const bool was = c->streaming;
                release(c);
                if (was) {
                    const struct ahl_camera_msg m = {.type = AHL_CAMERA_STOP, .camera = (uint32_t)(c - cameras)};
                    pthread_mutex_unlock(&lock);
                    call(&m, -1);
                    pthread_mutex_lock(&lock);
                }
            }
            const int32_t r = device_ioctl(c, fd, (uint32_t)request, arg);
            const int32_t e = errno;
            pthread_mutex_unlock(&lock);
            errno = e;
            return r;
        }
        pthread_mutex_unlock(&lock);
    }
    return (int)syscall(SYS_ioctl, fd, request, arg);
}

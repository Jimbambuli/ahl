/*
 * The protocol between the capture device of AHL's camera HAL (v4l2.c: libahl_v4l2 in the HAL's process, bionic) and its
 * camera helper (native/camera.c, glibc: the desktop's cameras, which are nodes of its PipeWire).
 *
 * The HAL is AOSP's external camera HAL, unchanged; it reads cameras from V4L2 capture devices /dev/videoN, which the
 * kernel gives a device. Here libahl_v4l2 gives it these devices: a file /dev/videoN per camera of the desktop and the
 * V4L2 calls on it, with Motion-JPEG frames (the one format the HAL reads) that the helper writes into the buffers of
 * the device, which are parts of that file.
 *
 * A device has a location, as the kernel names where a camera is mounted (V4L2_CID_CAMERA_ORIENTATION): on
 * the back or the front of the device, or external. The desktop's first camera is two devices, /dev/video0 on the back
 * and /dev/video1 on the front (apps ask for a camera by where it faces, and a desktop's camera serves as either); they
 * are one camera (ADDED names the camera a device is of; V4L2: the same bus_info), which streams for one of them at a
 * time (the other's start: -EBUSY). Further cameras are external.
 *
 * The helper starts the HAL (box.sh hal: `ahl_camera FD PROGRAM ARG...`) and hands it one end of a socket pair at fd
 * AHL_CAMERA_FD; it ends with the HAL. The socket is SOCK_SEQPACKET: one ahl_camera_msg per message, a file descriptor in
 * SCM_RIGHTS where the message type says so. Each device sends requests, one at a time, each answered by a DONE of its
 * number; the helper sends its other messages at any time.
 */
#pragma once
#include <stdint.h>

#define AHL_CAMERA_FD 9         /* the HAL's end of the socket */
#define AHL_CAMERA_MAX 16u      /* devices at a time: /dev/video0 ... /dev/video15 */
#define AHL_CAMERA_MODES 256u   /* modes of a camera that are kept */
#define AHL_CAMERA_BUFFERS 32u  /* buffers of a device (VIDIOC_REQBUFS) */

enum ahl_camera_location { AHL_CAMERA_EXTERNAL = 0, AHL_CAMERA_BACK = 1, AHL_CAMERA_FRONT = 2 };

/* camera: the device's number, the N of /dev/videoN */
enum ahl_camera_type {
    /* helper: */
    AHL_CAMERA_ADDED = 1,   /* a device: its number, its name, its location, the number of the camera it is a device of (index).
                               Its modes follow, then READY */
    AHL_CAMERA_MODE = 2,    /* a mode of the camera: width, height and frames per second as fps_num / fps_den */
    AHL_CAMERA_READY = 3,   /* the camera's modes are complete: the device appears */
    AHL_CAMERA_REMOVED = 4, /* the camera is gone: the device disappears, its stream has ended */
    AHL_CAMERA_FRAME = 5,   /* a frame of the camera's stream: size bytes of JPEG in the buffer index, taken at timestamp
                               (ns, CLOCK_MONOTONIC); the buffer is the device's again until it is queued */
    AHL_CAMERA_DONE = 6,    /* the answer to a request: status 0, or a negative errno */
    /* device: */
    AHL_CAMERA_START = 16,  /* the camera streams width x height at fps_num / fps_den into the file (fd): index buffers
                               of size bytes each, one after the other from the file's start. The user's consent to the
                               camera's use is asked for here where the desktop asks for it (-EACCES: refused). Reply DONE */
    AHL_CAMERA_QUEUE = 17,  /* the buffer index is the helper's for a frame; no reply */
    AHL_CAMERA_STOP = 18,   /* the camera's stream ends, every buffer is the device's; reply DONE */
};

struct ahl_camera_msg {
    uint32_t type;
    int32_t status;
    uint32_t camera;
    uint32_t index;
    uint32_t width, height;
    uint32_t fps_num, fps_den;
    uint32_t size;
    uint32_t location;   /* ADDED: enum ahl_camera_location */
    uint64_t timestamp;
    char name[32];   /* ADDED: the camera's name (UTF-8, cut to fit, with a final 0), as V4L2's card name */
};

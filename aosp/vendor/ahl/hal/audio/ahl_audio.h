/*
 * The protocol between AHL's audio HAL (DesktopAudio.cpp in the HAL's process, bionic) and its audio helper (rust/audio_pipewire or rust/audio_pulse, glibc:
 * the desktop's sound server).
 *
 * The helper starts the HAL (ahl sandbox hal: `ahl_audio_pipewire` or `ahl_audio_pulse FD PROGRAM ARG...`) and hands it one end of a socket pair at fd
 * AHL_AUDIO_FD; each ends with the other. The socket is SOCK_SEQPACKET: one struct per message, a request of the HAL
 * (ahl_audio_msg) is answered with REPLY of the same id; DEVICES comes on its own.
 *
 * A stream's sound does not pass the socket. OPEN's reply brings a memfd: ahl_audio_shared and behind it a ring of `size` bytes.
 * The helper's real-time callback, run by the sound server's graph, takes from the ring (playback) or fills it (capture) and
 * wakes the HAL's worker by the futex `wake`: the sound server's clock paces the HAL. Each side trusts no index or size of the other's.
 */
#pragma once
#include <stdint.h>

#define AHL_AUDIO_FD 9            /* the HAL's end of the socket */
#define AHL_AUDIO_MAX_DEVICES 32u
#define AHL_AUDIO_MAX_STREAMS 128u
#define AHL_AUDIO_DATA 4096u      /* where the ring begins in the memfd */

/* interleaved PCM as the HAL's stream has it */
enum { AHL_AUDIO_S16 = 1, AHL_AUDIO_S24_PACKED = 2, AHL_AUDIO_S32 = 3, AHL_AUDIO_F32 = 4 };

enum ahl_audio_type {
    /* HAL: */
    AHL_AUDIO_OPEN = 1,     /* a stream: is_input, rate, channels, format, buffer_frames, app, device; REPLY: stream, size, the memfd */
    AHL_AUDIO_CLOSE = 2,    /* stream */
    AHL_AUDIO_ACTIVE = 3,   /* stream runs (value 1) or pauses (0) */
    AHL_AUDIO_FLUSH = 4,    /* stream: what is buffered is dropped (of a capture stream's ring by the HAL) */
    AHL_AUDIO_CLOCK = 5,    /* REPLY: rate and buffer_frames, the rate and quantum of the sound server's graph */
    /* helper: */
    AHL_AUDIO_REPLY = 16,   /* status: 0 or a negative errno */
    AHL_AUDIO_DEVICES = 17, /* struct ahl_audio_devices: every device there now, whenever that changed */
};

struct ahl_audio_msg {
    uint32_t type;
    uint32_t id;
    int32_t status;
    uint32_t stream;
    uint32_t value;
    uint32_t is_input;
    uint32_t rate, channels, format;
    uint32_t buffer_frames;   /* what the sound server is asked to hold (latency) */
    uint32_t size;
    /* the app the stream is for (an app bus): "UID:PACKAGE", with "\nAPPID\nNAME\nICON" after it where its names on the desktop
     * are known (the stream is then a client of the sound server of its own, named as the app); "" for the shared streams */
    char app[1024];
    /* Android's address of the device Android routes the stream to (as DEVICES has it, or a Bluetooth device's
     * "XX:XX:XX:XX:XX:XX"), whose node the stream then targets; "" (the attached speaker and microphone, an app bus): where the
     * desktop says */
    char device[64];
};

/* The sound server's sinks and sources of a device that comes and goes, as a device's kernel reports a USB audio device or
 * an HDMI sink to Android */
enum { AHL_AUDIO_USB = 1, AHL_AUDIO_USB_HEADSET = 2 /* or headphones */, AHL_AUDIO_HDMI = 3 /* or DisplayPort */ };
struct ahl_audio_device {
    uint8_t is_input;
    uint8_t kind;
    char name[128];          /* its node's */
    char description[128];   /* what the desktop shows */
    char address[64];        /* a USB device's ALSA card and PCM device ("card=C;device=D", as UsbAlsaManager names it; a USB
                                node without its ALSA card is not reported), "hdmi=" and a hash of an HDMI sink's node name */
};
struct ahl_audio_devices {
    uint32_t type;
    uint32_t count;
    struct ahl_audio_device device[AHL_AUDIO_MAX_DEVICES];
};

enum ahl_audio_state {
    AHL_AUDIO_OK = 0,
    AHL_AUDIO_QUIET = 1,    /* capture: the sound server has no source for it, the HAL records silence in time */
    AHL_AUDIO_BROKEN = 2,   /* the stream failed or the sound server ended */
};

/* All fields by __atomic builtins. Indices count bytes and wrap at 2^32; the byte at index i is ring[i % size]. */
struct ahl_audio_shared {
    uint32_t write __attribute__((aligned(64)));   /* moved by the HAL (playback) or the helper (capture) */
    uint32_t read __attribute__((aligned(64)));    /* moved by the other */
    uint32_t wake __attribute__((aligned(64)));    /* counts the graph's cycles and changes of state; the futex */
    uint32_t waiting;                              /* the HAL's worker sleeps on it */
    uint32_t state;                                /* enum ahl_audio_state */
    /* the graph's last cycle, valid if seq is even and the same before and after */
    uint32_t seq __attribute__((aligned(64)));
    uint32_t index;                                /* the helper's index at its end */
    int64_t now_ns;                                /* its time (CLOCK_MONOTONIC), 0: none yet */
    int64_t delay;                                 /* frames between the graph and the device */
    int64_t queued;                                /* frames between the ring and the graph */
};

#ifdef __cplusplus
static_assert(sizeof(struct ahl_audio_shared) <= AHL_AUDIO_DATA);
#else
_Static_assert(sizeof(struct ahl_audio_shared) <= AHL_AUDIO_DATA, "the ring's place");
#endif

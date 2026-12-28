/*
 * What the audio helpers of AHL's audio HAL have in common: the HAL's side (protocol ahl_audio.h). The sound server's side is
 * audio_pipewire.c (ahl_audio_pipewire: PipeWire) or audio_pulse.c (ahl_audio_pulse: PulseAudio); ahl sandbox starts the one the desktop has.
 */
#pragma once
#include <stddef.h>
#include <stdint.h>

#include "ahl_audio.h"

// ---- a stream's ring in shared memory (audio_common.c); the HAL has the other end
struct ring {
    struct ahl_audio_shared* shared;
    uint8_t* data;      // the ring, behind shared
    int32_t memfd;
    uint32_t size;      // bytes of the ring, a power of two
    uint32_t stride;    // bytes per frame
    uint32_t index;     // the helper's own index (atomic: a flush moves it, too); shared has a copy
    uint8_t input;
};
uint8_t ring_open(struct ring* r, const struct ahl_audio_msg* m);   // for the stream m asks for; false: not possible
void ring_close(struct ring* r);
uint32_t ring_put(struct ring* r, const void* from, uint32_t n);    // capture: n bytes (NULL: silence), what does not fit is dropped; those that fit
uint32_t ring_take(struct ring* r, void* to, uint32_t n);           // playback: at most n bytes; those the HAL had written
void ring_flush(struct ring* r);                                    // playback: what the HAL wrote is dropped
void ring_cycle(struct ring* r, int64_t now_ns, int64_t delay, int64_t queued);   // the server's cycle, with the ring's index of the same cycle
void ring_wake(struct ring* r);
void ring_state(struct ring* r, enum ahl_audio_state state);

// ---- the app of a stream on an app bus (ahl_audio_msg.app)
struct app_names {
    char text[512];     // what the others point into
    const char *uid, *package;       // NULL: not an app's
    const char *id, *name, *icon;    // of its desktop entry, NULL: not known
};
void app_names(struct app_names* n, const char* app);

// ---- the devices that come and go (DEVICES)
struct node {
    const char *name, *description, *bt;   // bt: its Bluetooth device's address, "" if none
    int32_t card, pcm;                     // its ALSA card and PCM device, -1: none
    uint8_t is_input, usb, headset, hdmi;
};
void devices_add(struct ahl_audio_devices* all, const struct node* n);   // if it is one Android is told of
void devices_tell(struct ahl_audio_devices* all);                        // to the HAL, if they are others than told before
uint8_t node_is(const struct node* n, const char* device);               // is it the device with Android's address device?

// ---- the sound server's side
struct stream;
extern struct stream* streams[AHL_AUDIO_MAX_STREAMS];   // by the number the HAL has; the server's lock
extern const char* const server_env[];                  // the variables that name the server, the helper's alone; ends with NULL
void server_lock(void);
void server_unlock(void);
uint8_t server_name(void);                                 // its name to stdout (audio_pulse.c alone); false: no answer
int32_t server_clock(uint32_t* quantum, uint32_t* rate);   // 0, or < 0 (-errno)
struct stream* open_stream(const struct ahl_audio_msg* m, const struct ring** ring);   // NULL: no sound server
// with the server's lock held:
void stream_listed(struct stream* s);                      // it is in streams now
void close_stream(struct stream* s);
int32_t set_active(struct stream* s, uint8_t active);
void flush(struct stream* s);

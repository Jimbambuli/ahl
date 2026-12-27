/*
 * The desktop's sound server (PipeWire or PulseAudio) for the HAL, through the audio helper (protocol ahl_audio.h). Without the helper, or without a
 * sound server, no stream opens. The process ends with the helper.
 */
#pragma once

#include <cstdint>
#include <memory>
#include <string>
#include <vector>

#include "ahl_audio.h"

namespace aidl::android::hardware::audio::core::ahl {

// one playback or capture stream of the sound server; used by one thread
class DesktopStream {
  public:
    // rate in Hz, format AHL_AUDIO_*, bufferFrames: what the sound server is asked to hold; app and device as ahl_audio_msg has
    // them; nullptr if the sound server is not reached
    static std::unique_ptr<DesktopStream> open(bool isInput, uint32_t rate, uint32_t channels, uint32_t format,
                                                uint32_t bufferFrames, const std::string& app, const std::string& device);
    ~DesktopStream();
    DesktopStream(const DesktopStream&) = delete;
    DesktopStream& operator=(const DesktopStream&) = delete;

    // playback: frames of buf into the stream, waits while its buffer is full; capture: frames into buf, waits for data.
    // Returns the frames moved, or < 0 (-errno)
    int32_t transfer(void* buf, uint32_t frames);
    // the frames buffered between the HAL and the graph, and the graph's own delay
    int64_t delay() const;
    // the frames between the HAL and the device (playback: written, not yet presented; capture: captured, not yet read) at the
    // graph's last cycle, and that cycle's time (CLOCK_MONOTONIC, ns): 0, or -EAGAIN before the first cycle
    int32_t position(int64_t* pending, int64_t* nowNs) const;
    int32_t setActive(bool active);
    void flush();   // drops what is buffered

  private:
    struct Cycle { uint32_t index; int64_t nowNs, delay, queued; };
    DesktopStream() = default;
    bool lastCycle(Cycle* cycle) const;
    uint32_t filled() const;   // bytes in the ring
    void sleep(uint32_t wake, int64_t ns);

    uint32_t mId = 0;
    bool mIsInput = false;
    uint32_t mRate = 0;
    uint32_t mStride = 0;
    uint32_t mSize = 0;
    uint32_t mIndex = 0;   // the HAL's own, mShared has a copy
    int64_t mQuietNs = 0;   // capture without a source: the time up to which silence was given, 0: none
    ahl_audio_shared* mShared = nullptr;
    uint8_t* mData = nullptr;
};

// the graph's quantum in frames and rate in Hz: 0, or < 0 (-errno) if the sound server is not reached
int32_t desktopClock(uint32_t* quantum, uint32_t* rate);

// waits until the devices that come and go changed since the last call (the first time: until they are known); every one there now
std::vector<ahl_audio_device> waitForDevices();

}  // namespace aidl::android::hardware::audio::core::ahl

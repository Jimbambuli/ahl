#define LOG_TAG "AHAL_StreamDesktop"
#include <android-base/logging.h>
#include <algorithm>
#include <atomic>
#include <cerrno>
#include <cstdio>
#include <cstring>
#include <chrono>
#include <unistd.h>

#include "Broker.h"
#include "StreamDesktop.h"

using aidl::android::hardware::audio::common::SinkMetadata;
using aidl::android::hardware::audio::common::SourceMetadata;
using aidl::android::media::audio::common::AudioDevice;
using aidl::android::media::audio::common::AudioDeviceAddress;
using aidl::android::media::audio::common::AudioDeviceType;
using aidl::android::media::audio::common::AudioFormatType;
using aidl::android::media::audio::common::MicrophoneInfo;
using aidl::android::media::audio::common::PcmType;

namespace aidl::android::hardware::audio::core {

namespace {
std::atomic<bool> gInputMuted{false};

uint32_t desktopFormat(const StreamContext& c) {
    const auto& f = c.getFormat();
    if (f.type != AudioFormatType::PCM) return 0;
    switch (f.pcm) {
        case PcmType::INT_16_BIT: return AHL_AUDIO_S16;
        case PcmType::INT_24_BIT: return AHL_AUDIO_S24_PACKED;
        case PcmType::INT_32_BIT: return AHL_AUDIO_S32;
        case PcmType::FLOAT_32_BIT: return AHL_AUDIO_F32;
        default: return 0;
    }
}

// Where a stream goes at the sound server (ahl_audio.h, OPEN). On a device that came (a USB device, an HDMI sink, a Bluetooth
// headset; a device with a connection): Android's address of it, whose node the stream targets; "" on the attached
// devices (the speaker and microphone, the desktop's default ones, and the app buses).
std::string deviceOf(const std::vector<AudioDevice>& devices) {
    std::string device;
    for (const auto& d : devices) {
        if (d.type.connection.empty()) continue;   // attached (a bus, the speaker, the microphone): no device that came
        switch (d.address.getTag()) {
            case AudioDeviceAddress::Tag::id:
                device = d.address.get<AudioDeviceAddress::Tag::id>();
                break;
            case AudioDeviceAddress::Tag::alsa: {   // as UsbAlsaManager (and ahl_audio_device) write it
                const auto& a = d.address.get<AudioDeviceAddress::Tag::alsa>();
                if (a.size() == 2) device = "card=" + std::to_string(a[0]) + ";device=" + std::to_string(a[1]);
                break;
            }
            case AudioDeviceAddress::Tag::mac: {    // as BlueZ writes it
                const auto& m = d.address.get<AudioDeviceAddress::Tag::mac>();
                if (m.size() != 6) break;
                char a[18];
                snprintf(a, sizeof(a), "%02X:%02X:%02X:%02X:%02X:%02X", m[0], m[1], m[2], m[3], m[4], m[5]);
                device = a;
                break;
            }
            default:
                break;
        }
    }
    return device;
}

// On an app bus: the app the broker routes there now (Broker.h); "" elsewhere
std::string appOf(const std::vector<AudioDevice>& devices) {
    for (const auto& d : devices) {
        if (d.type.type == AudioDeviceType::OUT_BUS && d.address.getTag() == AudioDeviceAddress::Tag::id) {
            return ahl::appOfBus(d.address.get<AudioDeviceAddress::Tag::id>());
        }
    }
    return "";
}

int64_t monotonicNs() {
    return std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
}

uint32_t bytesPerSample(uint32_t format) {
    return format == AHL_AUDIO_S16 ? 2 : format == AHL_AUDIO_S24_PACKED ? 3 : 4;
}
}  // namespace

int32_t soundServerRate() {
    uint32_t quantum = 0, rate = 0;
    if (ahl::desktopClock(&quantum, &rate) != 0) return 0;
    return static_cast<int32_t>(rate);
}

int32_t soundServerPeriodFrames(int32_t sampleRateHz) {
    uint32_t quantum = 0, rate = 0;
    if (sampleRateHz <= 0 || ahl::desktopClock(&quantum, &rate) != 0) return 0;
    return static_cast<int32_t>((static_cast<uint64_t>(quantum) * static_cast<uint32_t>(sampleRateHz) + rate - 1) / rate);
}

void setInputMuted(bool muted) {
    gInputMuted.store(muted);
}

StreamDesktop::StreamDesktop(StreamContext* context, const Metadata& metadata)
    : StreamCommonImpl(context, metadata),
      mIsInput(isInput(metadata)),
      mSampleRate(getContext().getSampleRate()),
      mFormat(desktopFormat(getContext())),
      mChannels(static_cast<uint32_t>(getContext().getFrameSize()) / bytesPerSample(mFormat)),
      mBufferSizeFrames(getContext().getBufferSizeInFrames()) {}

StreamDesktop::~StreamDesktop() {
    cleanupWorker();
}

::android::status_t StreamDesktop::init(DriverCallbackInterface*) {
    return mFormat != 0 ? ::android::OK : ::android::BAD_VALUE;
}

::android::status_t StreamDesktop::drain(StreamDescriptor::DrainMode) {
    // the data written is played by the sound server; the stream's buffer is small (one HAL buffer), as an ALSA stream's
    return ::android::OK;
}

::android::status_t StreamDesktop::flush() {
    if (mStream != nullptr) mStream->flush();
    return ::android::OK;
}

::android::status_t StreamDesktop::pause() {
    if (mStream != nullptr) mStream->setActive(false);
    return ::android::OK;
}

::android::status_t StreamDesktop::standby() {
    shutdown();
    return ::android::OK;
}

::android::status_t StreamDesktop::start() {
    if (mStream != nullptr) {
        if (mStream->setActive(true) == 0) return ::android::OK;
        shutdown();   // the sound server ended while the stream paused: a stream anew, as transfer() makes one
    }
    if (open() == ::android::OK) {
        mSilent = false;
        return ::android::OK;
    }
    // not an error of the stream (that one would end in ERROR, where AudioFlinger's every burst is refused and logged):
    // the desktop has no sound server now; tried again at the next start after a standby
    if (!mSilent) LOG(WARNING) << __func__ << ": no sound server: " << (mIsInput ? "silence recorded" : "played to nothing") << " until the stream's standby";
    mSilent = true;
    mSilentStartNs = monotonicNs();
    mSilentFrames = 0;
    return ::android::OK;
}

::android::status_t StreamDesktop::open() {
    std::vector<AudioDevice> devices;
    {
        std::lock_guard l(mDevicesLock);
        devices = mDevices;
        mMoved = false;
    }
    const std::string app = appOf(devices), device = deviceOf(devices);
    mStream = ahl::DesktopStream::open(mIsInput, mSampleRate, mChannels, mFormat, static_cast<uint32_t>(mBufferSizeFrames),
                                        app, device);
    if (mStream == nullptr) return ::android::NO_INIT;
    LOG(INFO) << __func__ << ": " << (mIsInput ? "input" : "output") << (app.empty() ? "" : " of app " + app)
              << (device.empty() ? "" : " on device " + device);
    return ::android::OK;
}

// Android routes the stream to other devices (a patch of its mix port, on the module's thread): a stream of the sound
// server's on a device that came moves with it, the next time the worker thread transfers (one not started takes its
// place at its start)
ndk::ScopedAStatus StreamDesktop::setConnectedDevices(const std::vector<AudioDevice>& devices) {
    {
        std::lock_guard l(mDevicesLock);
        if (deviceOf(devices) != deviceOf(mDevices)) {
            mMoved = true;
            std::string all;
            for (const auto& d : devices) all += (all.empty() ? "" : ", ") + d.toString();
            LOG(INFO) << __func__ << ": moved to " << all;
        }
        mDevices = devices;
    }
    return StreamCommonImpl::setConnectedDevices(devices);
}

::android::status_t StreamDesktop::transfer(void* buffer, size_t frameCount, size_t* actualFrameCount,
                                             int32_t* latencyMs) {
    if (mSilent) {   // in real time (DriverStubImpl::transfer)
        mSilentFrames += static_cast<int64_t>(frameCount);
        const int64_t aheadUs = mSilentFrames * 1000000 / mSampleRate - (monotonicNs() - mSilentStartNs) / 1000;
        if (aheadUs > 0) usleep(static_cast<useconds_t>(std::min<int64_t>(aheadUs, static_cast<int64_t>(frameCount) * 1000000 / mSampleRate)));
        if (mIsInput) memset(buffer, 0, frameCount * getContext().getFrameSize());
        *actualFrameCount = frameCount;
        *latencyMs = 0;
        return ::android::OK;
    }
    if (mStream == nullptr) return ::android::NO_INIT;
    bool moved;
    {
        std::lock_guard l(mDevicesLock);
        moved = mMoved;
    }
    if (moved) {   // a stream of the sound server's in the new place: what the old one still holds is dropped, as at a
                   // device's switch
        shutdown();
        if (const ::android::status_t r = start(); r != ::android::OK) return r;
        if (mSilent) return transfer(buffer, frameCount, actualFrameCount, latencyMs);
    }
    int32_t n = mStream->transfer(buffer, static_cast<uint32_t>(frameCount));
    if (n < 0) {   // the sound server ended (or the stream broke): a stream anew, else to nothing in time, as at a start
        LOG(ERROR) << __func__ << ": " << strerror(-n);
        shutdown();
        if (const ::android::status_t r = start(); r != ::android::OK) return r;
        if (mSilent) return transfer(buffer, frameCount, actualFrameCount, latencyMs);
        n = mStream->transfer(buffer, static_cast<uint32_t>(frameCount));
        if (n < 0) return ::android::INVALID_OPERATION;
    }
    *actualFrameCount = static_cast<size_t>(n);
    if (mIsInput && gInputMuted.load()) memset(buffer, 0, static_cast<size_t>(n) * getContext().getFrameSize());
    *latencyMs = static_cast<int32_t>(mStream->delay() * 1000 / mSampleRate);
    return ::android::OK;
}

// as StreamAlsa's: the position at the device (playback: presented, capture: captured) and its time, from the sound server's
// clock (its graph's last cycle and its delay to the device) instead of the frames transferred at the time of the reply
::android::status_t StreamDesktop::refinePosition(StreamDescriptor::Position* position) {
    if (mSilent) return ::android::OK;   // the frames transferred (Stream's)
    if (mStream == nullptr) return ::android::NO_INIT;
    int64_t pending = 0, nowNs = 0;
    if (const int32_t r = mStream->position(&pending, &nowNs); r != 0) {
        // no cycle of the graph: an input stream that records silence without a source (DesktopAudio.cpp) has its position
        // as the reference HAL counts it, the frames transferred now
        return r == -EAGAIN && mIsInput ? ::android::OK : ::android::INVALID_OPERATION;
    }
    position->frames = mIsInput ? position->frames + pending : std::max<int64_t>(position->frames - pending, 0);
    position->timeNs = nowNs;
    return ::android::OK;
}

void StreamDesktop::shutdown() {
    mSilent = false;
    mStream.reset();
}

StreamInDesktop::StreamInDesktop(StreamContext&& context, const SinkMetadata& sinkMetadata,
                                   const std::vector<MicrophoneInfo>& microphones)
    : StreamIn(std::move(context), microphones), StreamDesktop(&mContextInstance, sinkMetadata) {}

StreamOutDesktop::StreamOutDesktop(StreamContext&& context, const SourceMetadata& sourceMetadata,
                                     const std::optional<::aidl::android::media::audio::common::AudioOffloadInfo>& offloadInfo)
    : StreamOut(std::move(context), offloadInfo), StreamDesktop(&mContextInstance, sourceMetadata) {}

}  // namespace aidl::android::hardware::audio::core

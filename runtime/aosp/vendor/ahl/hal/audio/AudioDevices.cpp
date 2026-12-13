#define LOG_TAG "AHAL_AudioDevices"
#include <android-base/logging.h>
#include <binder/IServiceManager.h>
#include <binder/Parcel.h>
#include <dlfcn.h>
#include <algorithm>
#include <condition_variable>
#include <cstring>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "AudioDevices.h"
#include "pipewire.h"

namespace aidl::android::hardware::audio::core::ahl {

namespace {
// ahl.AudioDevices' interface: one oneway call with every device there now (the broker connects and disconnects the
// difference), so that the broker's state follows this process' view after any change, a lost one, or the HAL's restart
constexpr char16_t kDescriptor[] = u"ahl.IAudioDevices";
constexpr char16_t kService[] = u"ahl.audio_devices";
constexpr uint32_t kMaxDevices = 32;

std::mutex gMutex;
std::condition_variable gChanged;
bool gPending = false;

void onChanged(void*) {   // the sound server's thread: no binder call there
    std::lock_guard<std::mutex> l(gMutex);
    gPending = true;
    gChanged.notify_one();
}

std::string describe(const std::vector<ahl_pw_device>& devices) {
    std::string s;
    for (const auto& d : devices) {
        s += std::string(s.empty() ? "" : ", ") + (d.is_input ? "in " : "out ") + std::to_string(d.kind) + " " + d.address + " (" + d.name + ")";
    }
    return s.empty() ? "none" : s;
}

// the devices to the broker; false if it has no such service (yet)
bool send(const std::vector<ahl_pw_device>& devices) {
    using namespace ::android;
    sp<IBinder> b = defaultServiceManager()->checkService(String16(kService));
    if (b == nullptr) return false;
    Parcel data, reply;
    data.writeInterfaceToken(String16(kDescriptor));
    data.writeInt32(static_cast<int32_t>(devices.size()));
    for (const auto& d : devices) {
        data.writeInt32(d.is_input);
        data.writeInt32(d.kind);
        data.writeString16(String16(d.address));
        data.writeString16(String16(d.description));
    }
    return b->transact(IBinder::FIRST_CALL_TRANSACTION, data, &reply, IBinder::FLAG_ONEWAY) == OK;
}

void run(ahl_pw_devices_fn list) {
    std::vector<ahl_pw_device> sent;
    bool first = true;
    for (;;) {
        {
            std::unique_lock<std::mutex> l(gMutex);
            gChanged.wait(l, [] { return gPending; });
            gPending = false;
        }
        std::vector<ahl_pw_device> now(kMaxDevices);
        now.resize(list(now.data(), kMaxDevices));
        if (!first && now.size() == sent.size() &&
            std::equal(now.begin(), now.end(), sent.begin(), [](const ahl_pw_device& a, const ahl_pw_device& b) {
                return a.is_input == b.is_input && a.kind == b.kind && strcmp(a.address, b.address) == 0;
            })) {
            continue;
        }
        if (!send(now)) {
            LOG(WARNING) << "devices " << describe(now) << ": the broker has no " << ::android::String8(kService).c_str();
            continue;
        }
        LOG(INFO) << "devices " << describe(now);
        sent = std::move(now);
        first = false;
    }
}
}  // namespace

void watchAudioDevices() {
    void* l = dlopen("libahl_pipewire.so", RTLD_NOW | RTLD_LOCAL);
    auto watch = l != nullptr ? reinterpret_cast<ahl_pw_watch_devices_fn>(dlsym(l, "ahl_pw_watch_devices")) : nullptr;
    auto list = l != nullptr ? reinterpret_cast<ahl_pw_devices_fn>(dlsym(l, "ahl_pw_devices")) : nullptr;
    if (watch == nullptr || list == nullptr) {
        LOG(ERROR) << "libahl_pipewire without the devices: " << (l == nullptr ? dlerror() : "ahl_pw_watch_devices");
        return;
    }
    std::thread(run, list).detach();
    if (int32_t r = watch(onChanged, nullptr); r < 0) {
        LOG(WARNING) << "no sound server to watch for devices: " << strerror(-r);
    }
}

}  // namespace aidl::android::hardware::audio::core::ahl

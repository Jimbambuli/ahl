#define LOG_TAG "AHAL_Broker"
#include <android-base/logging.h>
#include <android/binder_auto_utils.h>
#include <android/binder_ibinder.h>
#include <android/binder_manager.h>
#include <android/binder_parcel.h>
#include <android/binder_parcel_utils.h>
#include <algorithm>
#include <cstring>
#include <string>
#include <chrono>
#include <thread>
#include <vector>

#include "Broker.h"
#include "DesktopAudio.h"

namespace aidl::android::hardware::audio::core::ahl {

namespace {
// ahl.AudioDevices' interface, kDevices: oneway, every device there now (the broker connects and disconnects the
// difference), so that the broker's state follows this process' view after any change, a lost one, or the HAL's restart
constexpr char kDescriptor[] = "ahl.IAudioDevices";
constexpr char kService[] = "ahl.audio_devices";
constexpr transaction_code_t kDevices = FIRST_CALL_TRANSACTION, kAppOfBus = FIRST_CALL_TRANSACTION + 1;

std::string describe(const std::vector<ahl_audio_device>& devices) {
    std::string s;
    for (const auto& d : devices) {
        s += std::string(s.empty() ? "" : ", ") + (d.is_input ? "in " : "out ") + std::to_string(d.kind) + " " + d.address + " (" + d.name + ")";
    }
    return s.empty() ? "none" : s;
}

// the interface's class: the broker's binder is only called, none is made here
void* onCreate(void*) { return nullptr; }
void onDestroy(void*) {}
binder_status_t onTransact(AIBinder*, transaction_code_t, const AParcel*, AParcel*) { return STATUS_UNKNOWN_TRANSACTION; }

void writeString(AParcel* p, const char* s) { AParcel_writeString(p, s, static_cast<int32_t>(strlen(s))); }

// a call of the service: its binder and the Parcel begun (AIBinder_transact takes it); false if the broker has no such service (yet)
bool begin(ndk::SpAIBinder* b, AParcel** data) {
    static const AIBinder_Class* const clazz = AIBinder_Class_define(kDescriptor, onCreate, onDestroy, onTransact);
    b->set(AServiceManager_checkService(kService));
    return b->get() != nullptr && AIBinder_associateClass(b->get(), clazz) &&
           AIBinder_prepareTransaction(b->get(), data) == STATUS_OK;   // (writes the interface's token)
}

bool send(const std::vector<ahl_audio_device>& devices) {
    ndk::SpAIBinder b;
    AParcel* data = nullptr;
    if (!begin(&b, &data)) return false;
    AParcel_writeInt32(data, static_cast<int32_t>(devices.size()));
    for (const auto& d : devices) {
        AParcel_writeInt32(data, d.is_input);
        AParcel_writeInt32(data, d.kind);
        writeString(data, d.address);
        writeString(data, d.description);
    }
    ndk::ScopedAParcel reply;
    const binder_status_t st = AIBinder_transact(b.get(), kDevices, &data, reply.getR(), FLAG_ONEWAY);
    if (st != STATUS_OK) LOG(ERROR) << kService << ": " << ndk::ScopedAStatus::fromStatus(st).getDescription();
    return st == STATUS_OK;
}

void run() {
    std::vector<ahl_audio_device> sent;
    bool first = true;
    for (;;) {
        std::vector<ahl_audio_device> now = waitForDevices();
        if (!first && now.size() == sent.size() &&
            std::equal(now.begin(), now.end(), sent.begin(), [](const ahl_audio_device& a, const ahl_audio_device& b) {
                return a.is_input == b.is_input && a.kind == b.kind && strcmp(a.address, b.address) == 0;
            })) {
            continue;
        }
        if (!send(now)) {
            LOG(WARNING) << "devices " << describe(now) << ": the broker has no " << kService << " yet";
            do std::this_thread::sleep_for(std::chrono::seconds(1)); while (!send(now));
        }
        LOG(INFO) << "devices " << describe(now);
        sent = std::move(now);
        first = false;
    }
}
}  // namespace

void watchAudioDevices() {
    std::thread(run).detach();
}

std::string appOfBus(const std::string& bus) {
    ndk::SpAIBinder b;
    AParcel* data = nullptr;
    if (!begin(&b, &data)) return "";
    writeString(data, bus.c_str());
    ndk::ScopedAParcel reply;
    std::string app;
    const binder_status_t st = AIBinder_transact(b.get(), kAppOfBus, &data, reply.getR(), 0);
    if (st != STATUS_OK || ndk::AParcel_readString(reply.get(), &app) != STATUS_OK) {
        LOG(ERROR) << kService << ": no answer for " << bus << ": " << ndk::ScopedAStatus::fromStatus(st).getDescription();
        return "";
    }
    return app;
}

}  // namespace aidl::android::hardware::audio::core::ahl

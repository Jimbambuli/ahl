#define LOG_TAG "AHAL_VendorExtension"
#include <cstdio>
#include <aidl/android/media/audio/common/AudioDeviceAddress.h>
#include <aidl/android/media/audio/common/Int.h>
#include <android-base/logging.h>
#include <android-base/parseint.h>
#include <android-base/strings.h>

#include "HalAdapterVendorExtension.h"

using aidl::android::hardware::audio::core::VendorParameter;
using aidl::android::media::audio::common::AudioDeviceAddress;
using aidl::android::media::audio::common::Int;

namespace aidl::android::hardware::audio::core::ahl {

namespace {
constexpr char kAppKeyPrefix[] = "ahl_app_";   // the key as AudioSystem::setParameters gives it: "ahl_app_bus3=10100"
constexpr char kLabelKeyPrefix[] = "ahl_label_";   // "ahl_label_bus3=<hex of UTF-8>" (AudioParameter has no room for ';', '=')

bool unhex(const std::string& h, std::string* out) {
    if (h.size() % 2 != 0) return false;
    out->clear();
    for (size_t i = 0; i < h.size(); i += 2) {
        unsigned v;
        if (sscanf(h.c_str() + i, "%2x", &v) != 1) return false;
        out->push_back(static_cast<char>(v));
    }
    return true;
}
}  // namespace

// none to read: the app of a bus is only set
ndk::ScopedAStatus HalAdapterVendorExtension::parseVendorParameterIds(ParameterScope, const std::string&,
                                                                      std::vector<std::string>* _aidl_return) {
    _aidl_return->clear();
    return ndk::ScopedAStatus::ok();
}

// "k1=v1;k2=v2" (AudioParameter): the module's "ahl_app_<bus>=<uid>" and "ahl_label_<bus>=<hex>" pairs, all others are not
// this HAL's
ndk::ScopedAStatus HalAdapterVendorExtension::parseVendorParameters(ParameterScope scope,
                                                                    const std::string& rawKeysAndValues,
                                                                    std::vector<VendorParameter>* syncParameters,
                                                                    std::vector<VendorParameter>* asyncParameters) {
    syncParameters->clear();
    asyncParameters->clear();
    if (scope != ParameterScope::MODULE) return ndk::ScopedAStatus::ok();
    for (const std::string& pair : ::android::base::Split(rawKeysAndValues, ";")) {
        const size_t eq = pair.find('=');
        if (eq != std::string::npos && ::android::base::StartsWith(pair, kLabelKeyPrefix)) {
            std::string label;
            if (!unhex(pair.substr(eq + 1), &label)) {
                LOG(ERROR) << __func__ << ": not hex: " << pair;
                return ndk::ScopedAStatus::fromExceptionCode(EX_ILLEGAL_ARGUMENT);
            }
            VendorParameter p{.id = kLabelParameterPrefix + pair.substr(sizeof(kLabelKeyPrefix) - 1, eq - (sizeof(kLabelKeyPrefix) - 1))};
            p.ext.setParcelable(AudioDeviceAddress::make<AudioDeviceAddress::Tag::id>(label));
            syncParameters->push_back(std::move(p));
            continue;
        }
        if (eq == std::string::npos || !::android::base::StartsWith(pair, kAppKeyPrefix)) continue;
        int32_t uid;
        if (!::android::base::ParseInt(pair.substr(eq + 1), &uid, -1)) {
            LOG(ERROR) << __func__ << ": not a uid: " << pair;
            return ndk::ScopedAStatus::fromExceptionCode(EX_ILLEGAL_ARGUMENT);
        }
        VendorParameter p{.id = kAppParameterPrefix + pair.substr(sizeof(kAppKeyPrefix) - 1, eq - (sizeof(kAppKeyPrefix) - 1))};
        p.ext.setParcelable(Int{uid});
        syncParameters->push_back(std::move(p));
    }
    return ndk::ScopedAStatus::ok();
}

// Bluetooth offload is not this HAL's (A2DP stays with the sound server, AHL draft 7.1 §7)
ndk::ScopedAStatus HalAdapterVendorExtension::parseBluetoothA2dpReconfigureOffload(
        const std::string&, std::vector<VendorParameter>* _aidl_return) {
    _aidl_return->clear();
    return ndk::ScopedAStatus::ok();
}

ndk::ScopedAStatus HalAdapterVendorExtension::parseBluetoothLeReconfigureOffload(
        const std::string&, std::vector<VendorParameter>* _aidl_return) {
    _aidl_return->clear();
    return ndk::ScopedAStatus::ok();
}

ndk::ScopedAStatus HalAdapterVendorExtension::processVendorParameters(ParameterScope,
                                                                      const std::vector<VendorParameter>&,
                                                                      std::string* _aidl_return) {
    _aidl_return->clear();
    return ndk::ScopedAStatus::ok();
}

}  // namespace aidl::android::hardware::audio::core::ahl

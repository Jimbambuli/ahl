/*
 * The app buses (AHL draft 7.1 §7, "device per uid"): a fixed pool of output buses in the module's configuration, as
 * Android Automotive declares its buses. The broker (ahl.AppAudio) routes an app's session uid to a free bus with AOSP's dynamic
 * audio policy (an AudioMix matching the uid, rendered on the bus); the HAL asks it whose bus it is when a stream starts there
 * (Broker.h). The stream on a bus is a client of the sound server of its own, named as that app (the desktop's mixer per app, by its
 * window).
 */
#pragma once

#include <cstdint>
#include <string>

namespace aidl::android::hardware::audio::core::ahl {

constexpr int32_t kAppBusCount = 32;

// "bus0" ... "bus31": the device address of a bus, as the policy mixes name it
inline std::string appBusAddress(int32_t index) {
    return "bus" + std::to_string(index);
}

}  // namespace aidl::android::hardware::audio::core::ahl

/*
 * The app buses (AHL draft 7.1 §7, "device per uid"): a fixed pool of output buses in the module's configuration, as
 * Android Automotive declares its buses. The broker routes an app's session uid to a free bus with AOSP's dynamic audio
 * policy (an AudioMix matching the uid, rendered on the bus) and tells the HAL which uid the bus has now with the vendor
 * parameter "ahl_app_<bus>=<uid>" (HalAdapterVendorExtension), and before it the app's names on the desktop with
 * "ahl_label_<bus>=<hex>": "APPID\nNAME\nICON" (its windows' app id, its desktop entry's name, its icon's name). The stream on a
 * bus is a client of the sound server of its own, named as that app (the desktop's mixer per app, by its window).
 */
#pragma once

#include <cstdint>
#include <string>

namespace aidl::android::hardware::audio::core::ahl {

constexpr int32_t kAppBusCount = 32;

// "bus0" ... "bus31": the device address of a bus, as the policy mixes name it
std::string appBusAddress(int32_t index);

// the session uid of the app routed to the bus, or -1
void setAppOfBus(const std::string& bus, int32_t uid);
int32_t appOfBus(const std::string& bus);

// the app's names on the desktop of the app routed to the bus ("APPID\nNAME\nICON"), or ""
void setLabelOfBus(const std::string& bus, const std::string& label);
std::string labelOfBus(const std::string& bus);

// the uid's package as the package manager's native service has it (as frameworks/av's ServiceUtilities does), or ""
std::string packageOfUid(int32_t uid);

}  // namespace aidl::android::hardware::audio::core::ahl

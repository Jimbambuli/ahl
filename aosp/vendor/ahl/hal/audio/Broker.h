/*
 * The broker's service "ahl.audio_devices" (ahl.AudioDevices), for what the HAL has to tell or ask beside its AIDL interfaces.
 *
 * The desktop's audio devices that come and go (a USB headset, an HDMI sink: DesktopAudio.h, waitForDevices) are told to it as a device's
 * kernel side tells the system server of a USB audio device or an HDMI sink (UsbAlsaManager, WiredAccessoryManager): it connects
 * them at AudioService (setWiredDeviceConnectionState), whose audio policy then connects them at this HAL
 * (Module::connectExternalDevice on the external device ports of the configuration).
 */
#pragma once

#include <string>

namespace aidl::android::hardware::audio::core::ahl {

// from the HAL's start on: the devices there, and every change, to the broker
void watchAudioDevices();

// the app routed to the app bus with this address, "UID:PACKAGE" and its names on the desktop (ahl_audio_msg's app), "" if none
std::string appOfBus(const std::string& bus);

}  // namespace aidl::android::hardware::audio::core::ahl

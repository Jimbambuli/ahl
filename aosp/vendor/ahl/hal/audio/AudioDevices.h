/*
 * The desktop's audio devices that come and go (a USB headset, an HDMI sink: libahl_pipewire's ahl_pw_watch_devices),
 * told to the system server as a device's kernel side tells it of a USB audio device or an HDMI sink (UsbAlsaManager,
 * WiredAccessoryManager): the broker's service "ahl.audio_devices" (ahl.AudioDevices) connects them at AudioService
 * (setWiredDeviceConnectionState), whose audio policy then connects them at this HAL (Module::connectExternalDevice on
 * the external device ports of the configuration).
 */
#pragma once

namespace aidl::android::hardware::audio::core::ahl {

// from the HAL's start on: the devices there, and every change, to the broker
void watchAudioDevices();

}  // namespace aidl::android::hardware::audio::core::ahl

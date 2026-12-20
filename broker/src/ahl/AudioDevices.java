package ahl;

import android.media.AudioDeviceAttributes;
import android.media.AudioDeviceInfo;
import android.media.AudioManager;
import android.os.Binder;
import android.os.Parcel;
import android.os.Process;

/**
 * The desktop's audio devices that come and go, as a device's system server learns of a USB audio device or an HDMI sink
 * from the kernel (UsbAlsaManager, WiredAccessoryManager) and tells AudioService (setWiredDeviceConnectionState): the
 * audio HAL watches the sound server (aosp/vendor/ahl/hal/audio/AudioDevices.cpp) and calls the service
 * "ahl.audio_devices" with every device there now; this class connects the new ones and disconnects those gone. AudioService
 * and its audio policy do the rest unchanged: the HAL's external device ports (data/primary_audio_policy_configuration.xml),
 * AudioManager.getDevices, an app's AudioDeviceCallback, ACTION_HEADSET_PLUG, AUDIO_BECOMING_NOISY.
 * Only the audio HAL's uid (audioserver) may call it; an app does not find it (an "ahl." service, Broker.Sm.canFind).
 * Transaction 1 (oneway): int n, then per device: int input (0/1), int kind (1 USB, 2 USB headset, 3 HDMI: pipewire.h),
 * String address (a USB device's "card=C;device=D", an HDMI sink's node name), String description (its name).
 */
final class AudioDevices extends Binder {
    static final String DESCRIPTOR = "ahl.IAudioDevices";
    private static final java.util.concurrent.ExecutorService WORK = java.util.concurrent.Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "audio-devices"); t.setDaemon(true); return t;
    });
    private static AudioManager audio;   // after the step audio
    private static java.util.List<AudioDeviceAttributes> reported = java.util.List.of();   // the HAL's last list
    private static final java.util.Map<String, AudioDeviceAttributes> CONNECTED = new java.util.HashMap<>();

    AudioDevices() { super(DESCRIPTOR); }

    @Override protected boolean onTransact(int code, Parcel d, Parcel r, int f) {
        if (code != FIRST_CALL_TRANSACTION) return false;
        d.enforceInterface(DESCRIPTOR);
        if (Binder.getCallingUid() != Process.AUDIOSERVER_UID) {
            D.warn("audio devices: refused uid " + Binder.getCallingUid());
            return false;
        }
        int n = d.readInt();
        java.util.List<AudioDeviceAttributes> l = new java.util.ArrayList<>();
        for (int i = 0; i < n && i < 64; i++) {
            boolean input = d.readInt() != 0;
            int kind = d.readInt();
            String address = d.readString(), description = d.readString();
            int type = kind == 1 ? AudioDeviceInfo.TYPE_USB_DEVICE : kind == 2 ? AudioDeviceInfo.TYPE_USB_HEADSET
                    : kind == 3 && !input ? AudioDeviceInfo.TYPE_HDMI : 0;
            if (type == 0 || address == null) continue;
            l.add(new AudioDeviceAttributes(input ? AudioDeviceAttributes.ROLE_INPUT : AudioDeviceAttributes.ROLE_OUTPUT, type,
                    address, description == null ? "" : description, java.util.List.of(), java.util.List.of()));
        }
        WORK.execute(() -> { reported = l; apply(); });
        return true;
    }

    /** after the step audio (AudioService): the devices reported until then */
    static void start(android.content.Context c) {
        WORK.execute(() -> { audio = c.getSystemService(AudioManager.class); apply(); });
    }

    private static String key(AudioDeviceAttributes a) { return a.getRole() + "/" + a.getType() + "/" + a.getAddress(); }

    private static void apply() {
        if (audio == null) return;
        java.util.Map<String, AudioDeviceAttributes> now = new java.util.HashMap<>();
        for (AudioDeviceAttributes a : reported) now.put(key(a), a);
        for (java.util.Iterator<java.util.Map.Entry<String, AudioDeviceAttributes>> it = CONNECTED.entrySet().iterator(); it.hasNext(); ) {
            java.util.Map.Entry<String, AudioDeviceAttributes> e = it.next();
            if (now.containsKey(e.getKey())) continue;
            set(e.getValue(), android.media.AudioSystem.DEVICE_STATE_UNAVAILABLE);
            it.remove();
        }
        for (java.util.Map.Entry<String, AudioDeviceAttributes> e : now.entrySet()) {
            if (CONNECTED.containsKey(e.getKey())) continue;
            set(e.getValue(), android.media.AudioSystem.DEVICE_STATE_AVAILABLE);
            CONNECTED.put(e.getKey(), e.getValue());
        }
    }

    private static void set(AudioDeviceAttributes a, int state) {
        try {
            audio.setWiredDeviceConnectionState(a, state);
            D.log("audio devices: " + (state == android.media.AudioSystem.DEVICE_STATE_AVAILABLE ? "connected " : "disconnected ")
                    + "type " + a.getType() + (a.getRole() == AudioDeviceAttributes.ROLE_INPUT ? " in " : " out ")
                    + a.getAddress() + " \"" + a.getName() + "\"");
        } catch (RuntimeException e) {
            D.warn("audio devices: " + a + ": " + e);
        }
    }
}

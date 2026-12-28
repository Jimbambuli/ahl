package io.github.jimbambuli.ahl.bluetooth;

import static android.Manifest.permission.BLUETOOTH_CONNECT;
import static android.Manifest.permission.BLUETOOTH_PRIVILEGED;
import static android.Manifest.permission.MODIFY_PHONE_STATE;

import android.bluetooth.BluetoothA2dp;
import android.bluetooth.BluetoothCodecConfig;
import android.bluetooth.BluetoothCodecStatus;
import android.bluetooth.BluetoothCodecType;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothHeadset;
import android.bluetooth.BluetoothProfile;
import android.bluetooth.BluetoothStatusCodes;
import android.bluetooth.BluetoothUuid;
import android.bluetooth.BufferConstraint;
import android.bluetooth.BufferConstraints;
import android.bluetooth.IBluetoothA2dp;
import android.bluetooth.IBluetoothHeadset;
import android.content.AttributionSource;
import android.content.Intent;
import android.media.AudioManager;
import android.media.BluetoothProfileConnectionInfo;
import android.os.IBinder;
import android.util.Log;

import com.android.bluetooth.PermissionUtil;
import com.android.bluetooth.Util;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Objects;

/**
 * Bluetooth audio as Android sees it: the profiles A2DP and Headset as a state, never as something this stack runs.
 * A headset's sound is the desktop's: BlueZ connects it, the desktop's sound server (PipeWire) holds the
 * transport, picks the profile and the default device, and Android's sound reaches it as every other sound of the world
 * does, through the audio HAL's streams at the sound server. There is no Bluetooth audio provider and no second way for
 * the sound.
 * <ul>
 * <li>A2DP: a device is connected while BlueZ has a media transport for it whose end here is the source
 *     (Protocol.DEVICE_A2DP: the stream is configured with the sound server's endpoint), and it plays while that
 *     transport is active. The device connected last is the active one. AudioService learns of it as it does from the
 *     Bluetooth app: AudioManager.handleBluetoothActiveDeviceChanged at every change, and getActiveDevices when it
 *     binds the profile. So the headset is an audio device of its own for apps (AudioManager.getDevices,
 *     AUDIO_BECOMING_NOISY when it goes); where the sound plays stays the desktop's choice.
 * <li>Headset: a device is connected while BlueZ has a link with it and it names the Hands-Free or Headset service;
 *     BlueZ shows no state of that profile itself (the sound server runs it). There is no active device and no SCO
 *     audio of Android's: the desktop switches a headset to its call profile, not an app.
 * <li>Everything that would connect, disconnect, choose a device or a codec, or set the headset's volume fails as the
 *     interfaces say a failure; nothing of it reaches BlueZ.
 * </ul>
 * The state changes on the main thread alone; binder threads read it.
 */
final class AudioProfiles {
    private static final String TAG = StackService.TAG;

    private final StackService mService;
    private volatile String mActive;           // the active A2DP device's address, null: none
    private volatile boolean mRouteAllowed = true;   // BluetoothHeadset.setAudioRouteAllowed: Android's own flag

    AudioProfiles(StackService service) { mService = service; }

    private static boolean a2dp(Protocol.Device d) { return d != null && d.is(Protocol.DEVICE_A2DP); }
    private static boolean playing(Protocol.Device d) { return a2dp(d) && d.is(Protocol.DEVICE_A2DP_PLAYING); }
    private static boolean headset(Protocol.Device d) {
        return d != null && d.is(Protocol.DEVICE_CONNECTED) && (d.uuids.contains(BluetoothUuid.HFP) || d.uuids.contains(BluetoothUuid.HSP));
    }
    private static int state(boolean connected) { return connected ? BluetoothProfile.STATE_CONNECTED : BluetoothProfile.STATE_DISCONNECTED; }

    IBinder binder(int profile) {
        return profile == BluetoothProfile.A2DP ? mA2dp : profile == BluetoothProfile.HEADSET ? mHeadset : null;
    }

    /** BluetoothAdapter.getProfileConnectionState */
    int connectionState(int profile) {
        for (Protocol.Device d : mService.devices()) {
            if (profile == BluetoothProfile.A2DP ? a2dp(d) : profile == BluetoothProfile.HEADSET && headset(d)) return BluetoothProfile.STATE_CONNECTED;
        }
        return BluetoothProfile.STATE_DISCONNECTED;
    }

    /** IBluetooth.getActiveDevices: the A2DP device AudioService has as its Bluetooth output; no other profile has one */
    List<BluetoothDevice> activeDevices(int profile) {
        String active = mActive;
        return profile == BluetoothProfile.A2DP && active != null ? List.of(mService.remote(active)) : Collections.emptyList();
    }

    /** StackService: a device of BlueZ changed (before null: a new one; now null: gone) */
    void deviceChanged(Protocol.Device before, Protocol.Device now) {
        final BluetoothDevice device = mService.remote(now != null ? now : before);
        if (a2dp(before) != a2dp(now)) {
            profileChanged(BluetoothA2dp.ACTION_CONNECTION_STATE_CHANGED, device, a2dp(now));
            String address = device.getAddress();
            if (a2dp(now)) {
                setActive(address);
            } else if (address.equals(mActive)) {
                String other = null;
                for (Protocol.Device d : mService.devices()) if (a2dp(d) && !d.address.equals(address)) other = d.address;
                setActive(other);
            }
        }
        if (playing(before) != playing(now) && mService.isOn()) {
            mService.sendBroadcast(new Intent(BluetoothA2dp.ACTION_PLAYING_STATE_CHANGED).putExtra(BluetoothDevice.EXTRA_DEVICE, device)
                    .putExtra(BluetoothProfile.EXTRA_PREVIOUS_STATE, playing(before) ? BluetoothA2dp.STATE_PLAYING : BluetoothA2dp.STATE_NOT_PLAYING)
                    .putExtra(BluetoothProfile.EXTRA_STATE, playing(now) ? BluetoothA2dp.STATE_PLAYING : BluetoothA2dp.STATE_NOT_PLAYING)
                    .addFlags(Intent.FLAG_RECEIVER_REGISTERED_ONLY_BEFORE_BOOT), BLUETOOTH_CONNECT, Util.getTempBroadcastBundle());
        }
        if (headset(before) != headset(now)) profileChanged(BluetoothHeadset.ACTION_CONNECTION_STATE_CHANGED, device, headset(now));
    }

    /** A2dpStateMachine.broadcastConnectionState and HeadsetStateMachine's of the Bluetooth app */
    private void profileChanged(String action, BluetoothDevice device, boolean connected) {
        if (!mService.isOn()) return;
        mService.sendBroadcast(new Intent(action).putExtra(BluetoothProfile.EXTRA_PREVIOUS_STATE, state(!connected))
                .putExtra(BluetoothProfile.EXTRA_STATE, state(connected)).putExtra(BluetoothDevice.EXTRA_DEVICE, device)
                .addFlags(Intent.FLAG_RECEIVER_REGISTERED_ONLY_BEFORE_BOOT | Intent.FLAG_RECEIVER_INCLUDE_BACKGROUND),
                BLUETOOTH_CONNECT, Util.getTempBroadcastBundle());
    }

    /** The active A2DP device changes: AudioService is told as A2dpService tells it, apps by the broadcast */
    private void setActive(String address) {
        String before = mActive;
        if (Objects.equals(before, address)) return;
        mActive = address;
        if (!mService.isOn()) return;   // AudioService asks for the active device when Bluetooth is on (getActiveDevices)
        BluetoothDevice now = address == null ? null : mService.remote(address), was = before == null ? null : mService.remote(before);
        mService.getSystemService(AudioManager.class).handleBluetoothActiveDeviceChanged(now, was, BluetoothProfileConnectionInfo.createA2dpInfo(false, -1));
        mService.sendBroadcast(new Intent(BluetoothA2dp.ACTION_ACTIVE_DEVICE_CHANGED).putExtra(BluetoothDevice.EXTRA_DEVICE, now)
                .addFlags(Intent.FLAG_RECEIVER_REGISTERED_ONLY_BEFORE_BOOT | Intent.FLAG_RECEIVER_INCLUDE_BACKGROUND),
                BLUETOOTH_CONNECT, Util.getTempBroadcastBundle());
    }

    /** StackService: Android's Bluetooth is on. A headset the desktop had connected before is AudioService's from now. */
    void on() {
        String active = mActive;
        if (active == null) return;
        mService.getSystemService(AudioManager.class).handleBluetoothActiveDeviceChanged(mService.remote(active), null, BluetoothProfileConnectionInfo.createA2dpInfo(false, -1));
    }

    /** StackService: the session with the helper ends, Android's Bluetooth is off (AudioService dropped its Bluetooth devices itself) */
    void off() { mActive = null; }

    private boolean allowed(AttributionSource source, String method) {
        return PermissionUtil.callerIsSystemOrActiveOrManagedUser(mService, TAG, method) && PermissionUtil.enforceConnectForDataDelivery(mService, source, TAG, method);
    }
    private void privileged() { mService.enforceCallingOrSelfPermission(BLUETOOTH_PRIVILEGED, null); }
    private boolean privileged(AttributionSource source, String method) {
        if (!allowed(source, method)) return false;
        privileged();
        return true;
    }
    /** A call that would change what is the desktop's: refused, and said so once per call in the log */
    private static void desktops(String method) { Log.i(TAG, method + ": Bluetooth audio is the desktop's, nothing changed"); }

    private interface Is { boolean of(Protocol.Device d); }

    private List<BluetoothDevice> connected(Is profile) {
        List<BluetoothDevice> r = new ArrayList<>();
        for (Protocol.Device d : mService.devices()) if (profile.of(d)) r.add(mService.remote(d));
        return r;
    }

    /** The bonded devices that name the profile's service, and those connected in it, by their state */
    private List<BluetoothDevice> matching(int[] states, Is profile, android.os.ParcelUuid... services) {
        List<BluetoothDevice> r = new ArrayList<>();
        if (states == null) return r;
        for (Protocol.Device d : mService.devices()) {
            boolean is = profile.of(d), names = false;
            for (android.os.ParcelUuid u : services) names |= d.uuids.contains(u);
            if (!is && !(names && d.bondState() == BluetoothDevice.BOND_BONDED)) continue;
            for (int s : states) if (s == state(is)) { r.add(mService.remote(d)); break; }
        }
        return r;
    }

    private final IBluetoothA2dp.Stub mA2dp = new IBluetoothA2dp.Stub() {
        @Override public boolean connect(BluetoothDevice device, AttributionSource source) {
            if (allowed(source, "A2dp.connect")) desktops("A2dp.connect");
            return false;
        }
        @Override public boolean disconnect(BluetoothDevice device, AttributionSource source) {
            if (allowed(source, "A2dp.disconnect")) desktops("A2dp.disconnect");
            return false;
        }
        @Override public List<BluetoothDevice> getConnectedDevices(AttributionSource source) {
            return allowed(source, "A2dp.getConnectedDevices") ? connected(AudioProfiles::a2dp) : Collections.emptyList();
        }
        @Override public List<BluetoothDevice> getDevicesMatchingConnectionStates(int[] states, AttributionSource source) {
            if (!allowed(source, "A2dp.getDevicesMatchingConnectionStates")) return Collections.emptyList();
            return matching(states, AudioProfiles::a2dp, BluetoothUuid.A2DP_SINK, BluetoothUuid.ADV_AUDIO_DIST);
        }
        @Override public int getConnectionState(BluetoothDevice device, AttributionSource source) {
            if (!allowed(source, "A2dp.getConnectionState")) return BluetoothProfile.STATE_DISCONNECTED;
            return state(a2dp(mService.device(device)));
        }
        @Override public boolean setActiveDevice(BluetoothDevice device, AttributionSource source) {
            if (allowed(source, "A2dp.setActiveDevice")) desktops("A2dp.setActiveDevice");
            return false;
        }
        @Override public BluetoothDevice getActiveDevice(AttributionSource source) {
            String active = mActive;
            return allowed(source, "A2dp.getActiveDevice") && active != null ? mService.remote(active) : null;
        }
        @Override public boolean setConnectionPolicy(BluetoothDevice device, int connectionPolicy, AttributionSource source) {
            if (privileged(source, "A2dp.setConnectionPolicy")) desktops("A2dp.setConnectionPolicy");
            return false;
        }
        /** This stack connects no device in the profile by itself */
        @Override public int getConnectionPolicy(BluetoothDevice device, AttributionSource source) {
            privileged(source, "A2dp.getConnectionPolicy");
            return BluetoothProfile.CONNECTION_POLICY_FORBIDDEN;
        }
        /** The headset's volume is the desktop's; AudioService is never told that a device takes absolute volume */
        @Override public void setAvrcpAbsoluteVolume(int volume, AttributionSource source) {
            if (privileged(source, "A2dp.setAvrcpAbsoluteVolume")) desktops("A2dp.setAvrcpAbsoluteVolume");
        }
        @Override public boolean isA2dpPlaying(BluetoothDevice device, AttributionSource source) {
            return allowed(source, "A2dp.isA2dpPlaying") && playing(mService.device(device));
        }
        /** The codec every A2DP device has; which others the desktop's sound server has is not Android's to know */
        @Override public List<BluetoothCodecType> getSupportedCodecTypes() {
            privileged();
            return List.of(new BluetoothCodecType(BluetoothCodecConfig.SOURCE_CODEC_TYPE_SBC, BluetoothCodecType.CODEC_ID_SBC, "SBC"));
        }
        /** The stream's codec is the sound server's choice and not told here (AudioService takes SBC then) */
        @Override public BluetoothCodecStatus getCodecStatus(BluetoothDevice device, AttributionSource source) {
            allowed(source, "A2dp.getCodecStatus");
            return null;
        }
        @Override public void setCodecConfigPreference(BluetoothDevice device, BluetoothCodecConfig codecConfig, AttributionSource source) {
            if (allowed(source, "A2dp.setCodecConfigPreference")) desktops("A2dp.setCodecConfigPreference");
        }
        @Override public void enableOptionalCodecs(BluetoothDevice device, AttributionSource source) {
            if (privileged(source, "A2dp.enableOptionalCodecs")) desktops("A2dp.enableOptionalCodecs");
        }
        @Override public void disableOptionalCodecs(BluetoothDevice device, AttributionSource source) {
            if (privileged(source, "A2dp.disableOptionalCodecs")) desktops("A2dp.disableOptionalCodecs");
        }
        @Override public int isOptionalCodecsSupported(BluetoothDevice device, AttributionSource source) {
            privileged(source, "A2dp.isOptionalCodecsSupported");
            return BluetoothA2dp.OPTIONAL_CODECS_SUPPORT_UNKNOWN;
        }
        @Override public int isOptionalCodecsEnabled(BluetoothDevice device, AttributionSource source) {
            privileged(source, "A2dp.isOptionalCodecsEnabled");
            return BluetoothA2dp.OPTIONAL_CODECS_PREF_UNKNOWN;
        }
        @Override public void setOptionalCodecsEnabled(BluetoothDevice device, int value, AttributionSource source) {
            if (privileged(source, "A2dp.setOptionalCodecsEnabled")) desktops("A2dp.setOptionalCodecsEnabled");
        }
        /** No encoder of Android's, so no buffer of it to size */
        @Override public int getDynamicBufferSupport(AttributionSource source) {
            privileged(source, "A2dp.getDynamicBufferSupport");
            return BluetoothA2dp.DYNAMIC_BUFFER_SUPPORT_NONE;
        }
        @Override public BufferConstraints getBufferConstraints(AttributionSource source) {
            if (!privileged(source, "A2dp.getBufferConstraints")) return null;
            List<BufferConstraint> none = new ArrayList<>();
            for (int i = 0; i < BufferConstraints.BUFFER_CODEC_MAX_NUM; i++) none.add(new BufferConstraint(0, 0, 0));
            return new BufferConstraints(none);
        }
        @Override public boolean setBufferLengthMillis(int codec, int size, AttributionSource source) {
            if (privileged(source, "A2dp.setBufferLengthMillis")) desktops("A2dp.setBufferLengthMillis");
            return false;
        }
    };

    private final IBluetoothHeadset.Stub mHeadset = new IBluetoothHeadset.Stub() {
        @Override public List<BluetoothDevice> getConnectedDevices(AttributionSource source) {
            return allowed(source, "Headset.getConnectedDevices") ? connected(AudioProfiles::headset) : Collections.emptyList();
        }
        @Override public List<BluetoothDevice> getDevicesMatchingConnectionStates(int[] states, AttributionSource source) {
            if (!allowed(source, "Headset.getDevicesMatchingConnectionStates")) return Collections.emptyList();
            return matching(states, AudioProfiles::headset, BluetoothUuid.HFP, BluetoothUuid.HSP);
        }
        @Override public int getConnectionState(BluetoothDevice device, AttributionSource source) {
            if (!allowed(source, "Headset.getConnectionState")) return BluetoothProfile.STATE_DISCONNECTED;
            return state(headset(mService.device(device)));
        }
        @Override public boolean startVoiceRecognition(BluetoothDevice device, AttributionSource source) {
            if (allowed(source, "Headset.startVoiceRecognition")) desktops("Headset.startVoiceRecognition");
            return false;
        }
        @Override public boolean stopVoiceRecognition(BluetoothDevice device, AttributionSource source) {
            allowed(source, "Headset.stopVoiceRecognition");
            return false;
        }
        @Override public boolean isAudioConnected(BluetoothDevice device, AttributionSource source) {
            allowed(source, "Headset.isAudioConnected");
            return false;
        }
        @Override public boolean sendVendorSpecificResultCode(BluetoothDevice device, String command, String arg, AttributionSource source) {
            allowed(source, "Headset.sendVendorSpecificResultCode");
            return false;
        }
        @Override public boolean connect(BluetoothDevice device, AttributionSource source) {
            if (!allowed(source, "Headset.connect")) return false;
            mService.enforceCallingOrSelfPermission(MODIFY_PHONE_STATE, null);
            desktops("Headset.connect");
            return false;
        }
        @Override public boolean disconnect(BluetoothDevice device, AttributionSource source) {
            if (allowed(source, "Headset.disconnect")) desktops("Headset.disconnect");
            return false;
        }
        @Override public boolean setConnectionPolicy(BluetoothDevice device, int connectionPolicy, AttributionSource source) {
            if (!privileged(source, "Headset.setConnectionPolicy")) return false;
            mService.enforceCallingOrSelfPermission(MODIFY_PHONE_STATE, null);
            desktops("Headset.setConnectionPolicy");
            return false;
        }
        /** This stack connects no device in the profile by itself */
        @Override public int getConnectionPolicy(BluetoothDevice device, AttributionSource source) {
            privileged(source, "Headset.getConnectionPolicy");
            return BluetoothProfile.CONNECTION_POLICY_FORBIDDEN;
        }
        @Override public int getAudioState(BluetoothDevice device, AttributionSource source) {
            privileged(source, "Headset.getAudioState");
            return BluetoothHeadset.STATE_AUDIO_DISCONNECTED;
        }
        /** Android has no active headset to open SCO audio with: a headset's call profile is the desktop's to switch to */
        @Override public int connectAudio(AttributionSource source) {
            if (!allowed(source, "Headset.connectAudio")) return BluetoothStatusCodes.ERROR_MISSING_BLUETOOTH_CONNECT_PERMISSION;
            privileged();
            return BluetoothStatusCodes.ERROR_NO_ACTIVE_DEVICES;
        }
        @Override public int disconnectAudio(AttributionSource source) {
            if (!allowed(source, "Headset.disconnectAudio")) return BluetoothStatusCodes.ERROR_MISSING_BLUETOOTH_CONNECT_PERMISSION;
            privileged();
            return BluetoothStatusCodes.ERROR_NO_ACTIVE_DEVICES;
        }
        /** HeadsetService's flag of what Android's telephony allows; kept, with no SCO audio it decides nothing */
        @Override public void setAudioRouteAllowed(boolean allowed, AttributionSource source) {
            if (privileged(source, "Headset.setAudioRouteAllowed")) mRouteAllowed = allowed;
        }
        @Override public boolean getAudioRouteAllowed(AttributionSource source) {
            return privileged(source, "Headset.getAudioRouteAllowed") && mRouteAllowed;
        }
        /** The codec of a call is PipeWire's to choose */
        @Override public int getCodecType(BluetoothDevice device, AttributionSource source) {
            allowed(source, "Headset.getCodecType");
            return BluetoothHeadset.CODEC_TYPE_UNSUPPORTED;
        }
        @Override public boolean startScoUsingVirtualVoiceCall(AttributionSource source) {
            if (!allowed(source, "Headset.startScoUsingVirtualVoiceCall")) return false;
            mService.enforceCallingOrSelfPermission(MODIFY_PHONE_STATE, null);
            desktops("Headset.startScoUsingVirtualVoiceCall");
            return false;
        }
        @Override public boolean stopScoUsingVirtualVoiceCall(AttributionSource source) {
            if (!allowed(source, "Headset.stopScoUsingVirtualVoiceCall")) return false;
            mService.enforceCallingOrSelfPermission(MODIFY_PHONE_STATE, null);
            return false;
        }
        @Override public boolean setActiveDevice(BluetoothDevice device, AttributionSource source) {
            if (!allowed(source, "Headset.setActiveDevice")) return false;
            mService.enforceCallingOrSelfPermission(MODIFY_PHONE_STATE, null);
            desktops("Headset.setActiveDevice");
            return false;
        }
        @Override public BluetoothDevice getActiveDevice(AttributionSource source) {
            allowed(source, "Headset.getActiveDevice");
            return null;
        }
        @Override public boolean isInbandRingingEnabled(AttributionSource source) {
            privileged(source, "Headset.isInbandRingingEnabled");
            return false;
        }
        @Override public boolean isNoiseReductionSupported(BluetoothDevice device, AttributionSource source) {
            allowed(source, "Headset.isNoiseReductionSupported");
            return false;
        }
        @Override public boolean isVoiceRecognitionSupported(BluetoothDevice device, AttributionSource source) {
            allowed(source, "Headset.isVoiceRecognitionSupported");
            return false;
        }
    };
}

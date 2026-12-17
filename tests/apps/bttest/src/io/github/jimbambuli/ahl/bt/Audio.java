package io.github.jimbambuli.ahl.bt;

import android.bluetooth.BluetoothA2dp;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothHeadset;
import android.bluetooth.BluetoothProfile;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.media.AudioAttributes;
import android.media.AudioDeviceCallback;
import android.media.AudioDeviceInfo;
import android.media.AudioFormat;
import android.media.AudioManager;
import android.media.AudioTrack;
import java.util.ArrayList;
import java.util.List;

/** Bluetooth audio as apps see it (public SDK only): the audio devices, the profiles A2DP and Headset, a tone, what an app may ask for */
final class Audio {
    private static boolean watching;
    private static volatile AudioTrack track;

    private static String describe(AudioDeviceInfo d) {
        return "[" + d.getType() + (d.isSink() ? " sink '" : " source '") + d.getProductName() + "' addr '" + d.getAddress() + "']";
    }
    private static String describe(AudioDeviceInfo[] l) { StringBuilder s = new StringBuilder(); for (AudioDeviceInfo d : l) s.append(describe(d)); return s.toString(); }
    private static AudioDeviceInfo a2dp(AudioManager am) {
        for (AudioDeviceInfo d : am.getDevices(AudioManager.GET_DEVICES_OUTPUTS)) if (d.getType() == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP) return d;
        return null;
    }

    /** The output devices, Bluetooth's audio state at AudioManager, the profiles' devices */
    static void state(Main m) throws Exception {
        AudioManager am = m.getSystemService(AudioManager.class);
        Main.log("audio outputs " + describe(am.getDevices(AudioManager.GET_DEVICES_OUTPUTS)));
        Main.log("audio inputs " + describe(am.getDevices(AudioManager.GET_DEVICES_INPUTS)));
        Main.log("audio a2dpOn " + am.isBluetoothA2dpOn() + " scoOn " + am.isBluetoothScoOn() + " scoAvailable " + am.isBluetoothScoAvailableOffCall()
                + " music " + am.getStreamVolume(AudioManager.STREAM_MUSIC) + "/" + am.getStreamMaxVolume(AudioManager.STREAM_MUSIC));
        List<Integer> comm = new ArrayList<>();
        for (AudioDeviceInfo d : am.getAvailableCommunicationDevices()) comm.add(d.getType());
        Main.log("audio communication devices " + comm);
        if (m.ad == null) { Main.log("audio no adapter"); return; }
        BluetoothA2dp a = (BluetoothA2dp) m.proxy(BluetoothProfile.A2DP);
        if (a != null) {
            List<BluetoothDevice> l = a.getConnectedDevices();
            Main.log("audio a2dp connected " + Main.addresses(l) + " state " + m.ad.getProfileConnectionState(BluetoothProfile.A2DP)
                    + (l.isEmpty() ? "" : " device " + a.getConnectionState(l.get(0)) + " playing " + a.isA2dpPlaying(l.get(0)) + " name " + l.get(0).getName())
                    + " matching " + Main.addresses(a.getDevicesMatchingConnectionStates(new int[] {BluetoothProfile.STATE_CONNECTED})));
        } else Main.log("audio a2dp no proxy");
        BluetoothHeadset h = (BluetoothHeadset) m.proxy(BluetoothProfile.HEADSET);
        if (h != null) {
            List<BluetoothDevice> l = h.getConnectedDevices();
            Main.log("audio headset connected " + Main.addresses(l) + " state " + m.ad.getProfileConnectionState(BluetoothProfile.HEADSET)
                    + (l.isEmpty() ? "" : " audio " + h.isAudioConnected(l.get(0))));
        } else Main.log("audio headset no proxy");
    }

    /** From now: devices that come and go, AUDIO_BECOMING_NOISY, the profiles' and SCO's broadcasts */
    static void watch(Main m) {
        if (watching) return;
        watching = true;
        AudioManager am = m.getSystemService(AudioManager.class);
        am.registerAudioDeviceCallback(new AudioDeviceCallback() {
            @Override public void onAudioDevicesAdded(AudioDeviceInfo[] l) { Main.log("devcb added " + describe(l)); }
            @Override public void onAudioDevicesRemoved(AudioDeviceInfo[] l) { Main.log("devcb removed " + describe(l)); }
        }, m.h);
        IntentFilter f = new IntentFilter();
        for (String a : new String[] {AudioManager.ACTION_AUDIO_BECOMING_NOISY, AudioManager.ACTION_SCO_AUDIO_STATE_UPDATED, BluetoothA2dp.ACTION_CONNECTION_STATE_CHANGED,
                BluetoothA2dp.ACTION_PLAYING_STATE_CHANGED, BluetoothHeadset.ACTION_CONNECTION_STATE_CHANGED, BluetoothHeadset.ACTION_AUDIO_STATE_CHANGED,
                "android.bluetooth.a2dp.profile.action.ACTIVE_DEVICE_CHANGED"}) f.addAction(a);
        m.getApplicationContext().registerReceiver(new BroadcastReceiver() {
            @Override public void onReceive(Context c, Intent i) {
                BluetoothDevice d = i.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE);
                String a = i.getAction();
                Main.log("audio recv " + a.substring(a.lastIndexOf('.') + 1) + (a.contains(".a2dp.") ? " a2dp" : a.contains(".headset.") ? " headset" : "") + " " + Main.address(d)
                        + " " + i.getIntExtra(BluetoothProfile.EXTRA_PREVIOUS_STATE, -1) + " " + i.getIntExtra(BluetoothProfile.EXTRA_STATE, i.getIntExtra(AudioManager.EXTRA_SCO_AUDIO_STATE, -1)));
            }
        }, f, Context.RECEIVER_EXPORTED);
        Main.log("audio watching");
    }

    /** A 440 Hz tone of ms milliseconds on a media track, in a thread of its own; "tone done" with the frames written */
    static void tone(int ms) { tone(null, ms, 0); }

    /** The same with the output device of that type preferred for the track from its start ("tone preferred" with the
     *  device), as an app that plays to a device it chose (type 0: none) */
    static void tone(Main m, int ms, int type) {
        final int rate = 48000;
        AudioTrack t = new AudioTrack.Builder()
                .setAudioAttributes(new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
                .setAudioFormat(new AudioFormat.Builder().setSampleRate(rate).setEncoding(AudioFormat.ENCODING_PCM_16BIT).setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build())
                .setBufferSizeInBytes(Math.max(AudioTrack.getMinBufferSize(rate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT), 9600))
                .setTransferMode(AudioTrack.MODE_STREAM).build();
        track = t;
        if (type != 0) {
            AudioDeviceInfo p = null;
            for (AudioDeviceInfo d : m.getSystemService(AudioManager.class).getDevices(AudioManager.GET_DEVICES_OUTPUTS)) if (d.getType() == type) p = d;
            Main.log("tone preferred " + (p == null ? "none" : describe(p) + " " + t.setPreferredDevice(p)));
        }
        new Thread(() -> {
            short[] block = new short[rate / 10];
            for (int i = 0; i < block.length; i++) block[i] = (short) (12000 * Math.sin(2 * Math.PI * 440 * i / rate));
            long frames = 0, t0 = System.nanoTime();
            int error = 0;
            t.play();
            AudioDeviceInfo routed = null;
            for (int n = 0; n < ms / 100 && error >= 0; n++) {
                error = t.write(block, 0, block.length);
                if (error > 0) frames += error;
                if (n == 5) { routed = t.getRoutedDevice(); Main.log("tone routed " + (routed == null ? "null" : describe(routed))); }
            }
            t.stop(); t.release();
            if (track == t) track = null;
            Main.log("tone done frames " + frames + " of " + (long) ms * rate / 1000 + " in " + (System.nanoTime() - t0) / 1000000 + " ms error " + Math.min(error, 0));
        }, "tone").start();
        Main.log("tone started");
    }

    /** What on a phone would move the sound or switch the headset: a track's preferred device, the communication device, SCO,
     *  the A2DP profile's hidden connect, disconnect and setActiveDevice. Each result is logged; none may change the desktop. */
    static void ask(Main m) throws Exception {
        AudioManager am = m.getSystemService(AudioManager.class);
        AudioDeviceInfo d = a2dp(am);
        AudioTrack t = track;
        Main.log("ask preferred " + (t == null || d == null ? "none" : String.valueOf(t.setPreferredDevice(d))));
        Thread.sleep(500);
        if (t != null && track == t) { AudioDeviceInfo r = t.getRoutedDevice(); Main.log("ask routed " + (r == null ? "null" : describe(r))); }
        for (AudioDeviceInfo c : am.getAvailableCommunicationDevices()) {
            if (c.getType() == AudioDeviceInfo.TYPE_BLUETOOTH_SCO || c.getType() == AudioDeviceInfo.TYPE_BLE_HEADSET || c.getType() == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP) {
                Main.log("ask communication " + c.getType() + " " + am.setCommunicationDevice(c));
            }
        }
        am.startBluetoothSco();
        Thread.sleep(1500);
        Main.log("ask sco on " + am.isBluetoothScoOn());
        am.stopBluetoothSco();
        if (m.ad == null) return;
        BluetoothDevice classic = m.ad.getRemoteDevice(Main.CLASSIC);
        BluetoothA2dp a = (BluetoothA2dp) m.proxy(BluetoothProfile.A2DP);
        for (String name : new String[] {"connect", "disconnect", "setActiveDevice"}) {
            m.try_("a2dp " + name, () -> BluetoothA2dp.class.getMethod(name, BluetoothDevice.class).invoke(a, classic));
        }
        BluetoothHeadset h = (BluetoothHeadset) m.proxy(BluetoothProfile.HEADSET);
        m.try_("headset startVoiceRecognition", () -> h.startVoiceRecognition(classic));
        m.try_("headset connect", () -> BluetoothHeadset.class.getMethod("connect", BluetoothDevice.class).invoke(h, classic));
    }

    private Audio() {}
}

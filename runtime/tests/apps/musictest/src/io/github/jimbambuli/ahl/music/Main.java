package io.github.jimbambuli.ahl.music;

import android.app.Activity;
import android.content.ActivityNotFoundException;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.media.AudioAttributes;
import android.media.AudioFormat;
import android.media.AudioTrack;
import android.media.audiofx.AudioEffect;
import android.media.midi.MidiDevice;
import android.media.midi.MidiDeviceInfo;
import android.media.midi.MidiInputPort;
import android.media.midi.MidiManager;
import android.media.midi.MidiOutputPort;
import android.media.midi.MidiReceiver;
import android.os.Bundle;
import android.os.Handler;
import android.os.HandlerThread;
import android.util.Log;
import java.io.IOException;
import java.util.Arrays;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;

/** Test app of the parts midi and musicfx: the MIDI devices through the SDK and the NDK, a tone with the equalizer page of its audio session. Commands: extra "do", separated by ";", arguments by ",". */
public final class Main extends Activity {
    private static final LinkedBlockingQueue<byte[]> GOT = new LinkedBlockingQueue<>();
    private static MidiManager midi;
    private static MidiDevice device;
    private static MidiInputPort[] ins = {};
    private static MidiOutputPort[] outs = {};
    private static volatile AudioTrack track;
    private static Thread player;
    private static volatile boolean quiet;
    private static Handler handler;
    private static Main top;

    private static void log(String s) { Log.i("MUSIC", "MUSIC " + s); }

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        if (handler == null) {
            HandlerThread t = new HandlerThread("commands"); t.start();
            handler = new Handler(t.getLooper());
        }
        onNewIntent(getIntent());
    }

    @Override protected void onNewIntent(Intent i) {
        top = this;
        String c = i.getStringExtra("do");
        if (c != null) handler.post(() -> {
            for (String x : c.split(";")) try { run(x.split(",")); } catch (Throwable e) { log("FAILED " + x + " " + e); }
            log("done " + c);
        });
    }

    private static String hex(byte[] b, int offset, int n) {
        StringBuilder s = new StringBuilder();
        for (int i = 0; i < n; i++) s.append(String.format(" %02x", b[offset + i]));
        return s.toString();
    }
    private static byte[] bytes(String hex) {
        byte[] b = new byte[hex.length() / 2];
        for (int i = 0; i < b.length; i++) b[i] = (byte) Integer.parseInt(hex.substring(2 * i, 2 * i + 2), 16);
        return b;
    }
    private static String text(MidiDeviceInfo d) {
        StringBuilder s = new StringBuilder("\"" + d.getProperties().getString(MidiDeviceInfo.PROPERTY_NAME) + "\" type " + d.getType() + " in " + d.getInputPortCount() + " out " + d.getOutputPortCount() + " ports");
        for (MidiDeviceInfo.PortInfo p : d.getPorts()) s.append(p.getType() == MidiDeviceInfo.PortInfo.TYPE_INPUT ? " in:" : " out:").append(p.getName());
        return s.toString();
    }

    private void run(String[] c) throws Exception {
        switch (c[0]) {
            case "list": {
                boolean feature = getPackageManager().hasSystemFeature(PackageManager.FEATURE_MIDI);
                long t = System.nanoTime();
                boolean first = midi == null;
                midi = getSystemService(MidiManager.class);
                if (midi == null) { log("feature " + feature + " no MidiManager"); return; }
                MidiDeviceInfo[] l = midi.getDevices();
                log("feature " + feature + " devices " + l.length + " in " + (System.nanoTime() - t) / 1000000 + " ms");
                for (MidiDeviceInfo d : l) log("device " + text(d));
                if (first) midi.registerDeviceCallback(new MidiManager.DeviceCallback() {
                    @Override public void onDeviceAdded(MidiDeviceInfo d) { log("added " + text(d)); }
                    @Override public void onDeviceRemoved(MidiDeviceInfo d) { log("removed " + text(d)); }
                }, new Handler(getMainLooper()));
                return;
            }
            case "open": {   // NAME: every port of the device
                open(c[1]);
                ins = new MidiInputPort[device.getInfo().getInputPortCount()];
                outs = new MidiOutputPort[device.getInfo().getOutputPortCount()];
                for (int i = 0; i < ins.length; i++) ins[i] = device.openInputPort(i);
                for (int i = 0; i < outs.length; i++) {
                    final int port = i;
                    outs[i] = device.openOutputPort(i);
                    outs[i].connect(new MidiReceiver() {
                        @Override public void onSend(byte[] b, int offset, int n, long time) {
                            long now = System.nanoTime();
                            GOT.add(Arrays.copyOfRange(b, offset, offset + n));
                            if (!quiet) log("got " + port + hex(b, offset, n) + " age_us " + (now - time) / 1000 + " at " + now);
                        }
                    });
                }
                log("opened " + c[1]);
                return;
            }
            case "send": send(Integer.parseInt(c[1]), bytes(c[2]), 0); return;   // PORT HEX [MS]: MS later
            case "later": send(Integer.parseInt(c[1]), bytes(c[2]), System.nanoTime() + Long.parseLong(c[3]) * 1000000); return;
            case "sleep": Thread.sleep(Long.parseLong(c[1])); return;
            case "echo": {   // N: notes to port 0 and their echo: the time there and back
                int n = Integer.parseInt(c[1]);
                double[] ms = new double[n];
                int lost = 0;
                GOT.clear(); quiet = true;
                for (int i = 0; i < n; i++) {
                    long t = System.nanoTime();
                    ins[0].send(new byte[] {(byte) 0x90, (byte) (i % 100), 64}, 0, 3);
                    if (GOT.poll(500, TimeUnit.MILLISECONDS) == null) lost++;
                    ms[i] = (System.nanoTime() - t) / 1e6;
                    Thread.sleep(7);
                }
                quiet = false;
                Arrays.sort(ms);
                log(String.format(java.util.Locale.ROOT, "echo %d lost %d median %.1f ms p95 %.1f ms max %.1f ms", n, lost, ms[n / 2], ms[n * 95 / 100], ms[n - 1]));
                return;
            }
            case "exclusive": {   // N: a system exclusive message of N bytes and its echo
                byte[] x = new byte[Integer.parseInt(c[1])];
                for (int i = 0; i < x.length; i++) x[i] = (byte) (i % 125);
                x[0] = (byte) 0xf0; x[x.length - 1] = (byte) 0xf7;
                GOT.clear(); quiet = true;
                ins[0].send(x, 0, x.length);
                java.io.ByteArrayOutputStream o = new java.io.ByteArrayOutputStream();
                for (byte[] b; o.size() < x.length && (b = GOT.poll(1, TimeUnit.SECONDS)) != null; ) o.write(b);
                quiet = false;
                log("exclusive " + x.length + " back " + o.size() + " same " + Arrays.equals(x, o.toByteArray()));
                return;
            }
            case "native": {   // NAME: the NDK's AMidi on the device
                open(c[1]);
                System.loadLibrary("musictest");
                log("native " + amidi(device));
                device.close(); device = null;
                return;
            }
            case "close":
                for (MidiInputPort p : ins) if (p != null) p.close();
                for (MidiOutputPort p : outs) if (p != null) p.close();
                ins = new MidiInputPort[0]; outs = new MidiOutputPort[0];
                if (device != null) device.close();
                device = null;
                return;
            case "tone": tone(); return;
            case "stop": { AudioTrack t = track; track = null; player.join(); t.stop(); t.release(); return; }
            case "panel": {   // what a music app's button "Equalizer" does
                Intent i = new Intent(AudioEffect.ACTION_DISPLAY_AUDIO_EFFECT_CONTROL_PANEL).putExtra(AudioEffect.EXTRA_AUDIO_SESSION, track.getAudioSessionId())
                        .putExtra(AudioEffect.EXTRA_PACKAGE_NAME, getPackageName()).putExtra(AudioEffect.EXTRA_CONTENT_TYPE, AudioEffect.CONTENT_TYPE_MUSIC);
                android.content.ComponentName n = i.resolveActivity(getPackageManager());
                try { top.startActivityForResult(i, 1); log("panel " + n); } catch (ActivityNotFoundException e) { log("panel none"); }
                return;
            }
            case "session": sendBroadcast(new Intent("open".equals(c[1]) ? AudioEffect.ACTION_OPEN_AUDIO_EFFECT_CONTROL_SESSION : AudioEffect.ACTION_CLOSE_AUDIO_EFFECT_CONTROL_SESSION)
                        .setPackage("com.android.musicfx").putExtra(AudioEffect.EXTRA_AUDIO_SESSION, track.getAudioSessionId())
                        .putExtra(AudioEffect.EXTRA_PACKAGE_NAME, getPackageName()).putExtra(AudioEffect.EXTRA_CONTENT_TYPE, AudioEffect.CONTENT_TYPE_MUSIC)); return;
            default: log("FAILED no command " + c[0]);
        }
    }

    private static void send(int port, byte[] b, long time) throws IOException {
        log("send " + port + hex(b, 0, b.length) + " at " + System.nanoTime() + " for " + time);
        ins[port].send(b, 0, b.length, time);
    }

    private void open(String name) throws Exception {
        for (MidiDeviceInfo d : midi.getDevices()) if (name.equals(d.getProperties().getString(MidiDeviceInfo.PROPERTY_NAME))) {
            CompletableFuture<MidiDevice> f = new CompletableFuture<>();
            midi.openDevice(d, f::complete, new Handler(getMainLooper()));
            device = f.get(10, TimeUnit.SECONDS);
            return;
        }
        throw new IOException("no device " + name);
    }

    private static native String amidi(MidiDevice d);

    /** 60 Hz, 1 kHz and 10 kHz of the same level, until "stop" */
    private static void tone() {
        int rate = 48000;
        AudioTrack t = track = new AudioTrack.Builder().setAudioAttributes(new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
                .setAudioFormat(new AudioFormat.Builder().setSampleRate(rate).setChannelMask(AudioFormat.CHANNEL_OUT_STEREO).setEncoding(AudioFormat.ENCODING_PCM_16BIT).build()).build();
        short[] s = new short[2 * rate];
        for (int i = 0; i < rate; i++) {
            double p = 2 * Math.PI * i / rate;
            s[2 * i] = s[2 * i + 1] = (short) (1500 * (Math.sin(60 * p) + Math.sin(1000 * p) + Math.sin(10000 * p)));
        }
        t.play();
        player = new Thread(() -> { while (track == t) if (t.write(s, 0, s.length) < 0) break; }, "tone");
        player.start();
        log("tone session " + t.getAudioSessionId());
    }
}

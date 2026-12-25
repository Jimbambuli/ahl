package io.github.jimbambuli.ahl.call;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Person;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.media.AudioAttributes;
import android.media.AudioDeviceInfo;
import android.media.AudioFocusRequest;
import android.media.AudioFormat;
import android.media.AudioManager;
import android.media.AudioRecord;
import android.media.AudioTrack;
import android.media.MediaRecorder;
import android.net.Uri;
import android.os.Bundle;
import android.os.OutcomeReceiver;
import android.telecom.CallAttributes;
import android.telecom.CallControl;
import android.telecom.CallControlCallback;
import android.telecom.CallEndpoint;
import android.telecom.CallEventCallback;
import android.telecom.CallException;
import android.telecom.DisconnectCause;
import android.telecom.PhoneAccount;
import android.telecom.PhoneAccountHandle;
import android.telecom.TelecomManager;
import java.util.List;
import java.util.function.Consumer;

/** One call as a messenger has it: reported to Telecom, its notification with ringtone and full-screen intent, voice in and out while it is active. */
class Phone {
    private static Phone one;
    static synchronized Phone of(Context c) { if (one == null) one = new Phone(c.getApplicationContext()); return one; }
    static void log(String s) { android.util.Log.i("AhlTest", "CALL " + s); }

    final Context c;
    final TelecomManager tm;
    final AudioManager am;
    final NotificationManager nm;
    final boolean tx;
    final PhoneAccountHandle handle;
    boolean holds;
    volatile Calls.Conn conn;
    volatile CallControl control;
    private List<CallEndpoint> endpoints = List.of();
    private volatile boolean voice;

    Phone(Context c) {
        this.c = c;
        tm = c.getSystemService(TelecomManager.class);
        am = c.getSystemService(AudioManager.class);
        nm = c.getSystemService(NotificationManager.class);
        tx = c.getPackageName().endsWith("2");
        handle = new PhoneAccountHandle(tx ? new ComponentName(c.getPackageName(), c.getPackageName() + ".Tx") : new ComponentName(c, Calls.class), "me");
        tm.registerPhoneAccount(PhoneAccount.builder(handle, tx ? "Calltest two" : "Calltest one").setCapabilities(PhoneAccount.CAPABILITY_SELF_MANAGED
                | (tx ? PhoneAccount.CAPABILITY_SUPPORTS_TRANSACTIONAL_OPERATIONS : 0)).build());
        NotificationChannel ring = new NotificationChannel("ring", "Calls", NotificationManager.IMPORTANCE_HIGH);
        ring.setSound(Uri.parse("android.resource://" + c.getPackageName() + "/raw/ring"), new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE).build());
        nm.createNotificationChannel(ring);
        nm.createNotificationChannel(new NotificationChannel("ongoing", "Ongoing", NotificationManager.IMPORTANCE_LOW));
        log("feature " + c.getPackageManager().hasSystemFeature(PackageManager.FEATURE_TELECOM) + " account " + tm.getOwnSelfManagedPhoneAccounts().contains(handle));
    }

    void run(String what) {
        try {
            Uri from = Uri.parse("sip:anna@example.org");
            switch (what) {
                case "ring": case "ringhold": {
                    holds = what.equals("ringhold");
                    log("permitted " + tm.isIncomingCallPermitted(handle));
                    if (tx) { add(CallAttributes.DIRECTION_INCOMING, from); break; }
                    Bundle x = new Bundle();
                    x.putParcelable(TelecomManager.EXTRA_INCOMING_CALL_ADDRESS, from);
                    tm.addNewIncomingCall(handle, x);
                    break;
                }
                case "dial": case "dialhold": {
                    holds = what.equals("dialhold");
                    if (tx) { add(CallAttributes.DIRECTION_OUTGOING, from); break; }
                    Bundle x = new Bundle();
                    x.putParcelable(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE, handle);
                    tm.placeCall(from, x);
                    break;
                }
                case "answer":
                    if (conn != null) { conn.setActive(); active(); }
                    if (control != null) control.answer(CallAttributes.AUDIO_CALL, c.getMainExecutor(), new Result("answer", this::active));
                    break;
                case "decline": case "hangup": {
                    int cause = what.equals("decline") ? DisconnectCause.REJECTED : DisconnectCause.LOCAL;
                    if (conn != null) conn.finish(cause);
                    if (control != null) control.disconnect(new DisconnectCause(cause), c.getMainExecutor(), new Result("disconnect", this::over));
                    break;
                }
                case "route":   // the next endpoint
                    if (endpoints.size() < 2) { log("route none"); break; }
                    CallEndpoint e = endpoints.get(endpoints.size() - 1);
                    if (conn != null) conn.requestCallEndpointChange(e, c.getMainExecutor(), new OutcomeReceiver<Void, android.telecom.CallEndpointException>() {
                        @Override public void onResult(Void v) { log("route ok " + e.getEndpointName()); }
                        @Override public void onError(android.telecom.CallEndpointException x) { log("route error " + x.getCode()); }
                    });
                    if (control != null) control.requestCallEndpointChange(e, c.getMainExecutor(), new Result("route", null));
                    break;
                case "state": {
                    AudioDeviceInfo d = am.getCommunicationDevice();
                    StringBuilder b = new StringBuilder();
                    for (AudioDeviceInfo i : am.getAvailableCommunicationDevices()) b.append(' ').append(i.getType()).append('/').append(i.getProductName());
                    log("state mode " + am.getMode() + " device " + (d == null ? null : d.getType() + "/" + d.getProductName()) + " of" + b);
                    break;
                }
                case "close": if (Main.shown != null) Main.shown.finishAndRemoveTask(); break;
                case "music": music(); break;
                case "record": sound(true); break;
                // by the app itself, beyond the grace period of the broadcast: the call's service and microphone anew, a music app's next title
                case "later": new android.os.Handler(c.getMainLooper()).postDelayed(this::again, 15000); break;
            }
        } catch (Exception e) { log(what + " " + e); }
    }

    private void add(int direction, Uri from) {
        CallAttributes a = new CallAttributes.Builder(handle, direction, "Berta", from).setCallCapabilities(CallAttributes.SUPPORTS_SET_INACTIVE).build();
        tm.addCall(a, c.getMainExecutor(), new OutcomeReceiver<CallControl, CallException>() {
            @Override public void onResult(CallControl cc) {
                control = cc;
                log("control");
                if (direction == CallAttributes.DIRECTION_INCOMING) ringing();
                else cc.setActive(c.getMainExecutor(), new Result("active", Phone.this::active));
            }
            @Override public void onError(CallException e) { log("add error " + e.getCode()); }
        }, new CallControlCallback() {
            @Override public void onSetActive(Consumer<Boolean> w) { log("telecom active"); sound(true); w.accept(true); }
            @Override public void onSetInactive(Consumer<Boolean> w) { log("telecom inactive"); sound(false); w.accept(true); }
            @Override public void onAnswer(int v, Consumer<Boolean> w) { log("telecom answer"); w.accept(true); active(); }
            @Override public void onDisconnect(DisconnectCause d, Consumer<Boolean> w) { log("telecom disconnect"); w.accept(true); over(); }
            @Override public void onCallStreamingStarted(Consumer<Boolean> w) { w.accept(false); }
        }, new CallEventCallback() {
            @Override public void onCallEndpointChanged(CallEndpoint e) { log("endpoint " + e.getEndpointType() + " " + e.getEndpointName()); }
            @Override public void onAvailableCallEndpointsChanged(List<CallEndpoint> l) { endpoints(l); }
            @Override public void onMuteStateChanged(boolean m) { log("muted " + m); }
            @Override public void onCallStreamingFailed(int r) {}
            @Override public void onEvent(String e, Bundle x) {}
        });
    }
    private class Result implements OutcomeReceiver<Void, CallException> {
        final String what; final Runnable next;
        Result(String what, Runnable next) { this.what = what; this.next = next; }
        @Override public void onResult(Void v) { log(what + " ok"); if (next != null) next.run(); }
        @Override public void onError(CallException e) { log(what + " error " + e.getCode()); }
    }

    void endpoints(List<CallEndpoint> l) {
        endpoints = l;
        StringBuilder b = new StringBuilder("endpoints");
        for (CallEndpoint e : l) b.append(' ').append(e.getEndpointType()).append('/').append(e.getEndpointName());
        log(b.toString());
    }

    Notification note(boolean incoming) {
        PendingIntent open = PendingIntent.getActivity(c, 0, new Intent(c, Main.class), PendingIntent.FLAG_IMMUTABLE);
        PendingIntent answer = PendingIntent.getActivity(c, 1, new Intent(c, Main.class).putExtra("do", "answer"), PendingIntent.FLAG_IMMUTABLE);
        PendingIntent end = PendingIntent.getBroadcast(c, incoming ? 2 : 3, new Intent(c, Cmd.class).putExtra("do", incoming ? "decline" : "hangup"), PendingIntent.FLAG_IMMUTABLE);
        Person who = new Person.Builder().setName(tx ? "Berta" : "Anna").setImportant(true).build();
        Notification.Builder b = new Notification.Builder(c, incoming ? "ring" : "ongoing").setSmallIcon(android.R.drawable.sym_call_incoming).setOngoing(true)
                .setCategory(Notification.CATEGORY_CALL)
                .setStyle(incoming ? Notification.CallStyle.forIncomingCall(who, end, answer) : Notification.CallStyle.forOngoingCall(who, end));
        if (incoming) b.setFullScreenIntent(open, true); else b.setContentIntent(open);
        Notification n = b.build();
        if (incoming) n.flags |= Notification.FLAG_INSISTENT;
        return n;
    }
    void ringing() { nm.notify(1, note(true)); log("ringing"); }
    void active() {
        log("active");
        c.startForegroundService(new Intent(c, Ongoing.class));
        sound(true);
    }
    private void again() {
        sound(false);
        c.stopService(new Intent(c, Ongoing.class));
        c.stopService(new Intent(c, Player.class));
        new android.os.Handler(c.getMainLooper()).postDelayed(() -> {
            log("again");
            try {
                c.startForegroundService(new Intent(c, Player.class).putExtra("title", "next"));
                c.startForegroundService(new Intent(c, Ongoing.class));
            } catch (RuntimeException e) { log("again " + e); }
            sound(true);
        }, 1500);
    }
    private void over() { control = null; ended(); }
    void ended() {
        sound(false);
        c.stopService(new Intent(c, Ongoing.class));
        nm.cancel(1);
        log("ended");
    }

    /** The voice: 440 Hz out, the microphone in (its peak in the log). */
    synchronized void sound(boolean on) {
        if (on == voice) return;
        voice = on;
        if (!on) return;
        new Thread(() -> {
            AudioTrack t = tone(AudioAttributes.USAGE_VOICE_COMMUNICATION, 440);
            AudioRecord r = new AudioRecord(MediaRecorder.AudioSource.VOICE_COMMUNICATION, 48000, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, 48000);
            r.startRecording();
            short[] in = new short[24000];
            while (voice) {
                int n = r.read(in, 0, in.length), peak = 0;
                for (int i = 0; i < n; i++) peak = Math.max(peak, Math.abs(in[i]));
                log("microphone " + n + " peak " + peak);
                if (n <= 0) break;
            }
            r.release(); t.release();
        }, "voice").start();
    }
    private static AudioTrack tone(int usage, double hz) {
        short[] s = new short[48000];
        for (int i = 0; i < s.length; i++) s[i] = (short) (8000 * Math.sin(2 * Math.PI * hz * i / 48000));
        AudioTrack t = new AudioTrack.Builder().setAudioAttributes(new AudioAttributes.Builder().setUsage(usage).build())
                .setAudioFormat(new AudioFormat.Builder().setSampleRate(48000).setEncoding(AudioFormat.ENCODING_PCM_16BIT).setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build())
                .setTransferMode(AudioTrack.MODE_STATIC).setBufferSizeInBytes(s.length * 2).build();
        t.write(s, 0, s.length);
        t.setLoopPoints(0, s.length, -1);
        t.play();
        return t;
    }
    /** A player beside the calls, which pauses as it loses the focus. */
    private void music() {
        AudioTrack t = tone(AudioAttributes.USAGE_MEDIA, 1500);
        int r = am.requestAudioFocus(new AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).build())
                .setOnAudioFocusChangeListener(f -> { log("music focus " + f); if (f > 0) t.play(); else t.pause(); }).build());
        log("music " + r);
    }
}

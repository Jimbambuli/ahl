package ahl;

/** The system side of the app buses of AHL's audio HAL (AHL draft 7.2 §7): every running app plays on a PipeWire node of its own; the HAL offers 32 output buses ("bus0" to "bus31") beside the shared output, and this class assigns an app's uid to a bus. The system's notification sounds have one too. */
final class AppAudio {
    static final int BUSES = 32;
    private static final java.util.concurrent.ExecutorService WORK = java.util.concurrent.Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "app-audio"); t.setDaemon(true); return t;
    });
    private static final android.media.audiopolicy.AudioPolicy[] POLICY = new android.media.audiopolicy.AudioPolicy[BUSES];
    private static final int[] UID = new int[BUSES];
    private static final int[] NOTIFICATION = {android.media.AudioAttributes.USAGE_NOTIFICATION, android.media.AudioAttributes.USAGE_NOTIFICATION_EVENT,
            android.media.AudioAttributes.USAGE_NOTIFICATION_RINGTONE};
    private static android.content.Context ctx;

    static void start(android.content.Context c, com.android.server.am.ActivityManagerService ams) {
        ctx = c;
        ams.registerUidObserver(new android.app.IUidObserver.Stub() {
            @Override public void onUidStateChanged(int uid, int procState, long seq, int capability) {
                if (android.os.UserHandle.isApp(uid)) WORK.execute(() -> assign(uid));
            }
            @Override public void onUidGone(int uid, boolean disabled) {
                if (android.os.UserHandle.isApp(uid)) WORK.execute(() -> release(uid));
            }
            @Override public void onUidActive(int uid) {}
            @Override public void onUidIdle(int uid, boolean disabled) {}
            @Override public void onUidCachedChanged(int uid, boolean cached) {}
            @Override public void onUidProcAdjChanged(int uid, int adj) {}
        }, android.app.ActivityManager.UID_OBSERVER_PROCSTATE | android.app.ActivityManager.UID_OBSERVER_GONE,
                android.app.ActivityManager.PROCESS_STATE_UNKNOWN, "android");
        WORK.execute(() -> assign(android.os.Process.SYSTEM_UID));
        // an AudioManager of its own: each has one such callback
        new android.media.AudioManager(c).setAudioServerStateCallback(WORK, new android.media.AudioManager.AudioServerStateCallback() {
            @Override public void onAudioServerUp() { restore(); }
        });
    }

    private static void restore() {
        android.media.AudioManager am = ctx.getSystemService(android.media.AudioManager.class);
        for (int i = 0; i < BUSES; i++) if (UID[i] != 0) {
            label(am, "bus" + i, UID[i]);
            am.setParameters("ahl_app_bus" + i + "=" + UID[i]);
            D.log("app audio: uid " + UID[i] + " on bus" + i + " again");
        }
    }

    private static void assign(int uid) {
        int free = -1;
        for (int i = BUSES - 1; i >= 0; i--) {
            if (UID[i] == uid) return;
            if (UID[i] == 0) free = i;
        }
        if (free < 0) { D.log("app audio: no free bus for uid " + uid + ", it plays on the shared output"); return; }
        String bus = "bus" + free;
        android.media.AudioManager am = ctx.getSystemService(android.media.AudioManager.class);
        label(am, bus, uid);
        am.setParameters("ahl_app_" + bus + "=" + uid);
        try {
            android.media.audiopolicy.AudioMixingRule.Builder rule = new android.media.audiopolicy.AudioMixingRule.Builder()
                    .addMixRule(android.media.audiopolicy.AudioMixingRule.RULE_MATCH_UID, uid);
            // the system's: what it plays for notifications (DesktopSounds), a stream of the desktop's notification sounds (native/pipewire.c)
            if (uid == android.os.Process.SYSTEM_UID) for (int usage : NOTIFICATION)
                rule.addMixRule(android.media.audiopolicy.AudioMixingRule.RULE_MATCH_ATTRIBUTE_USAGE, new android.media.AudioAttributes.Builder().setUsage(usage).build());
            // linear PCM as the bus' mix port: APM matches a mix of a mixed output only for a PCM format (AudioPolicyMixCollection::mixMatch)
            int rate = android.media.AudioSystem.getPrimaryOutputSamplingRate();
            android.media.AudioFormat format = new android.media.AudioFormat.Builder()
                    .setEncoding(android.media.AudioFormat.ENCODING_PCM_16BIT).setSampleRate(rate > 0 ? rate : 44100)
                    .setChannelMask(android.media.AudioFormat.CHANNEL_OUT_STEREO).build();
            android.media.audiopolicy.AudioMix mix = new android.media.audiopolicy.AudioMix.Builder(rule.build()).setFormat(format)
                    .setRouteFlags(android.media.audiopolicy.AudioMix.ROUTE_FLAG_RENDER)
                    .setDevice(android.media.AudioSystem.DEVICE_OUT_BUS, bus).build();
            android.media.audiopolicy.AudioPolicy p = new android.media.audiopolicy.AudioPolicy.Builder(ctx).addMix(mix).build();
            int r = am.registerAudioPolicy(p);
            if (r != android.media.AudioManager.SUCCESS) { D.log("app audio: uid " + uid + " on " + bus + ": registerAudioPolicy " + r); return; }
            POLICY[free] = p; UID[free] = uid;
            D.log("app audio: uid " + uid + " on " + bus);
        } catch (RuntimeException e) { D.warn("app audio: uid " + uid + " on " + bus + ": " + e); }
    }

    private static void label(android.media.AudioManager am, String bus, int uid) {
        String[] pkgs = ctx.getPackageManager().getPackagesForUid(uid);
        if (pkgs == null || pkgs.length == 0) return;
        String pkg = pkgs[0], name = DesktopEntries.desktopName(ctx, pkg);
        boolean system = uid == android.os.Process.SYSTEM_UID;
        if (name == null && !system) return;
        String label = system ? "io.github.Jimbambuli.AHL\nAndroid\nio.github.Jimbambuli.AHL"
                : DesktopTasks.appId(pkg) + "\n" + name.replace('\n', ' ') + "\n" + DesktopEntries.PREFIX + pkg;
        StringBuilder hex = new StringBuilder();
        for (byte b : label.getBytes(java.nio.charset.StandardCharsets.UTF_8)) hex.append(String.format("%02x", b & 0xff));
        am.setParameters("ahl_label_" + bus + "=" + hex);
    }

    private static void release(int uid) {
        for (int i = 0; i < BUSES; i++) if (UID[i] == uid) {
            ctx.getSystemService(android.media.AudioManager.class).unregisterAudioPolicy(POLICY[i]);
            POLICY[i] = null; UID[i] = 0;
            D.log("app audio: uid " + uid + " gone, bus" + i + " free");
        }
    }
}

package ahl;

/** The system side of the app buses of AHL's audio HAL: every running app plays on a PipeWire node of its own; the HAL offers 32 output buses ("bus0" to "bus31") beside the shared output, and this class assigns an app's uid to a bus. The system's notification sounds have one too. */
final class AppAudio {
    static final int BUSES = 32;
    private static final java.util.concurrent.ExecutorService WORK = java.util.concurrent.Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "app-audio"); t.setDaemon(true); return t;
    });
    private static final android.media.audiopolicy.AudioPolicy[] POLICY = new android.media.audiopolicy.AudioPolicy[BUSES];
    private static final int[] UID = new int[BUSES];
    private static final java.util.concurrent.atomic.AtomicReferenceArray<String> APP = new java.util.concurrent.atomic.AtomicReferenceArray<>(BUSES);
    private static final int[] NOTIFICATION = {android.media.AudioAttributes.USAGE_NOTIFICATION, android.media.AudioAttributes.USAGE_NOTIFICATION_EVENT,
            android.media.AudioAttributes.USAGE_NOTIFICATION_RINGTONE};
    private static android.content.Context ctx;
    private static final java.util.Map<String, Integer> ADDED = new java.util.HashMap<>();   // newly installed packages' uids, as PACKAGE_ADDED told them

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
        android.content.IntentFilter f = new android.content.IntentFilter(android.content.Intent.ACTION_PACKAGE_ADDED);
        f.addDataScheme("package");
        // on the main thread behind AudioService's receiver, which was registered before
        c.registerReceiverForAllUsers(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context x, android.content.Intent i) {
                synchronized (ADDED) { ADDED.put(i.getData().getSchemeSpecificPart(), i.getIntExtra(android.content.Intent.EXTRA_UID, -1)); ADDED.notifyAll(); }
            }
        }, f, null, null);
    }

    /**
     * Waits (2 s at most) until AudioService has heard of the newly installed package: audioserver refuses the sound of a uid it does not know, and while the
     * world starts PACKAGE_ADDED may come later than the app's first sound. What stays open: AudioService tells audioserver on a thread of its own, and
     * permissionUpdateBarrier waits for that thread only while a permission update is pending.
     */
    static void awaitAdded(String pkg, int uid) {
        long end = android.os.SystemClock.uptimeMillis() + 2000, left;
        try {
            synchronized (ADDED) {
                while (!Integer.valueOf(uid).equals(ADDED.get(pkg)) && (left = end - android.os.SystemClock.uptimeMillis()) > 0) ADDED.wait(left);
            }
            android.media.AudioManager am = ctx.getSystemService(android.media.AudioManager.class);
            // the handler first: AudioService has its permission listener, which the second barrier needs, only after its MSG_SYSTEM_READY
            java.util.concurrent.CompletableFuture.runAsync(() -> { am.waitForAudioHandlerBarrier(); am.permissionUpdateBarrier(); })
                    .get(Math.max(0, end - android.os.SystemClock.uptimeMillis()), java.util.concurrent.TimeUnit.MILLISECONDS);
        } catch (InterruptedException | java.util.concurrent.ExecutionException | java.util.concurrent.TimeoutException e) { D.warn("app audio: " + pkg + " not known in time: " + e); }
    }

    /** The app on the bus with this address, "UID:PACKAGE" and where the desktop knows it "\nAPPID\nNAME\nICON" (its windows' app id, its desktop entry's name, its icon's name), else ""; asked by the HAL when a stream starts, so without a lock and without a call */
    static String appOfBus(String bus) {
        try { String app = APP.get(Integer.parseInt(bus.substring(3))); return app == null ? "" : app; }
        catch (RuntimeException e) { return ""; }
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
        APP.set(free, uid + ":" + names(uid));   // before the policy: a stream may start at once
        try {
            android.media.audiopolicy.AudioMixingRule.Builder rule = new android.media.audiopolicy.AudioMixingRule.Builder()
                    .addMixRule(android.media.audiopolicy.AudioMixingRule.RULE_MATCH_UID, uid);
            // the system's: what it plays for notifications (DesktopSounds), a stream of the desktop's notification sounds (native/audio.c)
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
            if (r != android.media.AudioManager.SUCCESS) { D.log("app audio: uid " + uid + " on " + bus + ": registerAudioPolicy " + r); APP.set(free, null); return; }
            POLICY[free] = p; UID[free] = uid;
            D.log("app audio: uid " + uid + " on " + bus);
        } catch (RuntimeException e) { APP.set(free, null); D.warn("app audio: uid " + uid + " on " + bus + ": " + e); }
    }

    private static String names(int uid) {
        String[] pkgs = ctx.getPackageManager().getPackagesForUid(uid);
        if (pkgs == null || pkgs.length == 0) return "";
        String pkg = pkgs[0];
        if (uid == android.os.Process.SYSTEM_UID) return pkg + "\nio.github.Jimbambuli.AHL\nAndroid\nio.github.Jimbambuli.AHL";
        String name = DesktopEntries.desktopName(ctx, pkg);
        return name == null ? pkg : pkg + "\n" + DesktopTasks.appId(pkg) + "\n" + name.replace('\n', ' ') + "\n" + DesktopEntries.PREFIX + pkg;
    }

    private static void release(int uid) {
        for (int i = 0; i < BUSES; i++) if (UID[i] == uid) {
            ctx.getSystemService(android.media.AudioManager.class).unregisterAudioPolicy(POLICY[i]);
            POLICY[i] = null; UID[i] = 0; APP.set(i, null);
            D.log("app audio: uid " + uid + " gone, bus" + i + " free");
        }
    }
}

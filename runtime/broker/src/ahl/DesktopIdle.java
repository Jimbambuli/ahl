package ahl;

import android.content.Context;
import android.os.ParcelFileDescriptor;
import android.os.PowerManager;
import android.os.SystemClock;
import android.view.Display;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.ScheduledThreadPoolExecutor;
import java.util.concurrent.TimeUnit;

/** Android's display follows the desktop session: while the session is active the display stays on; when the desktop goes idle, starts its screen saver or locks, PowerManagerService puts the display to sleep (goToSleep) and wakes it when the session is active again. */
final class DesktopIdle {
    static final String LOGIN = "org.freedesktop.login1", LOGIN_PATH = "/org/freedesktop/login1", SAVER = "org.freedesktop.ScreenSaver",
            SAVER_PATH = "/org/freedesktop/ScreenSaver", INHIBIT = "org.freedesktop.portal.Inhibit", NAME = "AHL",
            REASON = "An Android app keeps the display on";
    static final int INHIBIT_IDLE = 8;

    private final PowerManager power;
    private final Context ctx;
    private boolean booted, presentAtBoot;
    private boolean idle, locked, saver, sleeping;
    private volatile boolean asleep, onlyIdle;
    /** WindowManager has enabled the display: put to sleep before, its boot waits for a home that is never drawn, 30 s */
    private boolean displayOn;
    private ParcelFileDescriptor sleepDelay;
    /** how long logind waits for the delay inhibitors, as it said last */
    private long delayMaxMs = 5_000;
    /** goToSleep put the display to sleep and SCREEN_OFF, which Android sends once it is off, has not come yet */
    private volatile boolean goingOff;
    private java.io.Closeable held;   // the apps, stopped while the machine sleeps: the system bus' thread only
    private Dbus sessionBus;
    private Object inhibitor;   // it, the service that has it, both ends of its connection (Dbus.pair), and whether Android wants one: inhibits' thread only
    private String inhibitorOf, peers;
    private boolean wanted;
    /** the inhibitor's calls and USER_PRESENT in order, off PowerManagerService's threads (a call may take its time) */
    private final ScheduledThreadPoolExecutor inhibits = new ScheduledThreadPoolExecutor(1);
    private static final long AGAIN_S = 10;
    // Android's keyguard as WindowManager told it last, and USER_PRESENT held up by it (a lock of the user's own, a lost key: their prompt comes after the wake): inhibits' thread only
    private boolean guarded, guardTold;
    private String presentOnceUnlocked;

    private DesktopIdle(Context ctx) {
        this.ctx = ctx;
        power = ctx.getSystemService(PowerManager.class);
        inhibits.setKeepAliveTime(10, TimeUnit.SECONDS);
        inhibits.allowCoreThreadTimeOut(true);
        docks.setKeepAliveTime(10, TimeUnit.SECONDS);
        docks.allowCoreThreadTimeOut(true);
    }

    static void start(Context ctx) {
        DesktopIdle d = new DesktopIdle(ctx);
        d.presentAtBoot = true;
        ctx.registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(Context c, android.content.Intent i) { d.goingOff = false; }
        }, new android.content.IntentFilter(android.content.Intent.ACTION_SCREEN_OFF));
        d.keyguard();
        d.logind();
        DesktopAlarm.start(ctx);
        d.input();
        d.screenSaver();
        d.keepAwake();
        // the display's wake ends JobScheduler's dock state too: told again, behind that broadcast
        ctx.registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(Context c, android.content.Intent i) {
                showAgain(ctx);
                d.docks.execute(() -> { if (!d.appOpen) d.dock(); });
            }
        }, new android.content.IntentFilter(android.content.Intent.ACTION_SCREEN_ON));
        boolean b;
        synchronized (DesktopIdle.class) { instance = d; b = bootCompleted; }
        if (b) d.booted();
        Thread t = new Thread(() -> {
            try { SystemServices.awaitDisplay(); }
            catch (ReflectiveOperationException | InterruptedException e) { D.warn("broker: desktop idle: " + e); displayOn(); }
        }, "desktop idle display");
        t.setDaemon(true); t.start();
    }

    /** DisplayManagerService takes a display that is off from its layers in WindowManager's next pass, and gives them back in the one after its state has changed. On again before it
     *  has heard of the off (a device needs longer for that, SurfaceFlinger here less than 1 ms) it finds no change: the windows would stay as they are until the next sleep. So
     *  it is asked for a pass once the display is on, by the setting whose change brings nothing but one. */
    private static void showAgain(Context ctx) {
        ctx.getContentResolver().notifyChange(android.provider.Settings.Secure.getUriFor(android.provider.Settings.Secure.MINIMAL_POST_PROCESSING_ALLOWED), null);
    }

    /** As on a device, which boots with its display on: only now may it follow a desktop that is idle or locked already. */
    static void displayOn() {
        DesktopIdle d;
        synchronized (DesktopIdle.class) { d = instance; }
        if (d == null) return;
        synchronized (d) {
            if (d.displayOn) return;
            d.displayOn = true;
            d.update(null, null, null, null, "the display is on");
            d.presentAtBoot();
        }
    }

    private static DesktopIdle instance;
    private static boolean bootCompleted;

    /** The desktop is locked, idle or asleep: also while a wake lock (Telecom's for a call) has the display on. */
    static boolean away() {
        DesktopIdle d;
        synchronized (DesktopIdle.class) { d = instance; }
        if (d == null) return false;
        synchronized (d) { return d.asleep; }
    }

    /** Whether an app is open (ahl.DeviceLife). With none nobody uses Android, though the desktop's session is active and Android's display on: AOSP's state for that is a dock's that shows its clock. JobScheduler counts the time from
     *  there as from the display's sleep, and stops the jobs of an idle device when the first app opens. */
    static void apps(boolean open) {
        final DesktopIdle d;
        synchronized (DesktopIdle.class) { d = instance; }
        if (d == null) return;
        d.docks.execute(() -> { if (d.appOpen != open) { d.appOpen = open; d.dock(); } });
    }
    private boolean appOpen = true;   // (as JobScheduler begins) docks' thread only
    /** off the callers' threads: they may hold ActivityTaskManagerService's lock, and a broadcast takes ActivityManagerService's */
    private final ScheduledThreadPoolExecutor docks = new ScheduledThreadPoolExecutor(1);
    private void dock() {
        share();
        D.log("broker: desktop idle: " + (appOpen ? "an app is open" : "no app is open: Android rests"));
        ctx.sendBroadcastAsUser(new android.content.Intent(appOpen ? android.content.Intent.ACTION_DOCK_ACTIVE : android.content.Intent.ACTION_DOCK_IDLE)
                .addFlags(android.content.Intent.FLAG_RECEIVER_REGISTERED_ONLY | android.content.Intent.FLAG_RECEIVER_FOREGROUND), android.os.UserHandle.ALL);
    }

    private static final String CGROUP = System.getenv("AHL_CGROUP");
    private final Map<String, String> shares = new HashMap<>();   // the world's own, by the kernel's file
    /** The world's share of processors and disks beside the desktop's other programs, each in a systemd scope as the world is (rust/host scope.rs): without an app a tenth of theirs, when they want them all.
     *  The nice value ART gives dex2oat counts only within the scope. A tenth, not the least: the next app starts with it. */
    private void share() {
        if (CGROUP == null) return;
        for (String f : new String[] {"cpu.weight", "io.weight"}) try {
            java.nio.file.Path p = java.nio.file.Paths.get(CGROUP, f);
            if (!java.nio.file.Files.exists(p)) continue;   // the desktop divides by processes, not by scopes
            if (!shares.containsKey(f)) shares.put(f, java.nio.file.Files.readString(p).lines().findFirst().orElse("100"));
            java.nio.file.Files.writeString(p, appOpen ? shares.get(f) : "10");
        } catch (java.io.IOException e) { D.warn("broker: desktop idle: " + f + ": " + e); }
    }

    static void beforeBoot(Context ctx) {
        ctx.registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(Context c, android.content.Intent i) {
                DesktopIdle d;
                synchronized (DesktopIdle.class) { bootCompleted = true; d = instance; }
                if (d != null) d.booted();
            }
        }, new android.content.IntentFilter(android.content.Intent.ACTION_BOOT_COMPLETED));
    }

    private void logind() {
        Dbus bus;
        try { bus = Dbus.system(); } catch (Dbus.Error e) { D.warn("broker: desktop idle: no system bus: " + e.getMessage()); return; }
        // the machine's sleep: the display goes to sleep, the apps are told and then stopped, then logind may go on (the delay inhibitor is closed; it waits InhibitDelayMaxSec at most)
        bus.subscribe(LOGIN, LOGIN_PATH, LOGIN + ".Manager", "PrepareForSleep", (p, i, m, a) -> {
            final long t0 = System.nanoTime();
            boolean before = (Boolean) a[0];
            DesktopAlarm.sleep(bus, before);
            if (!before) { sleepDelay(bus); hold(false); }
            update(null, null, null, before, "machine sleep");
            if (before) { settle(t0); hold(true); closeSleepDelay(); }
        });
        sleepDelay(bus);
        String session;
        try {
            session = (String) ((Object[]) bus.get(LOGIN, "/org/freedesktop/login1/user/self", LOGIN + ".User", "Display"))[1];
        } catch (Dbus.Error | RuntimeException e) { D.warn("broker: desktop idle: no logind session: " + e.getMessage()); return; }
        if (session.equals("/")) { D.log("broker: desktop idle: no logind display session"); return; }
        // subscribed before the first read: a change in between is not lost
        bus.subscribe(LOGIN, session, Dbus.PROPS, "PropertiesChanged", (p, i, m, a) -> {
            if (!(LOGIN + ".Session").equals(a[0])) return;
            Map<?, ?> ch = (Map<?, ?>) a[1];
            if (ch.containsKey("IdleHint") || ch.containsKey("LockedHint")) update(ch.get("IdleHint"), ch.get("LockedHint"), null, null, "logind");
        });
        read(bus, session);
        // what changed while there was no connection to it told no one
        bus.watch(LOGIN, false, present -> { if (present) read(bus, session); });
    }

    private void read(Dbus bus, String session) {
        try {
            Map<String, Object> s = bus.getAll(LOGIN, session, LOGIN + ".Session");
            update(s.get("IdleHint"), s.get("LockedHint"), null, null, "logind " + session);
        } catch (Dbus.Error e) { D.warn("broker: desktop idle: logind session " + session + ": " + e.getMessage()); }
    }

    // what is left of logind's delay for the apps after the display: their main threads, then their processes stopped (the storage program takes 2 s at most)
    private static final long APPS_READY_MS = 500, APPS_MS = APPS_READY_MS + 2_000;

    /** Android's display is off and SCREEN_OFF on its way (unless a call's wake lock keeps it on: then it is not going off), and the apps' main threads have done what they were sent for it: the activities' stop, SCREEN_OFF, and the
     *  focus lost, an input event whose missing answer would be an ANR after 5 s awake */
    private void settle(long t0) {
        final Display d = ctx.getSystemService(android.hardware.display.DisplayManager.class).getDisplay(Display.DEFAULT_DISPLAY);
        final long limit;
        synchronized (this) { limit = Math.max(delayMaxMs - APPS_MS, delayMaxMs / 3); }
        // (Display.getState says off before the display is)
        while ((goingOff || d.getState() != Display.STATE_OFF) && !power.isInteractive() && D.ms(t0) < limit) SystemClock.sleep(5);
        final long off = D.ms(t0);
        final boolean isOff = !goingOff && d.getState() == Display.STATE_OFF;
        Thread t = new Thread(() -> {
            try {
                android.view.WindowManagerGlobal.getWindowManagerService().syncInputTransactions(false);
                java.lang.reflect.Method m = com.android.server.am.ActivityManagerService.class.getDeclaredMethod("waitForBroadcastBarrier", java.io.PrintWriter.class, boolean.class, boolean.class);
                m.setAccessible(true);
                m.invoke(SystemServices.ams, new java.io.PrintWriter(java.io.Writer.nullWriter()), false, true);
            } catch (ReflectiveOperationException | android.os.RemoteException | RuntimeException e) { D.warn("broker: desktop idle: the apps before the machine's sleep: " + android.util.Log.getStackTraceString(e)); }
        }, "apps before sleep");
        t.setDaemon(true); t.start();   // (one busy app would hold it up)
        try { t.join(APPS_READY_MS); } catch (InterruptedException e) { Thread.currentThread().interrupt(); }
        D.log("broker: desktop idle: machine sleep: the display is " + (isOff ? "off" : "still on") + " after " + off + " ms (limit " + limit + "), the apps "
                + (t.isAlive() ? "are still busy" : "know") + " after " + D.ms(t0) + " ms");
    }

    private void hold(boolean on) {
        if (held != null) try { held.close(); } catch (java.io.IOException e) { D.warn("broker: desktop idle: " + e); }
        held = on ? StorageProgram.hold() : null;
    }

    /** the display to sleep; called with this object's lock */
    private void toSleep() {
        if (power.isInteractive()) goingOff = true;
        power.goToSleep(SystemClock.uptimeMillis(), PowerManager.GO_TO_SLEEP_REASON_APPLICATION, PowerManager.GO_TO_SLEEP_FLAG_NO_DOZE);
    }

    private synchronized void sleepDelay(Dbus bus) {
        if (sleepDelay != null) return;
        try { delayMaxMs = ((Number) bus.get(LOGIN, LOGIN_PATH, LOGIN + ".Manager", "InhibitDelayMaxUSec")).longValue() / 1000; }
        catch (Dbus.Error | RuntimeException e) { D.warn("broker: desktop idle: logind's InhibitDelayMaxSec, " + delayMaxMs + " ms taken: " + e.getMessage()); }
        try {
            Object fd = bus.call(LOGIN, LOGIN_PATH, LOGIN + ".Manager", "Inhibit", "ssss", "sleep", NAME, "Android's display goes to sleep first", "delay")[0];
            sleepDelay = ParcelFileDescriptor.adoptFd(((Number) fd).intValue());
        } catch (Dbus.Error | RuntimeException e) { D.warn("broker: desktop idle: no delay inhibitor of the machine's sleep: " + e.getMessage()); }
    }
    private synchronized void closeSleepDelay() {
        if (sleepDelay == null) return;
        try { sleepDelay.close(); } catch (java.io.IOException e) { D.warn("broker: desktop idle: delay inhibitor: " + e); }
        sleepDelay = null;
    }

    private void screenSaver() {
        Dbus bus;
        try { bus = Dbus.session(); } catch (Dbus.Error e) { D.warn("broker: desktop idle: no session bus: " + e.getMessage()); return; }
        sessionBus = bus;
        bus.subscribe(SAVER, null, SAVER, "ActiveChanged", (p, i, m, a) -> update(null, null, a[0], null, "screen saver"));
        bus.watch(SAVER, false, present -> {
            Object active = false;
            if (present) try { active = bus.call(SAVER, SAVER_PATH, SAVER, "GetActive", "")[0]; }
                catch (Dbus.Error e) { D.warn("broker: desktop idle: screen saver: " + e.getMessage()); }
            update(null, null, active, null, present ? "screen saver" : "no screen saver");
            inhibits.execute(this::again);
        });
        bus.watch(Portal.NAME, false, present -> inhibits.execute(this::again));
    }

    /** PowerManagerService's screen timeout policy of the default display: called with the current one, then on each change */
    private void keepAwake() {
        if (sessionBus == null) return;
        power.addScreenTimeoutPolicyListener(Display.DEFAULT_DISPLAY, inhibits, policy -> {
            boolean on = policy == PowerManager.SCREEN_TIMEOUT_KEEP_DISPLAY_ON;
            inhibit(on);
            // the wake lock that woke the display on a locked desktop (a call's) has ended: there is no screen timeout
            if (!on) synchronized (this) { if (asleep) toSleep(); }
        });
    }

    /** An inhibitor ends with the service that has it and with this connection: then another one, while Android wants it. */
    private void again() {
        if (inhibitor != null) try {
            if (sessionBus.pair(inhibitorOf).equals(peers)) return;
            D.log("broker: desktop idle: the desktop's idle inhibitor went with its service or the connection to it");
            inhibitor = null;
        } catch (Dbus.Error e) { inhibits.schedule(this::again, AGAIN_S, TimeUnit.SECONDS); return; }
        if (wanted) inhibit(true);
    }

    private void inhibit(boolean on) {
        wanted = on;
        if (on == (inhibitor != null)) return;
        try {
            if (on) {
                if ((Boolean) sessionBus.call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "NameHasOwner", "s", SAVER)[0]) {
                    inhibitorOf = SAVER;
                    inhibitor = ((Number) sessionBus.call(SAVER, SAVER_PATH, SAVER, "Inhibit", "ss", NAME, REASON)[0]).longValue();
                } else {
                    inhibitorOf = Portal.NAME;
                    Map<String, Object> o = new HashMap<>();
                    o.put("reason", REASON);
                    inhibitor = sessionBus.call(Portal.NAME, Portal.PATH, INHIBIT, "Inhibit", "sua{sv}", "", INHIBIT_IDLE, o)[0];
                }
                peers = sessionBus.pair(inhibitorOf);   // (after the call, which may start the service)
            } else {
                if (inhibitor instanceof String) sessionBus.call(Portal.NAME, (String) inhibitor, "org.freedesktop.portal.Request", "Close", "");
                else sessionBus.call(SAVER, SAVER_PATH, SAVER, "UnInhibit", "u", inhibitor);
                inhibitor = null;
            }
            D.log("broker: desktop idle: Android keeps its display " + (on ? "on: the desktop's idle inhibited (" + (inhibitor instanceof String ? "portal" : "screen saver") + ")" : "no longer on: the desktop's idle inhibitor ended"));
        } catch (Dbus.Error | RuntimeException e) {
            D.warn("broker: desktop idle: the desktop's idle inhibitor" + (on ? "" : " (end)") + ": " + e.getMessage());
            if (!on) inhibitor = null;
            else if (e instanceof Dbus.Error && ((Dbus.Error) e).passing()) inhibits.schedule(this::again, AGAIN_S, TimeUnit.SECONDS);
        }
    }

    private synchronized void update(Object idleHint, Object lockedHint, Object saverActive, Object machineSleep, String from) {
        if (idleHint instanceof Boolean) idle = (Boolean) idleHint;
        if (lockedHint instanceof Boolean) locked = (Boolean) lockedHint;
        if (saverActive instanceof Boolean) saver = (Boolean) saverActive;
        if (machineSleep instanceof Boolean) sleeping = (Boolean) machineSleep;
        boolean away = displayOn && awayDesktop();
        onlyIdle = away && !locked && !saver && !sleeping;
        String state = "idle=" + idle + " locked=" + locked + " screensaver=" + saver + " sleep=" + sleeping;
        if (away == asleep) { D.log("broker: desktop idle: " + from + ": " + state); DesktopKey.desktop(locked || saver || sleeping, !displayOn && !awayDesktop()); return; }
        asleep = away;
        D.log("broker: desktop idle: " + from + ": " + state + ": display " + (away ? "to sleep" : "awake"));
        if (away) {
            toSleep();
            DesktopKey.desktop(locked || saver || sleeping, false);
            presentAtBoot = false;
            inhibits.execute(() -> presentOnceUnlocked = null);
        } else {
            DesktopKey.beforeWake();
            power.wakeUp(SystemClock.uptimeMillis(), PowerManager.WAKE_REASON_APPLICATION, "ahl: desktop session active");
            userPresent(from);
        }
    }

    /** The desktop's lock is Android's: a key, a controller or a touch that comes while the desktop is locked wakes no display, as AOSP's policy would. At a desktop that is
     *  idle alone it is the user, back before the desktop says so. (Asked on the input reader's thread: no lock taken here) */
    private void input() {
        com.android.server.policy.WindowWakeUpPolicyInternal p = com.android.server.LocalServices.getService(com.android.server.policy.WindowWakeUpPolicyInternal.class);
        if (p == null) { D.warn("broker: desktop idle: no input wake-up delegate: a key wakes Android's display on a locked desktop"); return; }
        p.setInputWakeUpDelegate(new com.android.server.policy.WindowWakeUpPolicyInternal.InputWakeUpDelegate() {
            @Override public boolean wakeUpFromKey(int display, long time, int key, boolean down, int flags) { return stays(); }
            @Override public boolean wakeUpFromMotion(int display, long time, int source, boolean down, boolean goingToSleep) { return stays(); }
            private boolean stays() {
                if (!asleep) return false;
                if (onlyIdle) { onlyIdle = false; inhibits.execute(() -> update(false, null, null, null, "input")); }
                return true;
            }
        });
    }

    private void keyguard() {
        android.app.KeyguardManager m = ctx.getSystemService(android.app.KeyguardManager.class);
        m.addKeyguardLockedStateListener(inhibits, on -> {
            guarded = on; guardTold = true;
            if (on || presentOnceUnlocked == null) return;
            String from = presentOnceUnlocked;
            presentOnceUnlocked = null;
            present(from);
        });
        inhibits.execute(() -> { if (!guardTold) guarded = m.isKeyguardLocked(); });
    }

    private boolean awayDesktop() { return idle || locked || saver || sleeping; }

    private synchronized void booted() {
        if (booted) return;
        booted = true;
        presentAtBoot();
    }

    private void presentAtBoot() {
        if (!booted || !presentAtBoot || awayDesktop()) return;
        presentAtBoot = false;
        userPresent("boot completed");
    }

    /** The user is present (display woke, Android's keyguard gone): ACTION_USER_PRESENT as SystemUI's KeyguardViewMediator sends it, off the callers' threads */
    private static final android.content.Intent USER_PRESENT = new android.content.Intent(android.content.Intent.ACTION_USER_PRESENT)
            .addFlags(android.content.Intent.FLAG_RECEIVER_REPLACE_PENDING | android.content.Intent.FLAG_RECEIVER_REGISTERED_ONLY_BEFORE_BOOT
                    | android.content.Intent.FLAG_RECEIVER_VISIBLE_TO_INSTANT_APPS);
    private synchronized void userPresent(String from) {
        if (!booted) { presentAtBoot = true; return; }
        inhibits.execute(() -> { if (guarded) presentOnceUnlocked = from; else present(from); });
    }

    private void present(String from) {
        int user = android.app.ActivityManager.getCurrentUser();
        android.os.Bundle options = android.app.BroadcastOptions.makeBasic()
                .setDeferralPolicy(android.app.BroadcastOptions.DEFERRAL_POLICY_UNTIL_ACTIVE)
                .setDeliveryGroupPolicy(android.app.BroadcastOptions.DELIVERY_GROUP_POLICY_MOST_RECENT).toBundle();
        for (int profile : ctx.getSystemService(android.os.UserManager.class).getProfileIdsWithDisabled(user))
            ctx.sendBroadcastAsUser(USER_PRESENT, android.os.UserHandle.of(profile), null, options);
        new com.android.internal.widget.LockPatternUtils(ctx).userPresent(user);
        D.log("broker: desktop idle: " + from + ": the user is present (USER_PRESENT, user " + user + ")");
    }
}

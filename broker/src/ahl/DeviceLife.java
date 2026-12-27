package ahl;

import android.app.ActivityManager;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.os.IBinder;
import android.os.ServiceManager;
import android.os.SystemClock;
import com.android.server.LocalServices;
import java.io.FileDescriptor;
import java.io.FileInputStream;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** How long the device-ART broker lives: while an app is open (a task, a foreground service, a transfer the user started) or an alarm of the user is set, then for as long as AHL Settings says (AppConfig.background). AOSP's services keep their own state, the broker only asks them through their own interfaces. */
final class DeviceLife {
    static final long POLL_MS = 5000;
    private static final ScheduledExecutorService TIMER = Executors.newSingleThreadScheduledExecutor(r -> {
        Thread t = new Thread(r, "broker life");
        t.setDaemon(true);
        return t;
    });
    private static long quietSince;
    private static String lastReason;
    // the last survey (check, on TIMER): the open app ("" none), the user's alarm ("" none), the autostart entry
    private static String user, alarm;
    private static boolean boot;
    private static volatile boolean ending;
    // init waits 5 s for the broker (device-world.sh)
    private static final long WRITE_MS = 3500, REST_MS = 1000;
    private static final java.util.concurrent.atomic.AtomicBoolean HALTS = new java.util.concurrent.atomic.AtomicBoolean();

    static void start() {
        TIMER.scheduleWithFixedDelay(DeviceLife::check, POLL_MS, POLL_MS, TimeUnit.MILLISECONDS);
    }

    private static void check() {
        if (ending) return;
        String reason, keep = AppConfig.background();
        boolean always = keep.equals("always"), update = new java.io.File(System.getenv("AHL_RUN") + "/update").exists();
        try {
            survey(always);
            reason = !user.isEmpty() || update ? user : always ? "always (AHL Settings)" : alarm;
            Autostart.set(boot, always, false);
        } catch (Throwable e) {
            reason = "no answer: " + e;   // stays: better a broker too many than an app's work lost
        }
        if (update && reason.isEmpty()) reason = end(true);
        String said = (reason.isEmpty() ? "nothing to do, ends after " + keep + " s" : "stays, " + reason) + (boot ? "; with the session" : "");
        if (!said.equals(lastReason)) D.warn("broker: " + said);   // (always logged: why the world stays)
        lastReason = said;
        long now = SystemClock.elapsedRealtime();
        if (!reason.isEmpty()) { quietSince = 0; return; }
        if (quietSince == 0) quietSince = now;
        if (now - quietSince >= Long.parseLong(keep) * 1000) end(false);
    }

    /** Why the broker stays: user, alarm; boot: the autostart entry stands. An app is open while it has a task (also a minimized one) or a foreground service (music, a call, navigation; Telecom's delegate too); a process alone, a planned job or alarm is no open app. */
    private static void survey(boolean always) throws Exception {
        user = ""; alarm = ""; boot = always;
        com.android.server.am.ActivityManagerService ams = SystemServices.ams;
        java.util.Set<String> tasks = new java.util.HashSet<>();
        for (ActivityManager.RunningTaskInfo t : ams.getTasks(Integer.MAX_VALUE))
            if (t.baseActivity != null && t.configuration.windowConfiguration.getActivityType() != android.app.WindowConfiguration.ACTIVITY_TYPE_HOME) tasks.add(t.baseActivity.getPackageName());
        for (ActivityManager.RunningAppProcessInfo p : ams.getRunningAppProcesses()) {
            if ((p.flags & android.app.RunningAppProcessInfo.FLAG_PERSISTENT) != 0 || p.pkgList == null) continue;
            if (java.util.Collections.disjoint(tasks, java.util.Arrays.asList(p.pkgList))) continue;
            user = "app process " + p.processName + " pid " + p.pid + " (a task)";
            break;
        }
        if (user.isEmpty()) for (ActivityManager.RunningServiceInfo s : ams.getServices(Integer.MAX_VALUE, 0))
            if (s.foreground && (s.flags & ActivityManager.RunningServiceInfo.FLAG_PERSISTENT_PROCESS) == 0) { user = "foreground service " + s.service.flattenToShortString(); break; }
        if (user.isEmpty()) { String job = userJob(dumpBytes("jobscheduler", "--proto")); if (job != null) user = "a transfer of " + job; }
        alarms(dumpBytes("alarm", "--proto"));
    }

    private static boolean receivesBoot(String pkg) {
        PackageManager pm = SystemServices.ctx.getPackageManager();
        return pm.checkPermission(android.Manifest.permission.RECEIVE_BOOT_COMPLETED, pkg) == PackageManager.PERMISSION_GRANTED
                && !pm.queryBroadcastReceivers(new Intent(Intent.ACTION_BOOT_COMPLETED).setPackage(pkg), PackageManager.MATCH_DIRECT_BOOT_AWARE | PackageManager.MATCH_DIRECT_BOOT_UNAWARE).isEmpty();
    }

    /** the system's clock app (android.provider.AlarmClock): its alarms are the user's, a running timer's is no alarm clock (AlarmClockInfo) */
    private static boolean clock(String pkg) {
        return !SystemServices.ctx.getPackageManager().queryIntentActivities(new Intent(android.provider.AlarmClock.ACTION_SET_ALARM).setPackage(pkg), 0).isEmpty();
    }

    /** The user's alarms among the pending ones (AlarmManagerServiceDumpProto.pending_alarms): alarm clocks of any app (AlarmClockInfo) and the clock app's timers; their package from the PendingIntent's record. An app that sets its alarms again at BOOT_COMPLETED gets the autostart entry. */
    private static void alarms(byte[] b) {
        Proto top = new Proto(b, 0, b.length);
        while (top.next()) {
            if (top.field != 42 || top.wire != 2) { top.skip(); continue; }
            Proto a = top.message();
            long in = 0; String target = null; boolean alarmClock = false;
            while (a.next()) {
                if (a.field == 3 && a.wire == 0) in = a.varint();
                else if (a.field == 8 && a.wire == 2) { alarmClock = true; a.skip(); }
                else if (a.field == 9 && a.wire == 2) {
                    Proto o = a.message();
                    while (o.next()) if (o.field == 1 && o.wire == 2) target = o.string(); else o.skip();
                } else a.skip();
            }
            if (target == null) continue;
            Matcher m = RECORD.matcher(target);
            String pkg = m.find() ? m.group(1) : null;
            if (!alarmClock && (pkg == null || !clock(pkg))) continue;
            if (alarm.isEmpty()) alarm = "alarm of " + (pkg == null ? target : pkg) + " in " + in / 1000 + " s";
            if (pkg != null && receivesBoot(pkg)) boot = true;
        }
    }
    private static final Pattern RECORD = Pattern.compile("^PendingIntentRecord\\{[0-9a-f]+ ([^ /}]+)");

    /** The package of a running job that is a foreground service in effect, with its notification (JobSchedulerServiceDumpProto.registered_jobs): a transfer the user started (JobInfo.setUserInitiated), DownloadManager's; or null. Other jobs wait for the next start. */
    private static String userJob(byte[] b) {
        Proto top = new Proto(b, 0, b.length);
        while (top.next()) {
            if (top.field != 3 || top.wire != 2) { top.skip(); continue; }
            Proto job = top.message();
            String pkg = null; long flags = 0; boolean active = false;
            while (job.next()) {
                if (job.field == 6 && job.wire == 0) active = job.varint() != 0;
                else if (job.field == 2 && job.wire == 2) {
                    Proto d = job.message();
                    while (d.next()) {
                        if (d.field == 5 && d.wire == 2) pkg = d.string();
                        else if (d.field == 6 && d.wire == 2) {
                            Proto i = d.message();
                            while (i.next()) if (i.field == 7 && i.wire == 0) flags = i.varint(); else i.skip();
                        } else d.skip();
                    }
                } else job.skip();
            }
            if (active && (flags & FOREGROUND_JOB) != 0) return pkg;
        }
        return null;
    }
    private static final long FOREGROUND_JOB = 1 << 5 | 1 << 0;   // JobInfo.FLAG_USER_INITIATED, FLAG_WILL_BE_FOREGROUND (hidden)

    private static byte[] dumpBytes(String name, String... args) throws Exception {
        IBinder b = ServiceManager.getService(name);
        if (b == null) return new byte[0];
        FileDescriptor fd = android.system.Os.memfd_create("dump", 1);
        try {
            b.dump(fd, args);
            android.system.Os.lseek(fd, 0, android.system.OsConstants.SEEK_SET);
            return new FileInputStream(fd).readAllBytes();
        } finally { android.system.Os.close(fd); }
    }

    /** Nothing left to do: a command holding cmd.lock (box.sh am) keeps the broker; checked again at the next poll ("" ended, else why not). update: a new version takes over, the autostart entry stays for it. */
    private static String end(boolean update) {
        int l = nLock(System.getenv("AHL_RUN") + "/cmd.lock");
        if (l < 0) return update ? "a command runs, the new version waits" : "";
        D.log("broker: " + (update ? "a new version takes over, ends" : "nothing to do for " + AppConfig.background() + " s, ends"));
        if (!update) Autostart.set(false, false, true);
        ending = true;
        // notifications and command sockets go first: a command meanwhile waits for the end (cmd.lock stays held) and starts the next world. The desktop bridge stays for the shutdown, as at `ahl stop`; the next broker replaces its socket
        endCommands();
        SystemServices.ctx.getSystemService(android.os.PowerManager.class).shutdown(false, update ? "update" : "idle", false);
        return "";
    }
    /** The world ends without AOSP's ShutdownThread: its services write what is pending first, as that has them do. */
    static void halt() {
        if (!HALTS.compareAndSet(false, true)) return;
        java.util.concurrent.CountDownLatch written = new java.util.concurrent.CountDownLatch(1);
        Thread w = new Thread(() -> {
            writePending();
            written.countDown();
            // tasks, statistics and the apps' languages: behind WindowManager's lock, which its thread keeps while it waits for a SurfaceFlinger that ended
            if (SystemServices.ams != null) SystemServices.ams.shutdown(0);
        }, "broker writes");
        w.setDaemon(true);
        w.start();
        try {
            if (!written.await(WRITE_MS, TimeUnit.MILLISECONDS)) D.warn("broker: not everything written within " + WRITE_MS + " ms");
            w.join(REST_MS);
        } catch (InterruptedException e) { }
        endCommands();
        DesktopBridge.stop();
        Runtime.getRuntime().halt(0);
    }
    /** what ShutdownThread has written, without ActivityManager and windows */
    private static void writePending() {
        long t = SystemClock.elapsedRealtime();
        try {
            LocalServices.getService(android.content.pm.PackageManagerInternal.class).shutdown();
            ((com.android.server.appop.AppOpsService) ServiceManager.getService("appops")).shutdown();
            com.android.server.PendingWrites.run(WRITE_MS / 2);
            LocalServices.getService(android.app.usage.UsageStatsManagerInternal.class).prepareShutdown();
            D.log("broker: pending state written in " + (SystemClock.elapsedRealtime() - t) + " ms");
        } catch (Throwable e) { D.warn("broker: pending state not written: " + e); }
    }

    private static void endCommands() {
        DesktopNotifications.endAll();
        new java.io.File(Broker.SHELL).delete();
        Rpc.stop(Broker.sockDir + "/shell.sock");
        Commands.stop();
    }
    private static native int nLock(String path);

    private static final class Proto {
        private final byte[] b;
        private int p;
        private final int end;
        int field, wire;
        Proto(byte[] b, int from, int to) { this.b = b; p = from; end = to; }
        boolean next() {
            if (p >= end) return false;
            long k = varint();
            field = (int) (k >>> 3); wire = (int) (k & 7);
            return true;
        }
        long varint() {
            long v = 0;
            for (int s = 0; p < end; s += 7) { byte x = b[p++]; v |= (long) (x & 0x7f) << s; if (x >= 0) break; }
            return v;
        }
        static long zigzag(long v) { return (v >>> 1) ^ -(v & 1); }
        Proto message() { int n = (int) varint(); Proto m = new Proto(b, p, p + n); p += n; return m; }
        String string() { int n = (int) varint(); String s = new String(b, p, n, java.nio.charset.StandardCharsets.UTF_8); p += n; return s; }
        void skip() {
            switch (wire) {
                case 0: varint(); break;
                case 1: p += 8; break;
                case 2: { int n = (int) varint(); p += n; break; }
                case 5: p += 4; break;
                default: p = end;
            }
        }
    }
}

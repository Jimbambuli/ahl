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

/** How long the device-ART broker lives: while an app is open (a task, a foreground service, a transfer the user started, an installation) or an alarm of the user is set, then for as long as AHL Settings says (AppConfig.background). AOSP's services keep their own state, the broker only asks them through their own interfaces. */
final class DeviceLife {
    static final long POLL_MS = 5000, HANDOVER_MS = 2000;   // an app may close before the one it opened is there
    private static final ScheduledExecutorService TIMER = Executors.newSingleThreadScheduledExecutor(r -> {
        Thread t = new Thread(r, "broker life");
        t.setDaemon(true);
        return t;
    });
    private static volatile long quietSince;
    private static String lastReason;
    private static volatile boolean ending;
    // init waits 5 s for the broker (ahl world)
    private static final long WRITE_MS = 3500, REST_MS = 1000;
    private static final java.util.concurrent.atomic.AtomicBoolean HALTS = new java.util.concurrent.atomic.AtomicBoolean();

    private static volatile long usedAt;   // when an app last came to be used or no more, also between two polls
    private static final class Uses extends android.app.IProcessObserver.Stub {
        private final java.util.Map<Integer, Integer> using = new java.util.HashMap<>();   // by pid, bit 1: activities in front, bit 2: a foreground service
        private synchronized void set(int pid, int bit, boolean on) {
            int old = using.getOrDefault(pid, 0), now = on ? old | bit : old & ~bit;
            if (now == old) return;
            if (now == 0) using.remove(pid); else using.put(pid, now);
            usedAt = SystemClock.elapsedRealtime();
            if (now != 0) DesktopIdle.apps(true);
        }
        @Override public void onProcessStarted(int pid, int uid, int packageUid, String pkg, String process) { }   // (for a job or an alarm, too: no open app)
        @Override public void onForegroundActivitiesChanged(int pid, int uid, boolean shown) { set(pid, 1, shown); }
        @Override public void onForegroundServicesChanged(int pid, int uid, int types) { set(pid, 2, types != 0); }
        @Override public void onProcessDied(int pid, int uid) { set(pid, 3, false); }
    }

    static void start() throws android.os.RemoteException {
        TIMER.scheduleWithFixedDelay(DeviceLife::check, POLL_MS, POLL_MS, TimeUnit.MILLISECONDS);
        ActivityManager.getService().registerProcessObserver(new Uses());
        // an app opens: known before its process is there
        android.app.ActivityTaskManager.getService().registerTaskStackListener(new android.app.TaskStackListener() {
            @Override public void onTaskCreated(int id, android.content.ComponentName c) { DesktopBuffers.apps(true); DesktopIdle.apps(true); }
        });
    }

    private static void check() {
        if (ending) return;
        String reason, keep = AppConfig.background();
        boolean boot = false;
        boolean always = keep.equals("always") || DesktopDisplay.HEADLESS != null, update = new java.io.File(System.getenv("AHL_OUTSIDE") + "/update").exists();
        java.util.List<Reason> found = null;
        try {
            Survey s = survey(false);
            boot = s.boot;
            found = s.reasons;
            DesktopBuffers.apps(found.stream().anyMatch(r -> r.kind.equals("open") || r.kind.equals("service")));
            String user = s.log(false);
            DesktopIdle.apps(!user.isEmpty());
            reason = !user.isEmpty() || update ? user : always ? "always (" + (DesktopDisplay.HEADLESS != null ? "ahl headless" : "AHL Settings") + ")" : s.log(true);
            Autostart.set(boot, AppConfig.boot(), false);
        } catch (Throwable e) {
            reason = "no answer: " + e;   // stays: better a broker too many than an app's work lost
        }
        if (update && reason.isEmpty()) reason = end(true);
        String said = (reason.isEmpty() ? "nothing to do, ends after " + keep + " s" : "stays, " + reason) + (boot ? "; with the session" : "");
        if (!said.equals(lastReason)) D.warn("broker: " + said);   // (always logged: why the world stays)
        lastReason = said;
        long now = SystemClock.elapsedRealtime();
        if (!reason.isEmpty()) quietSince = 0;
        else {
            long wait = Long.parseLong(keep) * 1000;
            quietSince = quietSince == 0 && wait != 0 ? now : Math.max(quietSince, usedAt);   // (0: with the last app)
            long over = now - quietSince - Math.max(wait, HANDOVER_MS);
            if (over >= 0 && (over >= COMPILE_MS || !compiles())) end(false);
        }
        if (!ending && found != null) DesktopTray.state(found);
    }

    /** One thing that keeps the world: an app with a task ("open"), a foreground service ("service"), a running transfer ("transfer"), an installation, which compiles the app ("install"), an alarm clock ("alarm") or another alarm of the clock app ("timer": a timer's, or its notice before an alarm), in ms from now */
    static final class Reason {
        final String kind, pkg, log; final int task; final long in;
        Reason(String kind, String pkg, String log, int task, long in) { this.kind = kind; this.pkg = pkg; this.log = log; this.task = task; this.in = in; }
        boolean alarm() { return kind.equals("alarm") || kind.equals("timer"); }
    }
    private static final class Survey {
        final java.util.List<Reason> reasons = new java.util.ArrayList<>();
        boolean boot;   // the autostart entry stands
        String log(boolean alarm) {
            for (Reason r : reasons) if (r.alarm() == alarm) return r.log;
            return "";
        }
        boolean has(String pkg) {
            for (Reason r : reasons) if (r.pkg.equals(pkg)) return true;
            return false;
        }
    }

    /** Why the broker stays: the first kind of reason of the apps and the alarms, all: every one, the app used last first. An app is open while it has a task (also a minimized one) or a foreground service (music, a call, navigation; Telecom's delegate too; not the connection for push messages), or starts; a process alone, a planned job or alarm is no open app. */
    private static Survey survey(boolean all) throws Exception {
        Survey s = new Survey();
        s.boot = AppConfig.boot();
        com.android.server.am.ActivityManagerService ams = SystemServices.ams;
        java.util.Map<String, Integer> tasks = new java.util.LinkedHashMap<>();
        java.util.Set<String> shown = new java.util.HashSet<>();   // also those whose process is still to come
        for (ActivityManager.RunningTaskInfo t : ams.getTasks(Integer.MAX_VALUE))
            if (t.baseActivity != null && t.configuration.windowConfiguration.getActivityType() != android.app.WindowConfiguration.ACTIVITY_TYPE_HOME) {
                tasks.putIfAbsent(t.baseActivity.getPackageName(), t.taskId);
                if (t.isVisibleRequested) shown.add(t.baseActivity.getPackageName());
            }
        java.util.List<ActivityManager.RunningAppProcessInfo> processes = ams.getRunningAppProcesses();
        for (java.util.Map.Entry<String, Integer> t : tasks.entrySet()) for (ActivityManager.RunningAppProcessInfo p : processes) {
            if ((p.flags & android.app.RunningAppProcessInfo.FLAG_PERSISTENT) != 0 || p.pkgList == null) continue;
            if (!all && !s.reasons.isEmpty() || !java.util.Arrays.asList(p.pkgList).contains(t.getKey())) continue;
            s.reasons.add(new Reason("open", t.getKey(), "app process " + p.processName + " pid " + p.pid + " (a task)", t.getValue(), 0));
            break;
        }
        for (String pkg : shown) if (!s.has(pkg) && (all || s.reasons.isEmpty())) s.reasons.add(new Reason("open", pkg, "app " + pkg + " starts (a task)", tasks.get(pkg), 0));
        if (all || s.reasons.isEmpty()) for (ActivityManager.RunningServiceInfo i : ams.getServices(Integer.MAX_VALUE, 0)) {
            if (!i.foreground || (i.flags & ActivityManager.RunningServiceInfo.FLAG_PERSISTENT_PROCESS) != 0 || s.has(i.service.getPackageName()) || waits(i.service)) continue;
            s.reasons.add(new Reason("service", i.service.getPackageName(), "foreground service " + i.service.flattenToShortString(), 0, 0));
        }
        if (all || s.reasons.isEmpty()) for (String pkg : userJobs(dumpBytes("jobscheduler", "--proto"))) {
            if (s.has(pkg)) continue;
            s.reasons.add(new Reason("transfer", pkg, "a transfer of " + pkg, 0, 0));
        }
        // committed and active: PackageInstallerSession lets go of a session that waits for the user's answer
        if (all || s.reasons.isEmpty()) for (android.content.pm.PackageInstaller.SessionInfo i : SystemServices.ctx.getPackageManager().getPackageInstaller().getAllSessions())
            if (i.isCommitted() && i.isActive() && i.getAppPackageName() != null) s.reasons.add(new Reason("install", i.getAppPackageName(), "the installation of " + i.getAppPackageName(), 0, 0));
        alarms(dumpBytes("alarm", "--proto"), s);
        return s;
    }

    /** The Google services' (microG's) connection for push messages: always there, it only waits, as a planned job does. It is a foreground service without a type in the manifest; what they do for the user (a ring tone, cast) has one.
     *  Theirs alone: an older app's music, clock or navigation has no type either. */
    private static boolean waits(android.content.ComponentName service) {
        if (!service.getPackageName().equals(GOOGLE_SERVICES)) return false;
        try {
            return SystemServices.ctx.getPackageManager().getServiceInfo(service, PackageManager.MATCH_DIRECT_BOOT_AWARE | PackageManager.MATCH_DIRECT_BOOT_UNAWARE).getForegroundServiceType()
                    == android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_NONE;
        } catch (PackageManager.NameNotFoundException e) { return false; }
    }
    private static final String GOOGLE_SERVICES = "com.google.android.gms";

    /** Every reason now, for the user (AHL Settings, the tray); empty where the services do not answer */
    static java.util.List<Reason> reasons() {
        try { return survey(true).reasons; }
        catch (Exception e) { D.warn("broker: why the world stays: " + e); return new java.util.ArrayList<>(); }
    }

    /** The reasons as the user reads them, a line each, in AHL Settings' words; that AHL Settings itself is open counts only where nothing else does. */
    static java.util.List<String> lines(java.util.List<Reason> reasons) {
        java.util.List<String> l = why(reasons);
        if (AppConfig.background().equals("always")) l.add(AppConfig.text("life_always", "Set to always keep running"));
        if (l.isEmpty()) l.add(AppConfig.text("life_none", "Only AHL Settings is open"));
        return l;
    }
    static java.util.List<String> why(java.util.List<Reason> reasons) {
        java.util.List<String> l = new java.util.ArrayList<>();
        for (String[] k : new String[][] {{"open", "life_open", "Open: %s"}, {"service", "life_service", "Working in the background: %s"}, {"transfer", "life_transfer", "Transferring files: %s"}, {"install", "life_install", "Installing: %s"}}) {
            String names = names(reasons, k[0]);
            if (!names.isEmpty()) l.add(AppConfig.text(k[1], k[2], names));
        }
        Reason first = null;
        for (Reason r : reasons) if (r.alarm() && (first == null || (r.kind.equals(first.kind) ? r.in < first.in : r.kind.equals("alarm")))) first = r;   // (a notice before the alarm is not its time)
        if (first != null) {
            long at = System.currentTimeMillis() + first.in;
            int day = android.text.format.DateUtils.isToday(at) ? 0 : android.text.format.DateUtils.FORMAT_SHOW_WEEKDAY;
            l.add(AppConfig.text("life_alarm", "Alarm or timer: %1$s (%2$s)", android.text.format.DateUtils.formatDateTime(SystemServices.ctx, at, android.text.format.DateUtils.FORMAT_SHOW_TIME | day),
                    AppConfig.label(first.pkg)));
        }
        return l;
    }
    /** One line for the tray: that AHL runs, and why or until when */
    static String headline(java.util.List<Reason> reasons) {
        String keep = AppConfig.background(), running = AppConfig.text("tray_running", "AHL is running");
        if (keep.equals("always")) return AppConfig.text("tray_always", "AHL always keeps running");
        for (Reason r : reasons) if (r.kind.equals("open")) return running;
        java.util.List<String> why = why(reasons);
        if (!why.isEmpty()) return AppConfig.text("tray_why", "AHL is running: %1$s", why.get(0));
        long wait = Long.parseLong(keep) * 1000, now = SystemClock.elapsedRealtime(), since = quietSince;
        long left = (since == 0 ? now : Math.max(since, usedAt)) + wait - now;
        if (wait == 0 || left <= 0 || !reasons.isEmpty()) return running;   // (past: a command holds it)
        return AppConfig.text("tray_ends", "AHL ends at %1$s", android.text.format.DateUtils.formatDateTime(SystemServices.ctx, System.currentTimeMillis() + left, android.text.format.DateUtils.FORMAT_SHOW_TIME));
    }
    /** the names of the other apps of that kind (null: every running one) */
    static String names(java.util.List<Reason> reasons, String kind) {
        java.util.Set<String> n = new java.util.LinkedHashSet<>();
        for (Reason r : reasons) if ((kind == null ? !r.alarm() : r.kind.equals(kind)) && !r.pkg.equals(AppConfig.STARTER)) n.add(AppConfig.label(r.pkg));
        return String.join(", ", n);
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
    private static void alarms(byte[] b, Survey s) {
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
            s.reasons.add(new Reason(alarmClock ? "alarm" : "timer", pkg == null ? target : pkg, "alarm of " + (pkg == null ? target : pkg) + " in " + in / 1000 + " s", 0, in));
            if (pkg != null && receivesBoot(pkg)) s.boot = true;
        }
    }
    private static final Pattern RECORD = Pattern.compile("^PendingIntentRecord\\{[0-9a-f]+ ([^ /}]+)");

    /** The packages of the running jobs that are each a foreground service in effect, with its notification (JobSchedulerServiceDumpProto.registered_jobs): a transfer the user started (JobInfo.setUserInitiated), DownloadManager's. Other jobs wait for the next start. */
    private static java.util.Set<String> userJobs(byte[] b) {
        java.util.Set<String> pkgs = new java.util.LinkedHashSet<>();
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
            if (active && pkg != null && (flags & FOREGROUND_JOB) != 0) pkgs.add(pkg);
        }
        return pkgs;
    }
    /** ART Service's background dexopt runs (BackgroundDexoptJob, a job of the system's): the world ends when its pass has, or after the time JobScheduler itself grants a job at least (RUNTIME_MIN_GUARANTEE_MS). What is
     *  left then the next pass does: an app with its code is not compiled again. */
    private static boolean compiles() {
        try {
            byte[] b = dumpBytes("jobscheduler", "--proto");
            Proto top = new Proto(b, 0, b.length);
            while (top.next()) {
                if (top.field != 3 || top.wire != 2) { top.skip(); continue; }
                Proto job = top.message();
                long uid = 0, id = 0; boolean active = false;
                while (job.next()) {
                    if (job.field == 6 && job.wire == 0) active = job.varint() != 0;
                    else if (job.field == 1 && job.wire == 2) {
                        Proto i = job.message();
                        while (i.next()) if (i.wire != 0) i.skip(); else if (i.field == 1) uid = i.varint(); else if (i.field == 2) id = i.varint(); else i.skip();
                    } else job.skip();
                }
                if (active && uid == android.os.Process.SYSTEM_UID && id == DEXOPT_JOB) return true;
            }
        } catch (Exception e) { D.warn("broker: the background dexopt: " + e); }
        return false;
    }
    private static final int DEXOPT_JOB = 27873780;
    private static final long COMPILE_MS = 10 * 60_000;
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

    /** Nothing left to do: a command holding cmd.lock (ahl sandbox am) keeps the broker; checked again at the next poll ("" ended, else why not). update: a new version takes over, the autostart entry stays for it. */
    private static String end(boolean update) {
        int l = nLock(System.getenv("AHL_OUTSIDE") + "/cmd.lock");
        if (l < 0) return update ? "a command runs, the new version waits" : "";
        D.log("broker: " + (update ? "a new version takes over, ends" : "nothing to do for " + AppConfig.background() + " s, ends"));
        if (!update) Autostart.set(false, false, true);
        shutdown(update ? "update" : "idle");
        return "";
    }
    /** The user ends the world (AHL Settings, the tray), as `ahl stop` does: no new version takes over; a command given meanwhile starts the next world. */
    static void quit(String from) {
        synchronized (DeviceLife.class) {
            if (ending) return;
            ending = true;
        }
        D.log("broker: the user ends AHL (" + from + ")");
        try { java.nio.file.Files.writeString(java.nio.file.Path.of(System.getenv("AHL_RUN"), "quit"), ""); }   // (ahl reads it when this world has ended)
        catch (java.io.IOException e) { D.warn("broker: quit: " + e); }
        nLock(System.getenv("AHL_OUTSIDE") + "/cmd.lock");
        shutdown("userrequested");
    }
    private static void shutdown(String why) {
        ending = true;
        // notifications and command sockets go first: a command meanwhile waits for the end (cmd.lock stays held) and starts the next world. The desktop bridge stays for the shutdown, as at `ahl stop`; the next broker replaces its socket
        endCommands();
        SystemServices.ctx.getSystemService(android.os.PowerManager.class).shutdown(false, why, false);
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
        // (a thread of its own: a start under way may hold the zygotes' lock)
        Thread a = new Thread(SystemZygote.AppZygote::endWithWorld, "broker ends apps");
        a.setDaemon(true);
        a.start();
        try { a.join(REST_MS / 2); } catch (InterruptedException e) { }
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
        DesktopTray.end();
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

package ahl;

import android.app.ApplicationExitInfo;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

/** The end of an app's process, told to the starter app (APP_ENDED: package, reason, exit_code, signal, open_logs) when it was a crash that took something from the user, as ActivityManagerService records it (ApplicationExitInfo, with the status the app's zygote reports). */
final class AppEnds extends android.app.IProcessObserver.Stub {
    static final String APP_ENDED = AppConfig.STARTER + ".APP_ENDED", OPEN_LOGS = "io.github.jimbambuli.ahl.OPEN_LOGS";
    private static android.os.Handler handler;
    // the signals of a fault (debuggerd's crash signals): a process that ends by one crashed
    private static final java.util.Set<Integer> FAULTS = java.util.Set.of(4, 5, 6, 7, 8, 11, 31);
    private final Map<Integer, String> pkgs = new ConcurrentHashMap<>();
    /** packages that finished their last activity, with their processes then: a crash of these on the way out is recorded, not told */
    private static final Map<String, java.util.Set<Integer>> closing = new ConcurrentHashMap<>();

    static void start(Context sys) throws android.os.RemoteException {
        android.os.HandlerThread t = new android.os.HandlerThread("app ends");
        t.start();
        handler = t.getThreadHandler();
        android.app.ActivityManager.getService().registerProcessObserver(new AppEnds());
        android.app.ActivityTaskManager.getService().registerTaskStackListener(new android.app.TaskStackListener() {
            @Override public void onTaskCreated(int id, android.content.ComponentName c) { if (c != null) closing.remove(c.getPackageName()); }
            @Override public void onTaskMovedToFront(android.app.ActivityManager.RunningTaskInfo i) { if (i.numActivities > 0) closing.remove(packageOf(i)); }
            // the task's last activity is finishing, by itself or by ActivityManagerService after a crash. Not here: the caller holds WindowManager's lock
            @Override public void onTaskRemovalStarted(android.app.ActivityManager.RunningTaskInfo i) { handler.post(() -> removed(sys, packageOf(i), i.taskId)); }
        });
        // the PendingIntent's broadcast comes from this uid (the system made it) and stays here (not exported)
        sys.registerReceiver(new BroadcastReceiver() {
            @Override public void onReceive(Context c, Intent i) { openLogs(i.getStringExtra("package")); }
        }, new IntentFilter(OPEN_LOGS), null, handler, Context.RECEIVER_NOT_EXPORTED);
    }

    private static String packageOf(android.app.TaskInfo i) {
        android.content.ComponentName c = i.baseActivity != null ? i.baseActivity : i.baseIntent.getComponent();
        return c != null ? c.getPackageName() : "";
    }

    private static void removed(Context sys, String pkg, int task) {
        android.app.ActivityManager am = sys.getSystemService(android.app.ActivityManager.class);
        for (android.app.ActivityManager.RunningTaskInfo t : am.getRunningTasks(Integer.MAX_VALUE))
            if (t.taskId != task && t.numActivities > 0 && packageOf(t).equals(pkg)) return;
        java.util.Set<Integer> live = new java.util.HashSet<>();
        for (android.app.ActivityManager.RunningAppProcessInfo p : am.getRunningAppProcesses()) if (java.util.List.of(p.pkgList).contains(pkg)) live.add(p.pid);
        java.util.List<android.app.ActivityManager.ProcessErrorStateInfo> errors = am.getProcessesInErrorState();
        if (errors != null) for (android.app.ActivityManager.ProcessErrorStateInfo e : errors) if (live.contains(e.pid)) return;
        closing.put(pkg, live);   // without a process that has ended already: that was its end, not its way out
    }

    @Override public void onProcessStarted(int pid, int processUid, int packageUid, String packageName, String processName) {
        if (android.os.UserHandle.getAppId(processUid) >= android.os.Process.FIRST_APPLICATION_UID && packageName != null) pkgs.put(pid, packageName);
    }
    @Override public void onForegroundActivitiesChanged(int pid, int uid, boolean foreground) { }
    @Override public void onForegroundServicesChanged(int pid, int uid, int serviceTypes) { }

    @Override public void onProcessDied(int pid, int uid) {
        String pkg = pkgs.remove(pid);
        if (pkg == null || pkg.equals(AppConfig.STARTER)) return;
        // ApplicationExitInfo is complete once the zygote's status arrived (AppExitInfoTracker): asked a moment later
        handler.postDelayed(() -> ended(pkg, pid, 0), 300);
    }

    private static void ended(String pkg, int pid, int tries) {
        Context sys = SystemServices.ctx;
        java.util.List<ApplicationExitInfo> l = sys.getSystemService(android.app.ActivityManager.class).getHistoricalProcessExitReasons(pkg, pid, 1);
        ApplicationExitInfo e = l.isEmpty() ? null : l.get(0);
        if ((e == null || e.getReason() == ApplicationExitInfo.REASON_UNKNOWN) && tries < 10) { handler.postDelayed(() -> ended(pkg, pid, tries + 1), 300); return; }
        if (e == null) { D.log("broker: process " + pkg + " pid " + pid + " ended, no exit info"); return; }
        final boolean isolated = android.os.Process.isIsolated(e.getRealUid());
        int code = 0, signal = -1;
        String reason;
        switch (e.getReason()) {
            case ApplicationExitInfo.REASON_CRASH: reason = "crash"; code = 10; break;
            case ApplicationExitInfo.REASON_CRASH_NATIVE: reason = "native"; signal = e.getStatus(); code = 128 + signal; break;
            case ApplicationExitInfo.REASON_SIGNALED:
                signal = e.getStatus();
                reason = FAULTS.contains(signal) ? "native" : null;
                code = 128 + signal;
                break;
            case ApplicationExitInfo.REASON_ANR: reason = "anr"; break;
            case ApplicationExitInfo.REASON_LOW_MEMORY:
                reason = e.getImportance() <= android.app.ActivityManager.RunningAppProcessInfo.IMPORTANCE_VISIBLE ? "low_memory" : null;
                break;
            default: reason = null;
        }
        if (reason == null) {
            D.log("broker: process " + pkg + " pid " + pid + " ended: reason " + e.getReason() + " status " + e.getStatus()
                    + " importance " + e.getImportance() + " " + e.getDescription() + ": no crash");
            return;
        }
        D.log("broker: " + (isolated ? "isolated " : "") + "process " + pkg + " pid " + pid + " ended: " + reason + ", exit code " + code + " signal " + signal);
        if (isolated) return;   // the app goes on
        if (closing.getOrDefault(pkg, java.util.Set.of()).contains(pid)) { D.log("broker: " + pkg + " was closing: not told"); return; }
        Intent i = new Intent(APP_ENDED).setPackage(AppConfig.STARTER).putExtra("package", pkg).putExtra("reason", reason).putExtra("exit_code", code).putExtra("signal", signal)
                .putExtra("open_logs", android.app.PendingIntent.getBroadcast(sys, pkg.hashCode(), new Intent(OPEN_LOGS).setPackage(sys.getPackageName())
                        .putExtra("package", pkg), android.app.PendingIntent.FLAG_IMMUTABLE | android.app.PendingIntent.FLAG_UPDATE_CURRENT));
        sys.sendBroadcastAsUser(i, android.os.UserHandle.SYSTEM);
    }

    private static Dbus bus;   // kept: a click each

    private static void openLogs(String pkg) {
        if (pkg == null) return;
        try (android.os.ParcelFileDescriptor f = android.os.ParcelFileDescriptor.open(D.logPath(pkg), android.os.ParcelFileDescriptor.MODE_READ_ONLY)) {
            if (bus == null) bus = Dbus.session();
            Portal.request(bus, "org.freedesktop.portal.OpenURI", "OpenDirectory", "sha{sv}", new Object[] {"", f.getFd()}, (r, m) -> { });
        } catch (Exception e) { D.warn("broker: the log folder of " + pkg + " not opened: " + e); }
    }
}

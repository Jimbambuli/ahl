package ahl;

import android.app.ApplicationExitInfo;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

/**
 * The end of an app's process, told to the starter app (APP_ENDED: package, reason, exit_code, signal, open_logs) when it was
 * a crash, as ActivityManagerService records it (ApplicationExitInfo, with the status the app's zygote reported,
 * ahl.SystemZygote) and as Android itself would show it: reason "crash" (an exception the app did not catch: exit_code 10, as
 * RuntimeInit kills the process before its System.exit(10)), "native" (REASON_CRASH_NATIVE, or REASON_SIGNALED with a signal
 * of a fault: SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGABRT, SIGSYS, SIGTRAP; signal and exit_code 128 + it), "anr" (not
 * responding), "low_memory" (REASON_LOW_MEMORY while the app was in front or visible: Android ended it for memory). Any other
 * end is none: the user's (a window closed: its task removed, REASON_USER_REQUESTED), the app's own (an exit status, a SIGKILL
 * to itself as a Unity game quits), a force stop, a permission revoked, a cached process ended. open_logs: a PendingIntent of
 * the system that opens the folder of the app's log on the desktop (OpenURI portal, OpenDirectory).
 */
final class AppEnds extends android.app.IProcessObserver.Stub {
    static final String APP_ENDED = AppConfig.STARTER + ".APP_ENDED", OPEN_LOGS = "io.github.jimbambuli.ahl.OPEN_LOGS";
    private static android.os.Handler handler;
    // the signals of a fault (debuggerd's crash signals): a process that ends by one crashed
    private static final java.util.Set<Integer> FAULTS = java.util.Set.of(4, 5, 6, 7, 8, 11, 31);
    private final Map<Integer, String> pkgs = new ConcurrentHashMap<>();   // pid -> package of a running app process

    static void start(Context sys) throws android.os.RemoteException {
        android.os.HandlerThread t = new android.os.HandlerThread("app ends");
        t.start();
        handler = t.getThreadHandler();
        android.app.ActivityManager.getService().registerProcessObserver(new AppEnds());
        // the PendingIntent's broadcast comes from this uid (the system made it) and stays here (not exported)
        sys.registerReceiver(new BroadcastReceiver() {
            @Override public void onReceive(Context c, Intent i) { openLogs(i.getStringExtra("package")); }
        }, new IntentFilter(OPEN_LOGS), null, handler, Context.RECEIVER_NOT_EXPORTED);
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
        D.log("broker: process " + pkg + " pid " + pid + " ended: " + reason + ", exit code " + code + " signal " + signal);
        Intent i = new Intent(APP_ENDED).setPackage(AppConfig.STARTER).putExtra("package", pkg).putExtra("reason", reason).putExtra("exit_code", code).putExtra("signal", signal)
                .putExtra("open_logs", android.app.PendingIntent.getBroadcast(sys, pkg.hashCode(), new Intent(OPEN_LOGS).setPackage(sys.getPackageName())
                        .putExtra("package", pkg), android.app.PendingIntent.FLAG_IMMUTABLE | android.app.PendingIntent.FLAG_UPDATE_CURRENT));
        sys.sendBroadcastAsUser(i, android.os.UserHandle.SYSTEM);
    }

    /** the folder of the app's log, its file selected (OpenURI portal: OpenDirectory with the file) */
    private static void openLogs(String pkg) {
        if (pkg == null) return;
        try (android.os.ParcelFileDescriptor f = android.os.ParcelFileDescriptor.open(D.logPath(pkg), android.os.ParcelFileDescriptor.MODE_READ_ONLY)) {
            Portal.request(Dbus.session(), "org.freedesktop.portal.OpenURI", "OpenDirectory", "sha{sv}", new Object[] {"", f.getFd()}, (r, m) -> { });
        } catch (Exception e) { D.warn("broker: the log folder of " + pkg + " not opened: " + e); }
    }
}

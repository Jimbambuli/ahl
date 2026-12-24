package ahl;

import android.app.ActivityManager;
import android.app.ActivityTaskManager;
import android.app.WindowConfiguration;
import android.content.Context;
import android.content.pm.PackageManager;
import android.os.SystemProperties;

/** Tells AHL's NFC HAL (aosp/vendor/ahl/hal/nfc) whether an app's window is to be seen (ahl.nfc.poll): only then does it look for tags. A phone's NFC polls while its screen is on and unlocked; here the reader is also that of the desktop's programs, which have it to themselves while no app is shown. */
final class HostNfc {
    private static final String POLL = "ahl.nfc.poll";
    private static final java.util.concurrent.ExecutorService WORK = java.util.concurrent.Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "host-nfc"); t.setDaemon(true); return t;
    });
    private static boolean told;

    static void start(Context ctx) throws android.os.RemoteException {
        if (!ctx.getPackageManager().hasSystemFeature(PackageManager.FEATURE_NFC)) return;
        SystemProperties.set(POLL, "0");
        ActivityTaskManager.getService().registerTaskStackListener(new android.app.TaskStackListener() {
            @Override public void onTaskStackChanged() { look(); }
            @Override public void onTaskFocusChanged(int id, boolean focused) { look(); }
            @Override public void onTaskMovedToBack(ActivityManager.RunningTaskInfo i) { look(); }
            @Override public void onTaskRemoved(int id) { look(); }
        });
        // an app's process that comes to have a visible activity, or no more, is told after the tasks changed
        ActivityManager.getService().registerProcessObserver(new android.app.IProcessObserver.Stub() {
            @Override public void onProcessStarted(int pid, int uid, int packageUid, String pkg, String process) {}
            @Override public void onForegroundActivitiesChanged(int pid, int uid, boolean shown) { look(); }
            @Override public void onForegroundServicesChanged(int pid, int uid, int types) {}
            @Override public void onProcessDied(int pid, int uid) { look(); }
        });
    }

    private static void look() { WORK.execute(HostNfc::tell); }

    private static void tell() {
        boolean shown = false;   // not the home activity, which has no window on the desktop
        for (ActivityManager.RunningTaskInfo i : DesktopTasks.served().getTasks(Integer.MAX_VALUE))
            shown |= i.isVisibleRequested && i.getActivityType() == WindowConfiguration.ACTIVITY_TYPE_STANDARD;
        if (shown == told) return;
        told = shown;
        SystemProperties.set(POLL, shown ? "1" : "0");
        D.log("nfc: " + (shown ? "an app's window is shown: tags are looked for" : "no app's window is shown: the reader is the desktop's"));
    }
}

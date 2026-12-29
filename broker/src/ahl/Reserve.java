package ahl;

import android.app.usage.UsageStats;
import android.app.usage.UsageStatsManager;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.os.SystemProperties;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;

/** One sandbox with its zygote ahead of its app's start, as a device's zygote waits since boot: of the installed app used most in the last days that has none. It is always a new one, in which
 *  no code of the app has run; ActivityManagerService alone has a process forked in it, and only if it still gives what the app may have then (SystemZygote.AppZygote.of), else it ends unused.
 *  None on a machine with little memory, none while memory is short. */
final class Reserve {
    private static final long QUIET_MS = 10_000, LOOK_MS = 30_000, DAYS_MS = TimeUnit.DAYS.toMillis(7);
    private static final ScheduledExecutorService TIMER = Executors.newSingleThreadScheduledExecutor(r -> {
        Thread t = new Thread(r, "app-reserve"); t.setDaemon(true); return t;
    });
    private static ScheduledFuture<?> next;
    private static SystemZygote.AppZygote held;   // (this timer's thread alone)
    private static String heldFor;

    /** A process started or a sandbox ended: looked at once nothing of the kind has happened for a while, so that it takes no start's time. */
    static void later() { in(QUIET_MS); }

    private static synchronized void in(long ms) {
        if (next != null) next.cancel(false);
        next = TIMER.schedule(Reserve::look, ms, TimeUnit.MILLISECONDS);
    }

    private static void look() {
        try {
            if (held != null && !held.reserved()) {
                boolean taken = held.taken();
                held = null;
                if (!taken) return;   // it ended by itself: none again before the next start
            }
            String pkg = wanted() ? best() : null;
            if (held != null && !heldFor.equals(pkg)) { held.endReserve(pkg == null ? "no longer kept ahead" : "another app is used more"); held = null; }
            if (held == null && pkg != null) {
                SystemZygote.AppZygote z = SystemZygote.sandboxOf(pkg, SystemZygote.appInet(pkg));
                try { if (z.reserve()) { held = z; heldFor = pkg; D.log("reserve: a sandbox for " + pkg); } } finally { z.started(false); }
            }
            if (held != null) in(LOOK_MS);   // (memory may become short)
        } catch (Throwable e) { D.warn("reserve: " + android.util.Log.getStackTraceString(e)); }   // the next start or end looks again
    }

    private static boolean wanted() throws android.os.RemoteException {
        return !"off".equals(AppConfig.get(AppConfig.STARTER, "reserve"))
                && android.os.Process.getTotalMemory() >> 20 >= SystemProperties.getInt("ro.ahl.reserve.memory_mb", 11_000)
                && SystemServices.ams.getMemoryTrimLevel() == com.android.internal.app.procstats.ProcessStats.ADJ_MEM_FACTOR_NORMAL
                && SystemServices.ctx.getSystemService(android.os.UserManager.class).isUserUnlocked();
    }

    /** The app launched most often, of those with a launcher entry that are neither stopped nor suspended and have no sandbox but the reserve itself; null: none was used often enough. */
    private static String best() {
        long now = System.currentTimeMillis();
        List<UsageStats> days = SystemServices.ctx.getSystemService(UsageStatsManager.class).queryUsageStats(UsageStatsManager.INTERVAL_DAILY, now - DAYS_MS, now);
        Map<String, Integer> launches = new HashMap<>();
        Map<String, Long> last = new HashMap<>();
        for (UsageStats s : days) {
            launches.merge(s.getPackageName(), s.getAppLaunchCount(), Integer::sum);
            last.merge(s.getPackageName(), s.getLastTimeUsed(), Math::max);
        }
        PackageManager pm = SystemServices.ctx.getPackageManager();
        String best = null;
        int most = SystemProperties.getInt("ro.ahl.reserve.launches", 3);
        for (Map.Entry<String, Integer> e : launches.entrySet()) {
            String p = e.getKey();
            int n = e.getValue();
            if (n < most || best != null && n == most && last.get(p) <= last.get(best)) continue;
            try {
                ApplicationInfo a = pm.getApplicationInfo(p, 0);
                if (!a.sourceDir.startsWith("/data/app/") || !a.enabled || (a.flags & (ApplicationInfo.FLAG_STOPPED | ApplicationInfo.FLAG_SUSPENDED)) != 0
                        || pm.getLaunchIntentForPackage(p) == null || SystemZygote.AppZygote.used(a.uid)) continue;
            } catch (PackageManager.NameNotFoundException x) { continue; }   // removed since
            best = p;
            most = n;
        }
        return best;
    }
}

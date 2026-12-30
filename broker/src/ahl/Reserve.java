package ahl;

import android.os.SystemProperties;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;

/** One sandbox with its zygote ahead of any app's start, as a device's zygote waits since boot (SystemZygote.AppZygote.neutral): nothing of an app is in it, and the next app that starts
 *  gets it. The user may switch it off or, on a machine with little memory, on; none while memory is short. */
final class Reserve {
    private static final long QUIET_MS = 3_000, LOOK_MS = 30_000;
    private static final ScheduledExecutorService TIMER = Executors.newSingleThreadScheduledExecutor(r -> {
        Thread t = new Thread(r, "app-reserve"); t.setDaemon(true); return t;
    });
    private static ScheduledFuture<?> next;

    /** A process started or a sandbox ended: looked at once nothing of the kind has happened for a while, so that it takes no start's time. */
    static void later() { in(QUIET_MS); }

    private static synchronized void in(long ms) {
        if (next != null) next.cancel(false);
        next = TIMER.schedule(Reserve::look, ms, TimeUnit.MILLISECONDS);
    }

    private static void look() {
        try {
            if (wanted()) SystemZygote.AppZygote.keepNeutral();
            else SystemZygote.AppZygote.endNeutral("none is kept");
            if (on()) in(LOOK_MS);   // (memory may become short, and is not any more)
        } catch (Throwable e) { D.warn("reserve: " + android.util.Log.getStackTraceString(e)); }   // the next start or end looks again
    }

    /** The user's choice; without one, by the machine's memory. */
    static boolean on() {
        String v = AppConfig.get(AppConfig.STARTER, "reserve");
        return v != null ? v.equals("on") : android.os.Process.getTotalMemory() >> 20 >= SystemProperties.getInt("ro.ahl.reserve.memory_mb", 11_000);
    }

    private static boolean wanted() throws android.os.RemoteException {
        return on()
                && SystemServices.ams.getMemoryTrimLevel() == com.android.internal.app.procstats.ProcessStats.ADJ_MEM_FACTOR_NORMAL;
    }
}

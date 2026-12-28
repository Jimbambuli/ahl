package ahl;

import android.os.ParcelFileDescriptor;
import android.os.PowerManager;
import java.util.concurrent.atomic.AtomicBoolean;

/** The world ends with the desktop session, as a device shuts down: AOSP's ShutdownThread (PowerManager.shutdown, as `ahl stop`), then sys.powerctl ends the broker. logind's PrepareForShutdown tells it. */
final class SessionEnd {
    static final String LOGIN = DesktopIdle.LOGIN, LOGIN_PATH = DesktopIdle.LOGIN_PATH;

    private static final AtomicBoolean ENDED = new AtomicBoolean();
    private static ParcelFileDescriptor delay;

    static void start(android.content.Context ctx) {
        PowerManager power = ctx.getSystemService(PowerManager.class);
        Thread t = new Thread(() -> {
            nTerminated();
            D.log("broker: SIGTERM, ends");
            ENDED.set(true);
            DeviceLife.halt();
        }, "broker sigterm");
        t.setDaemon(true);
        t.start();
        try {
            Dbus bus = Dbus.system();
            bus.subscribe(LOGIN, LOGIN_PATH, LOGIN + ".Manager", "PrepareForShutdown", (p, i, m, a) -> {
                if ((Boolean) a[0]) end(power, "the machine shuts down (logind's PrepareForShutdown)");
                else if (!ENDED.get()) delay(bus);
            });
            delay(bus);
        } catch (Dbus.Error e) { D.warn("broker: session end: no system bus: " + e.getMessage()); }
    }

    private static synchronized void delay(Dbus bus) {
        if (delay != null) return;
        try {
            Object fd = bus.call(LOGIN, LOGIN_PATH, LOGIN + ".Manager", "Inhibit", "ssss", "shutdown", DesktopIdle.NAME, "Android shuts down first", "delay")[0];
            delay = ParcelFileDescriptor.adoptFd(((Number) fd).intValue());
        } catch (Dbus.Error | RuntimeException e) { D.warn("broker: session end: no delay inhibitor of the machine's shutdown: " + e.getMessage()); }
    }

    /** once: AOSP's shutdown; the delay inhibitor stays open until the broker's process ends */
    private static void end(PowerManager power, String why) {
        if (!ENDED.compareAndSet(false, true)) return;
        D.log("broker: session end: " + why + ": Android shuts down");
        power.shutdown(false, "session end", false);
    }

    /** returns once init (device-world.sh) ends the broker with SIGTERM */
    private static native void nTerminated();

    /** Whether the world may start a sandbox: not once the session ends. */
    static boolean mayStart() { return !ENDED.get(); }
}

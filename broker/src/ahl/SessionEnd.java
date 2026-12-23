package ahl;

import android.os.ParcelFileDescriptor;
import android.os.PowerManager;
import java.util.concurrent.atomic.AtomicBoolean;

/** The world ends with the desktop session, as a device shuts down: AOSP's ShutdownThread (PowerManager.shutdown, as `ahl stop`), then sys.powerctl ends the broker. logind's PrepareForShutdown and the end of the session's Flatpak portal tell the session's end. */
final class SessionEnd {
    static final String LOGIN = DesktopIdle.LOGIN, LOGIN_PATH = DesktopIdle.LOGIN_PATH, SPAWNER = "org.freedesktop.portal.Flatpak";

    private static final AtomicBoolean ENDED = new AtomicBoolean();
    private static ParcelFileDescriptor delay;
    private static Dbus sessionBus;
    private static volatile boolean spawner;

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
                if ((Boolean) a[0]) end(power, "the machine shuts down (logind's PrepareForShutdown)", true);
                else if (!ENDED.get()) delay(bus);
            });
            delay(bus);
        } catch (Dbus.Error e) { D.warn("broker: session end: no system bus: " + e.getMessage()); }
        if (!Dbus.FLATPAK) return;
        try {
            sessionBus = Dbus.session();
            sessionBus.watch(SPAWNER, false, present -> {
                boolean was = spawner;
                spawner = present;
                if (was && !present) end(power, "the session's Flatpak portal ended, and every sandbox of the world with it", false);
            });
        } catch (Dbus.Error e) { D.warn("broker: session end: no session bus: " + e.getMessage()); }
    }

    private static synchronized void delay(Dbus bus) {
        if (delay != null) return;
        try {
            Object fd = bus.call(LOGIN, LOGIN_PATH, LOGIN + ".Manager", "Inhibit", "ssss", "shutdown", DesktopIdle.NAME, "Android shuts down first", "delay")[0];
            delay = ParcelFileDescriptor.adoptFd(((Number) fd).intValue());
        } catch (Dbus.Error | RuntimeException e) { D.warn("broker: session end: no delay inhibitor of the machine's shutdown: " + e.getMessage()); }
    }

    /** once: AOSP's shutdown (asDevice), else the broker's end at once; the delay inhibitor stays open until the broker's process ends */
    private static void end(PowerManager power, String why, boolean asDevice) {
        if (!ENDED.compareAndSet(false, true)) return;
        D.log("broker: session end: " + why + (asDevice ? ": Android shuts down" : ": the broker ends"));
        if (asDevice) power.shutdown(false, "session end", false); else DeviceLife.halt();
    }

    /** returns once init (device-world.sh) ends the broker with SIGTERM */
    private static native void nTerminated();

    /** Whether the world may start a sandbox: not once the session ends. In a Flatpak the portal is asked, not only its last signal: a sandbox that ended with the portal is reaped before the broker hears of the portal's end. */
    static boolean mayStart() {
        if (ENDED.get()) return false;
        if (sessionBus == null || !spawner) return true;
        try {
            return (Boolean) sessionBus.call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "NameHasOwner", "s", SPAWNER)[0];
        } catch (Dbus.Error e) { return true; }
    }
}

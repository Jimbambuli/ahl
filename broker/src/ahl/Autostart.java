package ahl;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

/** The broker's entry in the desktop session's autostart: while an alarm of the user is set, or AHL always goes on, the session starts the broker (ahl boot). */
final class Autostart {
    static final String ITF = "org.freedesktop.portal.Background", NAME = "io.github.Jimbambuli.AHL.desktop";
    private static final String MODE = System.getenv("AHL_AUTOSTART");
    private static final Path ENTRY = Paths.get("/data/system/autostart-entry"), REFUSED = Paths.get("/data/system/autostart-refused");
    private static Boolean done;       // what was brought about last; null: nothing, or it failed
    private static boolean writing;
    private static long next, wait;    // after a failure: not before (elapsedRealtime), the wait before the one after
    private static final long WAIT_MS = 60_000, MAX_WAIT_MS = 3600_000;

    static String state() {
        return Files.exists(ENTRY) ? "entry" : Files.exists(REFUSED) ? "refused" : "none";
    }

    /** The entry stands (true) or goes (false); now when the broker ends (sync), else on a thread of its own (D-Bus may be slow). DeviceLife asks at each look: what failed is tried again, after a minute and then less often. */
    static void set(boolean on, boolean background, boolean sync) {
        synchronized (STATE) {
            if (MODE == null || Boolean.valueOf(on).equals(done)) return;
            if (!sync && (writing || android.os.SystemClock.elapsedRealtime() < next)) return;
            writing = true;
        }
        if (on && background) mark(REFUSED, false);
        if (sync) bring(on); else new Thread(() -> bring(on), "autostart").start();
    }
    private static final Object STATE = new Object();

    private static synchronized void bring(boolean on) {
        boolean ok = false;
        try { ok = write(on); }
        finally {
            synchronized (STATE) {
                writing = false;
                done = ok ? on : null;
                wait = ok ? 0 : Math.min(Math.max(2 * wait, WAIT_MS), MAX_WAIT_MS);
                next = ok ? 0 : android.os.SystemClock.elapsedRealtime() + wait;
            }
        }
        if (!ok) D.warn("broker: autostart: the entry is not " + (on ? "made" : "removed") + ", again in " + wait / 1000 + " s");
    }

    private static boolean write(boolean on) {
        try {
            if ("portal".equals(MODE)) return portal(on);
            Path f = Paths.get(MODE, NAME);
            if (on) {
                Files.createDirectories(f.getParent());
                Files.write(f, DesktopEntries.text(List.of("Type=Application", "Name=AHL", "Comment=Android services: your alarms in Android apps, and the apps in the background",
                        "Exec=" + DesktopEntries.quote(System.getenv("AHL_CLI")) + " boot", "NoDisplay=true", "Terminal=false")).getBytes(StandardCharsets.UTF_8));
            } else if (!Files.deleteIfExists(f)) { mark(ENTRY, false); return true; }
            mark(ENTRY, on);
            D.log("broker: autostart " + (on ? "entry " + f : "entry removed"));
            return true;
        } catch (IOException | IllegalArgumentException | Dbus.Error e) { D.warn("broker: autostart: " + e); return false; }
    }

    /** whether the portal answered: the entry is as wanted, or the user refused it */
    private static boolean portal(boolean on) throws Dbus.Error {
        if (on ? Files.exists(REFUSED) || Files.exists(ENTRY) : !Files.exists(ENTRY)) return true;
        Dbus bus = Dbus.session();
        CountDownLatch l = new CountDownLatch(1);
        boolean[] answered = {false};
        Map<String, Object> o = new HashMap<>();
        o.put("reason", "Your alarms in Android apps, and the apps in the background if AHL always goes on");
        o.put("autostart", on);
        o.put("commandline", new Dbus.Var("as", List.of("ahl", "boot")));
        o.put("dbus-activatable", false);
        Portal.request(bus, ITF, "RequestBackground", "sa{sv}", new Object[] {""}, o, (r, m) -> {
            D.log("broker: autostart " + on + ": portal response " + r + ", " + m);
            boolean set = Boolean.TRUE.equals(m.get("autostart"));
            if (on ? set : r == 0) mark(ENTRY, on);
            if (on && !set && r != 2) mark(REFUSED, true);
            answered[0] = on ? r != 2 : r == 0;
            l.countDown();
        });
        try { return l.await(on ? 120 : 5, TimeUnit.SECONDS) && answered[0]; } catch (InterruptedException e) { return false; }
        finally { bus.close(); }
    }

    private static void mark(Path p, boolean v) {
        if (Files.exists(p) == v) return;
        try { if (v) Files.write(p, new byte[0]); else Files.deleteIfExists(p); AppConfig.changed(AppConfig.STARTER); }
        catch (IOException e) { D.warn("broker: autostart: " + e); }
    }
}

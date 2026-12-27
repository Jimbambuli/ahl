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
    private static Boolean wanted;

    static String state() {
        return Files.exists(ENTRY) ? "entry" : Files.exists(REFUSED) ? "refused" : "none";
    }

    /** The entry stands (true) or goes (false); now when the broker ends (sync), else on a thread of its own (D-Bus may be slow). */
    static void set(boolean on, boolean background, boolean sync) {
        synchronized (Autostart.class) {
            if (MODE == null || Boolean.valueOf(on).equals(wanted)) return;
            wanted = on;
        }
        if (on && background) mark(REFUSED, false);
        if (sync) write(on); else new Thread(() -> write(on), "autostart").start();
    }

    private static synchronized void write(boolean on) {
        try {
            if ("portal".equals(MODE)) { portal(on); return; }
            Path f = Paths.get(MODE, NAME);
            if (on) {
                Files.createDirectories(f.getParent());
                Files.write(f, DesktopEntries.text(List.of("Type=Application", "Name=AHL", "Comment=Android services: your alarms in Android apps, and the apps in the background",
                        "Exec=" + DesktopEntries.quote(System.getenv("AHL_CLI")) + " boot", "NoDisplay=true", "Terminal=false")).getBytes(StandardCharsets.UTF_8));
            } else if (!Files.deleteIfExists(f)) { mark(ENTRY, false); return; }
            mark(ENTRY, on);
            D.log("broker: autostart " + (on ? "entry " + f : "entry removed"));
        } catch (IOException | IllegalArgumentException | Dbus.Error e) { D.warn("broker: autostart: " + e); }
    }

    private static void portal(boolean on) throws Dbus.Error {
        if (on ? Files.exists(REFUSED) || Files.exists(ENTRY) : !Files.exists(ENTRY)) return;
        Dbus bus = Dbus.session();
        CountDownLatch l = new CountDownLatch(1);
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
            l.countDown();
        });
        try { l.await(on ? 120 : 5, TimeUnit.SECONDS); } catch (InterruptedException e) { }
    }

    private static void mark(Path p, boolean v) {
        if (Files.exists(p) == v) return;
        try { if (v) Files.write(p, new byte[0]); else Files.deleteIfExists(p); AppConfig.changed(AppConfig.STARTER); }
        catch (IOException e) { D.warn("broker: autostart: " + e); }
    }
}

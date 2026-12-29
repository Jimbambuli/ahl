package ahl;

import android.os.Bundle;
import android.os.Message;
import android.os.Messenger;
import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * AHL Settings' side of the backup of everything, which the command line does outside the broker's sandbox (rust/backup). A backup or a restore needs the world at rest: the file is picked here, in the desktop's
 * dialog; then the world restarts, and in between ahl does it.
 */
final class Backup {
    private Backup() {}
    /** Messages to AHL Settings: the file is picked (its data: "path" and what the file says of itself), the dialog was closed, there is no dialog. */
    private static final int PICKED = 0, CANCELLED = 1, FAILED = 2;

    private static Path home(String name) { return Paths.get(System.getenv("AHL_HOME"), name); }
    private static final java.util.regex.Pattern DOCUMENT = java.util.regex.Pattern.compile("[0-9A-Za-z_-]+");

    /**
     * x: "do" pick ("restore": a file to restore, else "name" for a new one; "title"; the answer comes to "messenger"), start ("restore" or not, "data", "path"), delete ("earlier": data kept by
     * a restore). Without: how the last one ended (KEY VALUE as rust/backup writes them) and "earliers", the data kept, with their bytes ("sizes").
     */
    static Bundle call(Bundle x) {
        String what = x == null ? null : x.getString("do");
        if (what == null) return state();
        switch (what) {
            case "pick": pick(x.getBoolean("restore"), String.valueOf(x.getString("name")), String.valueOf(x.getString("title")), x.getParcelable("messenger", Messenger.class)); return null;
            case "start": start(x.getBoolean("restore"), x.getBoolean("data"), String.valueOf(x.getString("path"))); return null;
            case "delete": delete(String.valueOf(x.getString("earlier"))); return null;
            default: throw new IllegalArgumentException("backup " + what);
        }
    }

    private static Bundle state() {
        Bundle r = new Bundle();
        try { fill(r, Files.readAllLines(Paths.get(System.getenv("AHL_OUTSIDE"), "backup"))); }
        catch (IOException e) { }   // none yet
        ArrayList<String> l = new ArrayList<>();
        String[] names = home("").toFile().list();
        if (names != null) for (String n : names) if (n.matches("earlier-\\d+")) l.add(n);
        r.putStringArrayList("earliers", l);
        long[] sizes = new long[l.size()];
        for (int i = 0; i < sizes.length; i++) try { sizes[i] = HeldDir.size(home(l.get(i))); } catch (IOException e) { D.warn("backup: " + e); }
        r.putLongArray("sizes", sizes);
        return r;
    }
    private static void fill(Bundle r, List<String> lines) {
        for (String l : lines) { int i = l.indexOf(' '); if (i > 0) r.putString(l.substring(0, i), l.substring(i + 1)); }
    }

    private static void pick(boolean restore, String name, String title, Messenger to) {
        if (to == null) throw new IllegalArgumentException("backup: messenger");
        Thread t = new Thread(() -> {
            Dbus b = null;
            try {
                Dbus bus = b = Dbus.session();
                Map<String, Object> o = new HashMap<>();
                if (!restore) o.put("current_name", name.replaceAll("[/\\x00-\\x1f]", "_"));
                Portal.request(bus, DesktopSave.FILE_CHOOSER, restore ? "OpenFile" : "SaveFile", "ssa{sv}", new Object[] {"", title}, o, (r, m) -> {
                    String path = r == 0 ? DesktopSave.path(m.get("uris")) : null;
                    answer(to, path != null ? PICKED : r == 1 ? CANCELLED : FAILED, path == null ? null : about(restore, path));
                    bus.close();
                });
            } catch (Throwable e) {
                D.warn("broker: backup: " + e);
                if (b != null) b.close();
                answer(to, FAILED, null);
            }
        }, "backup-pick");
        t.setDaemon(true);
        t.start();
    }
    /** "path", and of a file to restore what its first member says (none: no "format"). ahl looks closely before it changes anything. */
    private static Bundle about(boolean restore, String path) {
        Bundle r = new Bundle();
        if (restore) try (java.io.InputStream in = Files.newInputStream(Paths.get(path))) {
            String s = new String(in.readNBytes(8192), StandardCharsets.UTF_8);
            java.util.regex.Matcher m = java.util.regex.Pattern.compile("\\x00(format \\d+\\n(?:[a-z]+ .*\\n)+)").matcher(s);   // (after the tar's header)
            if (m.find()) fill(r, List.of(m.group(1).split("\n")));
        } catch (IOException e) { D.warn("broker: backup: " + e); }
        r.putString("path", path);
        return r;
    }
    private static void answer(Messenger to, int what, Bundle data) {
        Message m = Message.obtain(null, what);
        if (data != null) m.setData(data);
        try { to.send(m); } catch (android.os.RemoteException e) { }
    }

    /** ahl is told the document of the portal the user picked, RUNTIME/doc/DOCUMENT/NAME, not a path: it asks the portal itself for its file. */
    private static void start(boolean restore, boolean data, String path) {
        Path up = Paths.get(path).getParent();
        String document = up == null || up.getFileName() == null ? "" : up.getFileName().toString();
        if (!DOCUMENT.matcher(document).matches()) throw new IllegalArgumentException("backup: no document");
        try { Files.write(Paths.get(System.getenv("AHL_RUN"), "backup"), ((restore ? "restore" : "backup") + "\n" + (data ? "yes" : "no") + "\n" + document + "\n").getBytes(StandardCharsets.UTF_8)); }
        catch (IOException e) { throw new IllegalStateException("backup: " + e, e); }
        D.log("backup: the world restarts for a " + (restore ? "restore" : "backup"));
        android.os.PowerManager power = SystemServices.ctx.getSystemService(android.os.PowerManager.class);
        new Thread(() -> power.reboot("ahl-backup"), "restart").start();
    }

    private static void delete(String earlier) {
        if (!earlier.matches("earlier-\\d+")) throw new IllegalArgumentException("backup: " + earlier);
        try { HeldDir.deleteTree(home(earlier)); }
        catch (IOException e) { throw new IllegalStateException("backup: " + earlier + ": " + e, e); }
    }
}

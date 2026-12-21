package ahl;

import android.os.Bundle;
import android.os.Message;
import android.os.Messenger;
import android.os.ParcelFileDescriptor;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * A file of the starter saved where the user picks it in the desktop's file dialog (FileChooser.SaveFile; AHL Settings' error
 * report, AppConfig "save"): the portal names the file (file:// URI; in a Flatpak the document portal's path), the broker
 * writes it. The answer goes to the starter's Messenger: what 0 saved, 1 the user cancelled, 2 failed.
 */
final class DesktopSave {
    static final String FILE_CHOOSER = "org.freedesktop.portal.FileChooser";

    static void save(Bundle x) {
        ParcelFileDescriptor in = x == null ? null : x.getParcelable("fd", ParcelFileDescriptor.class);
        Messenger to = x == null ? null : x.getParcelable("messenger", Messenger.class);
        if (in == null || to == null) throw new IllegalArgumentException("save: fd and messenger");
        String name = String.valueOf(x.getString("name", "file")).replaceAll("[/\\x00-\\x1f]", "_");
        String title = x.getString("title", name);
        Thread t = new Thread(() -> {
            byte[] data;
            try (java.io.InputStream s = new ParcelFileDescriptor.AutoCloseInputStream(in)) { data = s.readAllBytes(); }
            catch (java.io.IOException e) { answer(to, 2); return; }
            Dbus b = null;
            try {
                Dbus bus = b = Dbus.session();
                Map<String, Object> o = new HashMap<>();
                o.put("current_name", name);
                Portal.request(bus, FILE_CHOOSER, "SaveFile", "ssa{sv}", new Object[] {"", title}, o, (r, m) -> {
                    int a = r == 0 ? write(m.get("uris"), data) : r == 1 ? 1 : 2;
                    D.log("broker: desktop save " + name + ": " + (a == 0 ? "saved" : a == 1 ? "cancelled" : "failed"));
                    answer(to, a);
                    bus.close();
                });
            } catch (Throwable e) {
                D.warn("broker: desktop save " + name + ": " + e);
                if (b != null) b.close();
                answer(to, 2);
            }
        }, "desktop-save");
        t.setDaemon(true);
        t.start();
    }

    /** the file of a portal's file:// uri as the broker reaches it; null: no such uri */
    static java.io.File local(Object u) {
        if (!(u instanceof String) || !((String) u).startsWith("file://")) return null;
        String path = android.net.Uri.parse((String) u).getPath();
        java.io.File f = new java.io.File(path);
        // the document portal's mount on the host is /run/flatpak/doc in a Flatpak (as ahl maps --file-forwarding's paths)
        java.util.regex.Matcher m = java.util.regex.Pattern.compile("/doc/([^/]+/[^/]+)$").matcher(path);
        if (f.getParentFile() != null && !f.getParentFile().exists() && m.find()) f = new java.io.File("/run/flatpak/doc/" + m.group(1));
        return f;
    }

    /** writes data to the first of the portal's uris: 0, or 2 if it cannot */
    private static int write(Object uris, byte[] data) {
        java.io.File f = local(uris instanceof List ? ((List<?>) uris).get(0) : uris instanceof Object[] ? ((Object[]) uris)[0] : null);
        if (f == null) return 2;
        try (java.io.FileOutputStream o = new java.io.FileOutputStream(f)) { o.write(data); return 0; }
        catch (java.io.IOException e) { D.warn("broker: desktop save: " + e); return 2; }
    }

    private static void answer(Messenger to, int what) {
        try { to.send(Message.obtain(null, what)); } catch (android.os.RemoteException e) { /* the starter is gone */ }
    }
}

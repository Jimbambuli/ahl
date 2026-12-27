package ahl;

import android.os.Bundle;
import android.os.ParcelFileDescriptor;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/** The desktop programs as targets of Android's choosers (AhlDesktopFiles' activities "Desktop application" and "E-mail (desktop)"): what they got from an app goes to the desktop's portals. */
final class DesktopOpen {
    static final String OPEN_URI = "org.freedesktop.portal.OpenURI", EMAIL = "org.freedesktop.portal.Email";
    private static final File BASE = new File("/data/system/desktop-open");
    private static final long KEEP_MS = 86400000L, FREE = 1L << 30;   // free space a copy leaves on the disk

    static void request(String what, Bundle x, int uid) {
        if (x == null) throw new IllegalArgumentException("desktop " + what + ": nothing given");
        List<ParcelFileDescriptor> fds = new ArrayList<>();
        ParcelFileDescriptor one = x.getParcelable("fd", ParcelFileDescriptor.class);
        if (one != null) fds.add(one);
        ArrayList<ParcelFileDescriptor> more = x.getParcelableArrayList("fds", ParcelFileDescriptor.class);
        if (more != null) fds.addAll(more);
        switch (what) {
            case "link": {
                String u = x.getString("uri");
                android.net.Uri p = u == null ? null : android.net.Uri.parse(u);
                if (p == null || !("http".equals(p.getScheme()) || "https".equals(p.getScheme()))) { close(fds); throw new IllegalArgumentException("desktop link: not http or https"); }
                break;
            }
            case "file": if (one == null) { close(fds); throw new IllegalArgumentException("desktop file: no fd"); } break;
            case "mail": break;
            default: close(fds); throw new IllegalArgumentException("desktop: " + what + "?");
        }
        Thread t = new Thread(() -> {
            try {
                switch (what) {
                    case "link": link(x.getString("uri"), uid); break;
                    case "file": file(one, x.getString("name"), x.getString("type"), uid); break;
                    default: mail(x, more == null ? List.of() : more, x.getStringArrayList("names"), uid);
                }
            } catch (Throwable e) { D.warn("broker: desktop open " + what + " from uid " + uid + ": " + e); }
            finally { close(fds); }
        }, "desktop-open");
        t.setDaemon(true);
        t.start();
    }

    private static void close(List<ParcelFileDescriptor> l) { for (ParcelFileDescriptor f : l) try { f.close(); } catch (java.io.IOException e) { } }

    private static void portal(String itf, String method, String sig, Object[] args, Map<String, Object> o, String what) throws Dbus.Error {
        String token = DesktopTasks.activationToken();   // the program comes to the front, as the user asked for it
        if (token != null) o.put("activation_token", token);
        Dbus b = Dbus.session();
        try {
            Portal.request(b, itf, method, sig, args, o, (r, m) -> {
                D.log("broker: desktop open: " + what + (r == 0 ? " done" : r == 1 ? " cancelled" : " ended"));
                b.close();
            });
        } catch (Dbus.Error e) { b.close(); throw e; }
    }

    private static void link(String uri, int uid) throws Dbus.Error {
        D.log("broker: desktop open: OpenURI " + android.net.Uri.parse(uri).getScheme() + " link from uid " + uid);
        portal(OPEN_URI, "OpenURI", "ssa{sv}", new Object[] {"", uri}, new HashMap<>(), "link");
    }

    private static void file(ParcelFileDescriptor in, String name, String type, int uid) throws Exception {
        File f = copy(in, name, type);
        D.log("broker: desktop open: OpenFile " + f.getName() + " from uid " + uid);
        try (ParcelFileDescriptor p = ParcelFileDescriptor.open(f, ParcelFileDescriptor.MODE_READ_ONLY)) {
            Map<String, Object> o = new HashMap<>();
            o.put("ask", true);
            portal(OPEN_URI, "OpenFile", "sha{sv}", new Object[] {"", p.getFd()}, o, "file");
        }
    }

    private static void mail(Bundle x, List<ParcelFileDescriptor> in, List<String> names, int uid) throws Exception {
        Map<String, Object> o = new HashMap<>();
        for (String k : new String[] {"addresses", "cc", "bcc"}) { List<String> l = x.getStringArrayList(k); if (l != null && !l.isEmpty()) o.put(k, new ArrayList<>(l)); }
        for (String k : new String[] {"subject", "body"}) if (x.getString(k) != null) o.put(k, x.getString(k));
        List<ParcelFileDescriptor> files = new ArrayList<>();
        List<Integer> fds = new ArrayList<>();
        try {
            for (int i = 0; i < in.size(); i++) {
                ParcelFileDescriptor p = ParcelFileDescriptor.open(copy(in.get(i), names != null && i < names.size() ? names.get(i) : null, null), ParcelFileDescriptor.MODE_READ_ONLY);
                files.add(p); fds.add(p.getFd());
            }
            if (!fds.isEmpty()) o.put("attachment_fds", new Dbus.Var("ah", fds));
            D.log("broker: desktop open: ComposeEmail with " + fds.size() + " attachment(s) from uid " + uid);
            portal(EMAIL, "ComposeEmail", "sa{sv}", new Object[] {""}, o, "e-mail");
        } finally { close(files); }
    }

    /** The content of in as a file with its name (made safe; the type's extension if none) where the desktop can read it */
    private static File copy(ParcelFileDescriptor in, String name, String type) throws java.io.IOException {
        if (name == null || name.isEmpty()) name = "file";
        name = name.replaceAll("[/\\x00-\\x1f]", "_");
        if (name.startsWith(".")) name = "_" + name;
        if (name.indexOf('.') < 0 && type != null) {
            String ext = android.webkit.MimeTypeMap.getSingleton().getExtensionFromMimeType(type);
            if (ext != null) name += "." + ext;
        }
        BASE.mkdirs();
        clean();
        File dir = new File(BASE, Long.toString(System.nanoTime(), 36));
        if (!dir.mkdir()) throw new java.io.IOException("cannot make " + dir);
        File f = new File(dir, name);
        boolean done = false;
        try (FileInputStream is = new FileInputStream(in.getFileDescriptor()); FileOutputStream os = new FileOutputStream(f)) {
            byte[] b = new byte[1 << 16];
            long n = 0, max = BASE.getUsableSpace() / 2;
            for (int k; (k = is.read(b)) > 0; n += k) {
                if (n > max || n % (1 << 24) < b.length && BASE.getUsableSpace() < FREE) throw new java.io.IOException("no space for it: " + n + " bytes copied");
                os.write(b, 0, k);
            }
            done = true;
        } finally { if (!done) { f.delete(); dir.delete(); } }
        return f;
    }
    /** The copies older than a day go: at the world's start and with each new one */
    static void clean() {
        File[] old = BASE.listFiles();
        if (old != null) for (File d : old) if (System.currentTimeMillis() - d.lastModified() > KEEP_MS) {
            File[] l = d.listFiles(); if (l != null) for (File e : l) e.delete();
            d.delete();
        }
    }
}

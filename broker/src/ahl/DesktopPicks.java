package ahl;

import android.os.Bundle;
import android.os.FileUtils;
import android.os.Message;
import android.os.Messenger;
import android.os.ParcelFileDescriptor;
import android.provider.DocumentsContract.Document;
import java.io.File;
import java.io.FileNotFoundException;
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
 * Android's file picker is the desktop's file dialog (owner's decision of 21.12.2026, round R73): AhlDesktopFiles' picker
 * (the system's document manager, aosp/vendor/ahl/desktopfiles) asks for OPEN_DOCUMENT, GET_CONTENT, CREATE_DOCUMENT and
 * OPEN_DOCUMENT_TREE here (AppConfig "pick"), the broker asks the FileChooser portal (OpenFile, SaveFile, OpenFile with
 * directory) and keeps what the user picked as documents of AhlDesktopFiles' provider:
 *   pN        a picked file (open, save)
 *   tN:REL    a picked folder (tN:) and what is below it, REL its path in it
 * N stays the same for the same file or folder and over the world's restarts (/data/system/desktop-picks), so that a Uri
 * grant UriGrantsManagerService persisted (takePersistableUriPermission) names the same file. The path is the one the
 * broker reaches: natively the desktop's, in a Flatpak the document portal's (/run/flatpak/doc), which keeps it
 * (xdg-desktop-portal registers a picked file persistent) unless the Flatpak sees the file itself.
 * Who may use a document is the grant the picker made (ContentProvider's check in AhlDesktopFiles); here only that the
 * path stays below its pick.
 */
final class DesktopPicks {
    private static final Path TABLE = Paths.get("/data/system/desktop-picks");
    private static final List<String[]> PICKS = new ArrayList<>();   // index N: {kind "p" or "t", path}
    private static boolean loaded;

    /** pick {action open|tree|save, multiple, mimes, title, name, folder (a document's id), messenger}: the answer to the
     *  messenger: what 0 with "ids" (the documents picked), 1 the user cancelled, 2 failed */
    static void pick(Bundle x, int uid) {
        Messenger to = x == null ? null : x.getParcelable("messenger", Messenger.class);
        String action = x == null ? null : x.getString("action");
        if (to == null || !("open".equals(action) || "tree".equals(action) || "save".equals(action))) throw new IllegalArgumentException("pick: action and messenger");
        boolean save = action.equals("save"), tree = action.equals("tree");
        Map<String, Object> o = new HashMap<>();
        if (x.getBoolean("multiple") && !save && !tree) o.put("multiple", true);
        if (tree) o.put("directory", true);
        if (save) o.put("current_name", safeName(x.getString("name", "file")));
        List<String> mimes = x.getStringArrayList("mimes");
        if (!save && !tree && mimes != null && !mimes.isEmpty() && !mimes.contains("*/*")) {
            List<Object> f = new ArrayList<>();
            for (String m : mimes) f.add(new Object[] {1L, m});
            o.put("filters", new Dbus.Var("a(sa(us))", java.util.Collections.singletonList((Object) new Object[] {String.join(", ", mimes), f})));
        }
        File start = folder(x.getString("folder"));
        // a folder of the document portal with a "/": xdg-desktop-portal takes current_folder's last name off a document's
        // path (XDP_RESOLVE_DOCUMENT_TO_DIRECTORY, as for a file), which would be the folder's parent
        String sp = start == null ? null : start.getPath() + (start.getPath().startsWith("/run/flatpak/doc/") ? "/" : "");
        if (sp != null) o.put("current_folder", new Dbus.Var("ay", (sp + "\0").getBytes(StandardCharsets.UTF_8)));
        String title = x.getString("title", "");
        Thread t = new Thread(() -> {
            Dbus b = null;
            try {
                Dbus bus = b = Dbus.session();
                Portal.request(bus, DesktopSave.FILE_CHOOSER, save ? "SaveFile" : "OpenFile", "ssa{sv}", new Object[] {"", title}, o, (r, m) -> {
                    bus.close();
                    if (r != 0) { D.log("broker: desktop pick " + action + " for uid " + uid + ": " + (r == 1 ? "cancelled" : "ended")); answer(to, r == 1 ? 1 : 2, null); return; }
                    ArrayList<String> ids = new ArrayList<>();
                    for (Object u : uris(m.get("uris"))) {
                        File f = DesktopSave.local(u);
                        if (f == null) continue;
                        if (save) {   // the user chose to make it, or to replace it (the dialog asked): an empty file, as a new document
                            try { new java.io.FileOutputStream(f).close(); }
                            catch (IOException e) { D.warn("broker: desktop pick save: " + e); continue; }
                        }
                        ids.add((tree ? "t" : "p") + id(tree ? "t" : "p", f) + (tree ? ":" : ""));
                    }
                    D.log("broker: desktop pick " + action + " for uid " + uid + ": " + ids.size() + " of " + uris(m.get("uris")).size());
                    answer(to, ids.isEmpty() ? 2 : 0, ids);
                });
            } catch (Throwable e) {
                D.warn("broker: desktop pick " + action + " for uid " + uid + ": " + e);
                if (b != null) b.close();
                answer(to, 2, null);
            }
        }, "desktop-pick");
        t.setDaemon(true);
        t.start();
    }

    private static List<?> uris(Object u) { return u instanceof List ? (List<?>) u : u instanceof Object[] ? List.of((Object[]) u) : List.of(); }

    private static void answer(Messenger to, int what, ArrayList<String> ids) {
        Message m = Message.obtain(null, what);
        if (ids != null) { Bundle d = new Bundle(); d.putStringArrayList("ids", ids); m.setData(d); }
        try { to.send(m); } catch (android.os.RemoteException e) { /* the picker is gone */ }
    }

    /** a name the desktop takes for a file in a folder */
    private static String safeName(String n) {
        n = n.replaceAll("[/\\x00-\\x1f]", "_");
        return n.isEmpty() || n.equals(".") || n.equals("..") ? "file" : n;
    }

    /** the folder a document of this provider is in (a folder: itself), for the dialog's start; null: none */
    private static File folder(String id) {
        if (id == null) return null;
        try { File f = file(id); return f.isDirectory() ? f : f.getParentFile(); }
        catch (FileNotFoundException | IllegalArgumentException e) { return null; }
    }

    private static synchronized void load() {
        if (loaded) return;
        loaded = true;
        try {
            if (Files.exists(TABLE)) for (String l : Files.readAllLines(TABLE)) {
                String[] f = l.split(" ", 3);
                if (f.length == 3 && Integer.parseInt(f[0]) == PICKS.size()) PICKS.add(new String[] {f[1], android.net.Uri.decode(f[2])});
            }
        } catch (IOException | NumberFormatException e) { D.warn("broker: " + TABLE + ": " + e); }
    }

    /** the number of the pick of f (kind p or t), a new one if it was not picked before */
    private static synchronized int id(String kind, File f) throws IOException {
        load();
        String p = f.getPath();
        for (int i = 0; i < PICKS.size(); i++) if (PICKS.get(i)[0].equals(kind) && PICKS.get(i)[1].equals(p)) return i;
        Files.createDirectories(TABLE.getParent());
        Files.write(TABLE, (PICKS.size() + " " + kind + " " + android.net.Uri.encode(p, "/") + "\n").getBytes(StandardCharsets.UTF_8),
                java.nio.file.StandardOpenOption.CREATE, java.nio.file.StandardOpenOption.APPEND);
        PICKS.add(new String[] {kind, p});
        return PICKS.size() - 1;
    }

    static boolean ours(String id) { return id != null && (id.startsWith("p") || id.startsWith("t")); }

    /** the file of a document: pN, or tN:REL below its folder (no step out of it, by .. or a link) */
    static File file(String id) throws FileNotFoundException {
        load();
        boolean tree = id.startsWith("t");
        int colon = id.indexOf(':');
        String n = tree ? (colon < 0 ? "" : id.substring(1, colon)) : id.substring(1);
        String[] e;
        synchronized (DesktopPicks.class) {
            int i;
            try { i = Integer.parseInt(n); } catch (NumberFormatException x) { throw new FileNotFoundException(id); }
            if (i < 0 || i >= PICKS.size()) throw new FileNotFoundException(id);
            e = PICKS.get(i);
        }
        if (!e[0].equals(tree ? "t" : "p")) throw new FileNotFoundException(id);
        File base = new File(e[1]);
        if (!tree) return base;
        String rel = id.substring(colon + 1);
        if (rel.isEmpty()) return base;
        for (String s : rel.split("/", -1)) if (s.isEmpty() || s.equals(".") || s.equals("..")) throw new FileNotFoundException(id);
        File f = new File(base, rel);
        try {
            String b = base.getCanonicalPath(), c = f.getCanonicalPath();
            if (!c.startsWith(b.endsWith("/") ? b : b + "/")) throw new FileNotFoundException(id + ": outside its folder");
        } catch (IOException x) { throw new FileNotFoundException(id + ": " + x.getMessage()); }
        return f;
    }

    private static String child(String parent, String name) { return parent.endsWith(":") ? parent + name : parent + "/" + name; }

    /** a document's row: id, name, type, size, flags, last_modified */
    private static Bundle row(String id, File f) {
        Bundle r = new Bundle();
        boolean dir = f.isDirectory(), root = id.startsWith("p") || id.endsWith(":"), canWrite = f.canWrite(),
                inWritable = !root && f.getParentFile() != null && f.getParentFile().canWrite();
        int flags = 0;
        if (dir && canWrite) flags |= Document.FLAG_DIR_SUPPORTS_CREATE;
        if (!dir && canWrite) flags |= Document.FLAG_SUPPORTS_WRITE;
        if (inWritable) flags |= Document.FLAG_SUPPORTS_DELETE | Document.FLAG_SUPPORTS_RENAME;
        r.putString("id", id);
        r.putString("name", f.getName());
        r.putString("type", dir ? Document.MIME_TYPE_DIR : AppConfig.typeOf(f.getName()));
        r.putLong("size", dir ? 0 : f.length());
        r.putInt("flags", flags);
        r.putLong("modified", f.lastModified());
        return r;
    }

    /** AhlDesktopFiles' provider: document, open {mode}, children, create {type, name}, delete, rename {name} of id */
    static Bundle call(String method, String id, Bundle x) {
        try {
            File f = file(id);
            switch (method) {
                case "document":
                    if (!f.exists()) throw new FileNotFoundException(id);
                    return row(id, f);
                case "open": {
                    String mode = x == null ? "r" : x.getString("mode", "r");
                    if (f.isDirectory()) throw new FileNotFoundException(id + " is a folder");
                    Bundle r = new Bundle();
                    r.putParcelable("fd", ParcelFileDescriptor.open(f, ParcelFileDescriptor.parseMode(mode)));
                    return r;
                }
                case "children": {
                    File[] l = f.listFiles();
                    if (!id.startsWith("t") || l == null) throw new FileNotFoundException(id + " is no folder");
                    ArrayList<Bundle> rows = new ArrayList<>();
                    for (File c : l) rows.add(row(child(id, c.getName()), c));
                    Bundle r = new Bundle();
                    r.putParcelableArrayList("rows", rows);
                    return r;
                }
                case "create": {
                    if (!id.startsWith("t") || !f.isDirectory()) throw new IllegalArgumentException(id + " is no folder");
                    String type = x == null || x.getString("type") == null ? "application/octet-stream" : x.getString("type");
                    // as AOSP's FileSystemProvider: a valid, unique name, the type's extension where it has none
                    File c = FileUtils.buildUniqueFile(f, type, safeName(x == null ? "file" : x.getString("name", "file")));
                    boolean made = Document.MIME_TYPE_DIR.equals(type) ? c.mkdir() : c.createNewFile();
                    if (!made) throw new IllegalStateException("cannot make " + c.getName());
                    Bundle r = new Bundle();
                    r.putString("id", child(id, c.getName()));
                    return r;
                }
                case "delete":
                    if (!id.startsWith("t") || id.endsWith(":")) throw new UnsupportedOperationException("delete " + id + ": not below a picked folder");
                    if (f.isDirectory()) FileUtils.deleteContentsAndDir(f);
                    else if (!f.delete()) throw new IllegalStateException("cannot delete " + id);
                    return new Bundle();
                case "rename": {
                    if (!id.startsWith("t") || id.endsWith(":")) throw new UnsupportedOperationException("rename " + id + ": not below a picked folder");
                    File to = FileUtils.buildUniqueFile(f.getParentFile(), safeName(x == null ? "" : x.getString("name", "")));
                    if (!f.renameTo(to)) throw new IllegalStateException("cannot rename " + id);
                    Bundle r = new Bundle();
                    r.putString("id", id.substring(0, id.lastIndexOf(id.indexOf('/') < 0 ? ':' : '/') + 1) + to.getName());
                    return r;
                }
                default: throw new IllegalArgumentException(method + "?");
            }
        } catch (FileNotFoundException e) {
            return null;   // the provider: no such document
        } catch (IOException e) {
            throw new IllegalStateException(method + " " + id + ": " + e.getMessage());
        }
    }
}

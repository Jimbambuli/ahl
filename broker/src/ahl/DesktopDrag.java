package ahl;

import android.content.ClipData;
import android.content.ClipDescription;
import android.os.IBinder;
import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;
import android.system.StructPollfd;
import android.view.IWindow;
import android.view.View;
import com.android.server.LocalServices;
import com.android.server.wm.WindowManagerInternal;
import java.io.ByteArrayOutputStream;
import java.io.FileDescriptor;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;

/** Drag and drop between the desktop and the world (wl_data_device). WindowManager keeps Android's drags; the Wayland bridge is the desktop's side, on DesktopTasks' socket: it tells "drag enter|move|leave|drop" for desktop drags over a window, and "drag out" lets an app's drag leave its window. */
final class DesktopDrag {
    private DesktopDrag() {}

    private static final String[] TEXT = {"text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "TEXT", "STRING"};
    private static final String URIS = "text/uri-list";
    // the desktop's files as a document portal transfer (what a file manager offers a sandboxed program: its key; RetrieveFiles gives the paths)
    private static final String TRANSFER = "application/vnd.portal.filetransfer";
    private static final ExecutorService ONE = D.worker("desktop-drag");

    private static WindowManagerInternal wm;
    // the desktop's drag over the world (ONE): number, WindowManager's token, text type to read on the drop, URIs (read at start), whether a window takes it (told last)
    private static String inNo;
    private static IBinder inToken;
    private static String inText;
    private static List<String> inUris;
    private static boolean inAccepted;
    private static String[] inMimes;
    private static AppDrag inApp;   // the desktop's drag is an app's own one, back over the world

    /** an app's drag as it started it: over the world's windows it stays that app's, with its uid and what it grants */
    private static final class AppDrag {
        final ClipData data;
        final int uid, flags;
        AppDrag(ClipData data, int uid, int flags) { this.data = data; this.uid = uid; this.flags = flags; }
    }
    private static final int GRANTS = View.DRAG_FLAG_GLOBAL_URI_READ | View.DRAG_FLAG_GLOBAL_URI_WRITE
            | View.DRAG_FLAG_GLOBAL_PERSISTABLE_URI_PERMISSION | View.DRAG_FLAG_GLOBAL_PREFIX_URI_PERMISSION;

    static void start() {
        wm = LocalServices.getService(WindowManagerInternal.class);
        wm.registerDragDropControllerCallback(new WindowManagerInternal.IDragDropCallback() {
            @Override public void dragStarted(IWindow window, IBinder token, int flags, int uid, ClipData data,
                    android.view.SurfaceControl shadow, float thumbX, float thumbY) {
                ONE.execute(() -> appDrag(token, flags, uid, data, shadow, thumbX, thumbY));
            }
        });
        D.log("desktop drag: drags between the desktop and the world's windows (the Wayland bridge)");
    }

    static void line(String[] w) {
        if (wm == null || w.length < 2) return;
        try {
            switch (w[1]) {
                case "enter": if (w.length >= 5) { float x = Float.parseFloat(w[3]), y = Float.parseFloat(w[4]);
                    List<String> types = java.util.Arrays.asList(w).subList(5, w.length);
                    ONE.execute(() -> enter(w[2], x, y, types)); } break;
                case "move": if (w.length >= 5) { float x = Float.parseFloat(w[3]), y = Float.parseFloat(w[4]); ONE.execute(() -> move(w[2], x, y)); } break;
                case "drop": if (w.length >= 5) { float x = Float.parseFloat(w[3]), y = Float.parseFloat(w[4]); ONE.execute(() -> drop(w[2], x, y)); } break;
                case "leave": ONE.execute(() -> leave(w[2])); break;
                case "out": ONE.execute(DesktopDrag::out); break;
                case "gone": ONE.execute(DesktopDrag::gone); break;
                default: break;
            }
        } catch (NumberFormatException | ArrayIndexOutOfBoundsException e) {
            D.warn("desktop drag: " + String.join(" ", w) + ": " + e);
        }
    }


    private static void enter(String n, float x, float y, List<String> types) {
        end();
        if (types.contains("own")) {   // the bridge's word for an app's drag it carries; nothing is read from the desktop
            AppDrag a = outApp;
            if (a == null || !over(n, a.data.getDescription(), a.uid, a.flags & GRANTS, x, y)) {
                D.log("desktop drag: an app's drag " + n + " back over the world: not taken");
                DesktopTasks.dragLine("drag accept " + n + " 0", null);
                return;
            }
            inApp = a;
            D.log("desktop drag: an app's drag " + n + " (uid " + a.uid + ") back over the world at " + x + "," + y);
            move(n, x, y);
            return;
        }
        String text = null;
        for (String t : TEXT) if (types.contains(t)) { text = t; break; }
        List<String> uris = types.contains(TRANSFER) ? transfer(n) : null;
        if (uris == null && types.contains(URIS)) {
            String l = read(n, URIS);
            if (l != null) {
                uris = new ArrayList<>();
                for (String u : l.split("\r?\n")) if (!u.isEmpty() && !u.startsWith("#")) uris.add(u.trim());
                if (uris.isEmpty()) uris = null;
            }
        }
        List<String> mimes = new ArrayList<>();
        boolean files = false;
        if (uris != null) {
            for (String u : uris) {
                String m = u.startsWith("file:") ? AppConfig.typeOf(android.net.Uri.parse(u).getLastPathSegment() + "") : ClipDescription.MIMETYPE_TEXT_URILIST;
                files |= u.startsWith("file:");
                if (!mimes.contains(m)) mimes.add(m);
            }
            text = null;
        } else if (text != null) {
            mimes.add(ClipDescription.MIMETYPE_TEXT_PLAIN);
        }
        if (mimes.isEmpty()) {
            D.log("desktop drag: the desktop's drag " + n + " has no text, links or files (" + types.size() + " types): not taken");
            DesktopTasks.dragLine("drag accept " + n + " 0", null);
            return;
        }
        int uid = files ? AppConfig.desktopFilesUid(SystemServices.ctx.getPackageManager()) : android.os.Process.SYSTEM_UID;
        inMimes = mimes.toArray(new String[0]);
        if (!over(n, new ClipDescription("desktop", inMimes), uid, View.DRAG_FLAG_GLOBAL_URI_READ, x, y)) {
            D.log("desktop drag: the desktop's drag " + n + ": WindowManager has a drag in progress: not taken");
            DesktopTasks.dragLine("drag accept " + n + " 0", null);
            return;
        }
        inText = text; inUris = uris;
        D.log("desktop drag: the desktop's drag " + n + " over the world at " + x + "," + y + ": " + String.join(" ", mimes));
        move(n, x, y);
    }

    private static boolean over(String n, ClipDescription d, int uid, int flags, float x, float y) {
        IBinder token = wm.startExternalDrag(android.view.Display.DEFAULT_DISPLAY, d, uid, flags, x, y, consumed -> ONE.execute(() -> ended(n, consumed)));
        if (token == null) return false;
        inNo = n; inToken = token; inApp = null; inText = null; inUris = null; inAccepted = false;
        return true;
    }

    private static void move(String n, float x, float y) {
        if (!n.equals(inNo)) return;
        boolean a = wm.moveExternalDrag(inToken, x, y);
        if (a != inAccepted) {
            inAccepted = a;
            D.log("desktop drag: the desktop's drag " + n + " at " + x + "," + y + ": " + (a ? "over a window that takes drags" : "over none that takes drags"));
            DesktopTasks.dragLine("drag accept " + n + (a ? " 1" : " 0"), null);
        }
    }

    private static void leave(String n) {
        if (!n.equals(inNo)) return;
        D.log("desktop drag: the desktop's drag " + n + " left the world's windows");
        end();
    }

    /** The desktop's files dropped in the world, as documents: each has a descriptor (ONE) */
    private static final List<android.net.Uri> DROPPED = new ArrayList<>();

    /** Those no app may read are closed. An app takes a drop's grant while it handles the drop and has it until it gives it back or its activity is destroyed (UriGrantsManager) */
    private static void forgetDropped() {
        if (DROPPED.isEmpty()) return;
        java.util.Set<Integer> uids = new java.util.HashSet<>();
        for (android.content.pm.ApplicationInfo a : SystemServices.ctx.getPackageManager().getInstalledApplications(0)) uids.add(a.uid);
        int all = DROPPED.size();
        DROPPED.removeIf(u -> {
            for (int uid : uids)
                if (SystemServices.ctx.checkUriPermission(u, -1, uid, android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION) == android.content.pm.PackageManager.PERMISSION_GRANTED) return false;
            AppConfig.forgetDocument(u);
            return true;
        });
        D.log("desktop drag: of " + all + " files dropped before, apps may still read " + DROPPED.size() + ": the others are closed");
    }

    private static void drop(String n, float x, float y) {
        if (!n.equals(inNo)) { DesktopTasks.dragLine("drag done " + n + " 0", null); return; }
        if (inApp != null) {
            IBinder token = inToken;
            ClipData clip = inApp.data;
            inNo = null; inToken = null; inApp = null;
            D.log("desktop drag: an app's drag " + n + " dropped at " + x + "," + y + ": " + clip.getItemCount() + " items");
            wm.dropExternalDrag(token, clip, x, y);
            return;
        }
        forgetDropped();
        List<ClipData.Item> items = new ArrayList<>();
        if (inUris != null) {
            for (String u : inUris) {
                if (!u.startsWith("file:")) { items.add(new ClipData.Item(android.net.Uri.parse(u))); continue; }
                String path = android.net.Uri.parse(u).getPath();
                try {
                    android.os.ParcelFileDescriptor fd = AppConfig.desktopFile(path);
                    android.net.Uri doc = AppConfig.document(fd, new java.io.File(path).getName());
                    DROPPED.add(doc);
                    items.add(new ClipData.Item(doc));
                } catch (java.io.IOException | RuntimeException e) {
                    D.warn("desktop drag: the desktop's drag " + n + ": the file " + path + ": " + e);
                }
            }
        } else if (inText != null) {
            String t = read(n, inText);
            if (t != null) items.add(new ClipData.Item(t));
        }
        IBinder token = inToken;
        ClipDescription d = new ClipDescription("desktop", inMimes);
        inNo = null; inToken = null;
        if (items.isEmpty()) {
            D.log("desktop drag: the desktop's drag " + n + ": nothing read on the drop");
            wm.cancelExternalDrag(token);
            return;
        }
        ClipData clip = new ClipData(d, items.get(0));
        for (int i = 1; i < items.size(); i++) clip.addItem(items.get(i));
        D.log("desktop drag: the desktop's drag " + n + " dropped at " + x + "," + y + ": " + items.size() + " items");
        wm.dropExternalDrag(token, clip, x, y);
    }

    private static void ended(String n, boolean consumed) {
        if (n.equals(inNo)) { inNo = null; inToken = null; }
        D.log("desktop drag: the desktop's drag " + n + " ended: " + (consumed ? "consumed" : "not consumed"));
        DesktopTasks.dragLine("drag done " + n + (consumed ? " 1" : " 0"), null);
        if (!consumed) forgetDropped();
    }

    private static void end() {
        if (inToken != null) wm.cancelExternalDrag(inToken);
        inNo = null; inToken = null; inApp = null;
    }

    private static List<String> transfer(String n) {
        String key = read(n, TRANSFER);
        List<String> uris = key == null || key.trim().isEmpty() ? null : retrieve(key.trim(), "desktop drag: the desktop's drag " + n);
        if (uris != null) D.log("desktop drag: the desktop's drag " + n + ": " + uris.size() + " files of the document portal's transfer");
        return uris;
    }

    static List<String> retrieve(String key, String what) {
        try {
            Dbus b = Dbus.session();
            try {
                Object[] r = b.call("org.freedesktop.portal.Documents", "/org/freedesktop/portal/documents", "org.freedesktop.portal.FileTransfer",
                        "RetrieveFiles", "sa{sv}", key, new java.util.HashMap<String, Object>());
                List<String> uris = new ArrayList<>();
                Object v = r != null && r.length > 0 ? r[0] : null;
                List<Object> paths = new ArrayList<>();
                if (v instanceof Object[]) paths.addAll(java.util.Arrays.asList((Object[]) v));
                else if (v instanceof java.util.Collection) paths.addAll((java.util.Collection<?>) v);
                for (Object o : paths) uris.add(android.net.Uri.fromFile(new java.io.File(o.toString())).toString());
                return uris.isEmpty() ? null : uris;
            } finally { b.close(); }
        } catch (Dbus.Error | RuntimeException e) {
            D.warn(what + ": the document portal's transfer: " + e);
            return null;
        }
    }

    private static String read(String n, String type) {
        android.os.ParcelFileDescriptor[] p = null;
        try {
            p = android.os.ParcelFileDescriptor.createPipe();
            try { DesktopTasks.dragLine("drag receive " + n + " " + type, p[1].getFileDescriptor()); } finally { p[1].close(); }
            FileDescriptor in = p[0].getFileDescriptor();
            ByteArrayOutputStream b = new ByteArrayOutputStream();
            byte[] buf = new byte[16384];
            long end = android.os.SystemClock.uptimeMillis() + DesktopClipboard.WAIT_MS;
            for (;;) {
                StructPollfd f = new StructPollfd();
                f.fd = in;
                f.events = (short) OsConstants.POLLIN;
                long left = end - android.os.SystemClock.uptimeMillis();
                if (left <= 0 || Os.poll(new StructPollfd[] {f}, (int) left) == 0) {
                    D.warn("desktop drag: the desktop's drag " + n + " as " + type + ": not written in " + DesktopClipboard.WAIT_MS + " ms");
                    return null;
                }
                int k = Os.read(in, buf, 0, buf.length);
                if (k <= 0) break;
                b.write(buf, 0, k);
                if (b.size() > DesktopClipboard.MAX) {
                    D.log("desktop drag: the desktop's drag " + n + " as " + type + ": more than " + DesktopClipboard.MAX + " bytes, not taken");
                    return null;
                }
            }
            return b.size() == 0 ? null : b.toString(StandardCharsets.UTF_8);
        } catch (ErrnoException | java.io.IOException e) {
            D.warn("desktop drag: the desktop's drag " + n + " as " + type + ": " + e);
            return null;
        } finally {
            if (p != null) try { p[0].close(); } catch (java.io.IOException e) { }
        }
    }


    private static IBinder outToken;
    private static AppDrag outApp;   // the app's drag the bridge has, until "drag gone"

    private static Dbus outBus;

    /** an app's drag started (ONE): one that may leave its window goes to the bridge with its text, links and files and its shadow as the desktop's drag icon */
    private static void appDrag(IBinder token, int flags, int uid, ClipData data, android.view.SurfaceControl shadow, float thumbX, float thumbY) {
        outToken = null;
        gone();
        outShadow = null;
        if ((flags & View.DRAG_FLAG_GLOBAL) == 0) {
            D.log("desktop drag: an app's drag (uid " + uid + ") within its window: Android's");
            return;
        }
        if (data == null) return;
        boolean launcher = data.getDescription().hasMimeType(ClipDescription.MIMETYPE_APPLICATION_ACTIVITY);
        if (launcher && !AppConfig.starter(uid)) {
            D.log("desktop drag: an app's drag (uid " + uid + ") of an app to start: only AHL Settings' goes to the desktop");
            return;
        }
        StringBuilder text = new StringBuilder(), uris = new StringBuilder();
        List<android.os.ParcelFileDescriptor> fds = new ArrayList<>();
        int files = 0;
        final long end = android.os.SystemClock.uptimeMillis() + ProviderFiles.WAIT_MS;
        for (int i = 0; i < data.getItemCount(); i++) {
            ClipData.Item it = data.getItemAt(i);
            if (launcher) {   // as a launcher's drag of an app (AOSP's Session resolves its activity): the desktop gets a link to its menu entry
                String link = it.getActivityInfo() == null ? null : DesktopEntries.link(it.getActivityInfo().packageName);
                if (link != null) uris.append(link).append("\r\n");
                continue;
            }
            android.net.Uri u = it.getUri();
            if (u != null && ("content".equals(u.getScheme()) || "file".equals(u.getScheme()))) {
                files++;
                android.os.ParcelFileDescriptor f = files <= ProviderFiles.MAX && (flags & View.DRAG_FLAG_GLOBAL_URI_READ) != 0 && "content".equals(u.getScheme())
                        ? ProviderFiles.by(end, u, "desktop drag: an app's drag (uid " + uid + ")", c -> open(c, u, uid)) : null;
                if (f != null) fds.add(f);
                continue;
            }
            if (u != null) uris.append(u).append("\r\n");
            CharSequence t = it.getText() != null ? it.getText() : u != null ? u.toString() : null;
            if (t == null && it.getHtmlText() != null) t = DesktopClipboard.plain(it.getHtmlText());
            if (t == null) continue;
            if (text.length() > 0) text.append('\n');
            text.append(t);
        }
        String key = null;
        int out = 0;
        if (!fds.isEmpty()) {
            List<String> docs = new ArrayList<>();
            Dbus[] keep = new Dbus[1];
            key = export(fds, docs, "desktop drag: an app's drag (uid " + uid + ")", keep);
            outBus = keep[0];
            out = key != null ? docs.size() : 0;
            for (String d : docs) { uris.append(d).append("\r\n"); if (text.length() > 0) text.append('\n'); text.append(d); }
        }
        for (android.os.ParcelFileDescriptor f : fds) try { f.close(); } catch (java.io.IOException e) { }
        if (text.length() == 0 && uris.length() == 0) {
            D.log("desktop drag: an app's drag (uid " + uid + ") has no text or links" + (files > 0 ? " (" + files + " files stay in the world)" : "") + ": not for the desktop");
            return;
        }
        byte[] t = text.toString().getBytes(StandardCharsets.UTF_8), u = uris.toString().getBytes(StandardCharsets.UTF_8);
        byte[] k = key != null ? key.getBytes(StandardCharsets.UTF_8) : new byte[0];
        FileDescriptor fd = null;
        try {
            fd = Os.memfd_create("ahl-drag", 1);
            for (int o = 0; o < t.length; ) o += Os.write(fd, t, o, t.length - o);
            for (int o = 0; o < u.length; ) o += Os.write(fd, u, o, u.length - o);
            for (int o = 0; o < k.length; ) o += Os.write(fd, k, o, k.length - o);
            outToken = token;
            outApp = new AppDrag(data, uid, flags);
            D.log("desktop drag: an app's drag (uid " + uid + ") may leave its window: " + t.length + " bytes of text, " + u.length + " of links"
                    + (out > 0 ? ", " + out + " files through the document portal" : "") + (files > out ? " (" + (files - out) + " files stay in the world)" : "")
                    + (shadow != null ? ", its shadow as it is when it leaves" : ", no shadow"));
            DesktopTasks.dragLine("drag start " + t.length + " " + u.length + " " + k.length, fd);
        } catch (ErrnoException | java.io.InterruptedIOException e) {
            D.warn("desktop drag: an app's drag: " + e);
        } finally {
            if (fd != null) try { Os.close(fd); } catch (ErrnoException e) { }
        }
        if (outToken == token) { outShadow = shadow; outThumbX = thumbX; outThumbY = thumbY; }
    }

    private static android.view.SurfaceControl outShadow;
    private static float outThumbX, outThumbY, outScale = 1;
    /** An app may make its shadow of any size: one with a longer side than this is made smaller (px; the bridge takes 4096) */
    private static final int MAX_SHADOW = 2048;

    private static void sendIcon(byte[] icon, int[] size, float thumbX, float thumbY) {
        FileDescriptor fd = null;
        try {
            fd = Os.memfd_create("ahl-drag-icon", 1);
            for (int o = 0; o < icon.length; ) o += Os.write(fd, icon, o, icon.length - o);
            int drawn = drawn(icon);
            D.log("desktop drag: an app's drag's shadow " + size[0] + "x" + size[1] + " touched at " + Math.round(thumbX) + "," + Math.round(thumbY)
                    + ", " + drawn + " pixels drawn: the desktop's drag icon");
            DesktopTasks.dragLine("drag icon " + size[0] + " " + size[1] + " " + Math.round(thumbX) + " " + Math.round(thumbY), fd);
        } catch (ErrnoException | java.io.InterruptedIOException e) {
            D.warn("desktop drag: an app's drag's shadow: " + e);
        } finally {
            if (fd != null) try { Os.close(fd); } catch (ErrnoException e) { }
        }
    }

    private static int drawn(byte[] icon) {
        int n = 0;
        for (int i = 3; i < icon.length; i += 4) if (icon[i] != 0) n++;
        return n;
    }

    /** the drag's shadow as the desktop's icon: premultiplied ARGB8888 (Wayland's: B, G, R, A bytes); null: none (no surface: accessibility drag, or SurfaceFlinger captured nothing) */
    private static byte[] shadow(android.view.SurfaceControl shadow, int[] size) {
        if (shadow == null || !shadow.isValid()) return null;
        try {
            // its buffer's size as the app made the surface (SurfaceFlinger captures no layer without bounds)
            if (shadow.getWidth() <= 0 || shadow.getHeight() <= 0) { D.log("desktop drag: an app's drag: its shadow has no size"); return null; }
            float scale = Math.min(1f, (float) MAX_SHADOW / Math.max(shadow.getWidth(), shadow.getHeight()));
            android.window.ScreenCaptureInternal.ScreenshotHardwareBuffer b = android.window.ScreenCaptureInternal.captureLayers(shadow,
                    new android.graphics.Rect(0, 0, shadow.getWidth(), shadow.getHeight()), scale);
            android.graphics.Bitmap hw = b == null ? null : b.asBitmap();
            if (hw == null) { D.log("desktop drag: an app's drag: its shadow was not captured"); return null; }
            android.graphics.Bitmap sw = hw.copy(android.graphics.Bitmap.Config.ARGB_8888, false);
            hw.recycle();
            b.getHardwareBuffer().close();
            int w = sw.getWidth(), h = sw.getHeight();
            int[] px = new int[w * h];
            sw.getPixels(px, 0, w, 0, 0, w, h);
            sw.recycle();
            byte[] out = new byte[w * h * 4];
            for (int i = 0; i < px.length; i++) {
                int c = px[i], a = c >>> 24;
                out[4 * i] = (byte) ((c & 0xff) * a / 255);
                out[4 * i + 1] = (byte) ((c >> 8 & 0xff) * a / 255);
                out[4 * i + 2] = (byte) ((c >> 16 & 0xff) * a / 255);
                out[4 * i + 3] = (byte) a;
            }
            size[0] = w; size[1] = h;
            outScale = scale;
            return out;
        } catch (RuntimeException e) {
            D.warn("desktop drag: an app's drag: its shadow: " + e);
            return null;
        }
    }

    /** an app's file granted with its drag, opened by the system as a drop's window opens it: a read grant to the system's package for as long as it opens it (DragAndDropPermissionsHandler's way); null: none, or no regular file */
    private static android.os.ParcelFileDescriptor open(android.content.ContentProviderClient c, android.net.Uri u, int uid) {
        com.android.server.uri.UriGrantsManagerInternal ugm = LocalServices.getService(com.android.server.uri.UriGrantsManagerInternal.class);
        IBinder owner = ugm.newUriPermissionOwner("desktop drag");
        int user = android.os.UserHandle.getUserId(uid), read = android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION;
        try {
            android.app.UriGrantsManager.getService().grantUriPermissionFromOwner(owner, uid, "android", u, read, user, android.os.UserHandle.USER_SYSTEM);
            android.os.ParcelFileDescriptor f = c.openFile(u, "r");
            if (f != null && OsConstants.S_ISREG(Os.fstat(f.getFileDescriptor()).st_mode)) return f;
            D.log("desktop drag: an app's drag (uid " + uid + "): " + u + " is no regular file: it stays in the world");
            if (f != null) f.close();
        } catch (java.io.IOException | ErrnoException | android.os.RemoteException | RuntimeException e) {
            D.warn("desktop drag: an app's drag (uid " + uid + "): " + u + ": " + e);
        } finally {
            ugm.revokeUriPermissionFromOwner(owner, u, read, user);
        }
        return null;
    }

    /** the files FDS as documents of the session's document portal (links in DOCS) and a FileTransfer of them (key; null: none taken). It lives as long as its connection, KEEP[0]. */
    static String export(List<android.os.ParcelFileDescriptor> fds, List<String> docs, String what, Dbus[] keep) {
        Dbus b = null;
        List<android.os.ParcelFileDescriptor> paths = new ArrayList<>();
        try {
            b = Dbus.session();
            final String P = "org.freedesktop.portal.Documents", O = "/org/freedesktop/portal/documents";
            String mount = mountPoint(b);
            List<Integer> ns = new ArrayList<>();
            for (android.os.ParcelFileDescriptor f : fds) {
                // the portal takes a file by an O_PATH descriptor (010000000, not in OsConstants) of a path it can check: the app's descriptor names the file as its sandbox does, where the world has links to the same files (StandIns.Installd); opened by that name here it is the place the portal sees
                String in = Os.readlink("/proc/self/fd/" + f.getFd());
                FileDescriptor p = Os.open(in, 010000000 | OsConstants.O_CLOEXEC, 0);
                android.os.ParcelFileDescriptor pp;
                try {
                    android.system.StructStat x = Os.fstat(f.getFileDescriptor()), y = Os.fstat(p);
                    if (x.st_dev != y.st_dev || x.st_ino != y.st_ino) {
                        D.log(what + ": " + in + " is not the file it gave: it stays in the world");
                        continue;
                    }
                    pp = android.os.ParcelFileDescriptor.dup(p);
                } finally { Os.close(p); }
                paths.add(pp);
                ns.add(pp.getFd());
                String id = (String) b.call(P, O, P, "Add", "hbb", pp.getFd(), true, false)[0];
                String name = in;
                if (mount != null) docs.add(android.net.Uri.fromFile(new java.io.File(mount + "/" + id + "/" + name.substring(name.lastIndexOf('/') + 1))).toString());
            }
            Map<String, Object> o = new java.util.HashMap<>();
            o.put("autostop", new Dbus.Var("b", false));
            String key = (String) b.call(P, O, "org.freedesktop.portal.FileTransfer", "StartTransfer", "a{sv}", o)[0];
            b.call(P, O, "org.freedesktop.portal.FileTransfer", "AddFiles", "saha{sv}", key, ns, new java.util.HashMap<String, Object>());
            if (ns.isEmpty()) return null;
            keep[0] = b; b = null;
            D.log(what + ": " + ns.size() + " files as documents of the document portal and its transfer");
            return key;
        } catch (Dbus.Error | ErrnoException | java.io.IOException | RuntimeException e) {
            D.warn(what + ": its files through the document portal: " + e);
            return null;
        } finally {
            if (b != null) b.close();
            for (android.os.ParcelFileDescriptor p : paths) try { p.close(); } catch (java.io.IOException e) { }
        }
    }

    static String mountPoint(Dbus b) throws Dbus.Error {
        Object m = b.call("org.freedesktop.portal.Documents", "/org/freedesktop/portal/documents", "org.freedesktop.portal.Documents", "GetMountPoint", "")[0];
        ByteArrayOutputStream o = new ByteArrayOutputStream();
        if (m instanceof byte[]) o.write((byte[]) m, 0, ((byte[]) m).length);
        else if (m instanceof java.util.List) for (Object x : (java.util.List<?>) m) o.write(((Number) x).intValue());
        else return null;
        String s = o.toString(StandardCharsets.UTF_8).replace("\0", "");
        return s.isEmpty() ? null : s;
    }

    private static void gone() {
        if (outBus != null) outBus.close();
        outBus = null;
        outApp = null;
    }

    /** the bridge carries the app's drag on as the desktop's: Android's ends without a drop, then the pointer's button goes */
    private static void out() {
        IBinder token = outToken;
        outToken = null;
        if (token != null) {
            int[] size = new int[2];
            byte[] icon = shadow(outShadow, size);
            // the app's buffer may not be in SurfaceFlinger yet (a busy machine): wait up to 1 s
            int waited = 0;
            for (; waited < 1000 && icon != null && drawn(icon) == 0; waited += 50) {
                android.os.SystemClock.sleep(50);
                icon = shadow(outShadow, size);
            }
            if (waited > 0) D.log("desktop drag: an app's drag's shadow: " + waited + " ms for its buffer");
            if (icon != null) sendIcon(icon, size, outThumbX * outScale, outThumbY * outScale);
        }
        outShadow = null;
        if (token != null) {
            try { wm.cancelDragAndDrop(token); D.log("desktop drag: an app's drag left its window: the desktop's now, Android's ended"); }
            catch (IllegalStateException e) { D.warn("desktop drag: an app's drag left its window, Android's had ended: " + e.getMessage()); }
        }
        DesktopTasks.dragLine("drag released", null);
    }
}

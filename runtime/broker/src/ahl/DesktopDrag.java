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
import java.util.concurrent.Executors;

/**
 * Drag and drop between the desktop and the world (AHL 8.3 §7: wl_data_device; owner's decision 17.12.2026, B). WindowManager
 * keeps Android's drags; the Wayland bridge (composer3) is the desktop's side, on the socket of the desktop's tasks
 * (DesktopTasks):
 *  - a drag of the desktop over a window of the world: the bridge tells "drag enter N X Y TYPES", "drag move N X Y" (display
 *    pixels), "drag leave N" and "drag drop N X Y". This class starts an external drag of WindowManager with the drag's types
 *    (WindowManagerInternal.startExternalDrag, frameworks-base-0036: no pointer of Android's moves, the windows that take
 *    drags get DRAG_STARTED, the drag's location, its drop and DRAG_ENDED as from an app's drag), answers "drag accept N 1|0"
 *    (a window that takes drags is under it: wl_data_offer.accept) and reads the data on the drop through pipes it gives the
 *    bridge ("drag receive N TYPE", wl_data_offer.receive): text, links and files (text/uri-list, or a FileTransfer of the
 *    document portal, as a file manager offers its files to a sandboxed program; a file of the desktop as a document of
 *    AhlDesktopFiles' provider, which the drop's window reads with its DragAndDropPermissions, as a drag of
 *    that provider's package). The end: "drag done N 1|0" (a window consumed the drop: wl_data_offer.finish);
 *  - an app's drag that may leave its window (View.DRAG_FLAG_GLOBAL; WindowManager tells its start, IDragDropCallback
 *    .dragStarted, frameworks-base-0036): its text and links go to the bridge in a memfd with "drag start T U K" (T bytes of
 *    text, U bytes of text/uri-list after it, then K bytes of a FileTransfer's key); its shadow, the drag's surface as
 *    SurfaceFlinger captures it when the drag leaves the window (as Android shows it then: the app's renderer draws it after
 *    the drag's start, a capture at the start can come before its buffer), with "drag icon W H X Y" and a memfd of W x H
 *    pixels touched at X Y: the desktop's drag icon. Its files (content URIs the app grants
 *    with View.DRAG_FLAG_GLOBAL_URI_READ, opened by the system as WMShell opens a drop's; regular files only) go out
 *    through the session's document portal: each a document (Documents.Add, not persistent) whose place in the portal's
 *    mount is a link of text/uri-list (a program of the desktop reads it there), all of them a FileTransfer (its key: a
 *    sandboxed program retrieves them); the transfer's connection lives until the bridge says the desktop's drag ended
 *    ("drag gone"). When the pointer leaves the app's window with the button held, the bridge
 *    carries the drag on as the desktop's (wl_data_device.start_drag, with the press's serial) and says "drag out": this
 *    class ends Android's drag without a drop (cancelDragAndDrop: the app hears DRAG_ENDED, not consumed); the bridge then
 *    lets the pointer's button go in Android ("drag released"). A drag of the app within its window stays Android's.
 * The desktop's drop takes a copy (wl_data_offer.set_actions copy, both ways: Android's drags have no move). A drag of the
 * desktop with types of no such kind is not taken. Sizes as the clipboard's (DesktopClipboard.MAX, WAIT_MS).
 */
final class DesktopDrag {
    private DesktopDrag() {}

    private static final String[] TEXT = {"text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "TEXT", "STRING"};
    private static final String URIS = "text/uri-list";
    // the desktop's files as a transfer of the document portal (what a file manager offers a sandboxed program: its key;
    // RetrieveFiles gives the files' paths in the document portal for this program)
    private static final String TRANSFER = "application/vnd.portal.filetransfer";
    private static final ExecutorService ONE = Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "desktop-drag"); t.setDaemon(true); return t; });

    private static WindowManagerInternal wm;
    // the desktop's drag over the world (ONE): its number, WindowManager's token, the text type to read on the drop, its
    // URIs (read at its start), whether a window that takes it is under it (told last)
    private static String inNo;
    private static IBinder inToken;
    private static String inText;
    private static List<String> inUris;
    private static boolean inAccepted;
    private static String[] inMimes;

    static void start() {
        wm = LocalServices.getService(WindowManagerInternal.class);
        wm.registerDragDropControllerCallback(new WindowManagerInternal.IDragDropCallback() {
            @Override public void dragStarted(IWindow window, IBinder token, int flags, int uid, ClipData data,
                    android.view.SurfaceControl shadow, float thumbX, float thumbY) {
                ONE.execute(() -> appDrag(token, flags, uid, data, shadow, thumbX, thumbY));   // (called under WindowManager's lock)
            }
        });
        D.log("desktop drag: drags between the desktop and the world's windows (the Wayland bridge)");
    }

    /** a line of the bridge (DesktopTasks' connection): "drag enter|move|leave|drop N ..." and "drag out" */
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

    // ---- the desktop's drag over the world

    /** the desktop's drag N comes over a window of the world at X Y: WindowManager's external drag of its types (ONE) */
    private static void enter(String n, float x, float y, List<String> types) {
        end();
        String text = null;
        for (String t : TEXT) if (types.contains(t)) { text = t; break; }
        List<String> uris = types.contains(TRANSFER) ? transfer(n) : null;   // (a file manager's paths: not ours to open in a sandbox)
        if (uris == null && types.contains(URIS)) {   // its URIs now: a file's type is its name's (the description is the drag's start's)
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
            text = null;   // (a file manager's text of the same paths)
        } else if (text != null) {
            mimes.add(ClipDescription.MIMETYPE_TEXT_PLAIN);
        }
        if (mimes.isEmpty()) {
            D.log("desktop drag: the desktop's drag " + n + " has no text, links or files (" + types.size() + " types): not taken");
            DesktopTasks.dragLine("drag accept " + n + " 0", null);
            return;
        }
        int uid = files ? AppConfig.desktopFilesUid(SystemServices.ctx.getPackageManager()) : android.os.Process.SYSTEM_UID;
        IBinder token = wm.startExternalDrag(android.view.Display.DEFAULT_DISPLAY, new ClipDescription("desktop", mimes.toArray(new String[0])),
                uid, x, y, consumed -> ONE.execute(() -> ended(n, consumed)));
        if (token == null) {
            D.log("desktop drag: the desktop's drag " + n + ": WindowManager has a drag in progress: not taken");
            DesktopTasks.dragLine("drag accept " + n + " 0", null);
            return;
        }
        inNo = n; inToken = token; inText = text; inUris = uris; inAccepted = false; inMimes = mimes.toArray(new String[0]);
        D.log("desktop drag: the desktop's drag " + n + " over the world at " + x + "," + y + ": " + String.join(" ", mimes));
        move(n, x, y);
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

    /** the drop: its data (text, links, files) to the window under it */
    private static void drop(String n, float x, float y) {
        if (!n.equals(inNo)) { DesktopTasks.dragLine("drag done " + n + " 0", null); return; }
        List<ClipData.Item> items = new ArrayList<>();
        if (inUris != null) {
            for (String u : inUris) {
                if (!u.startsWith("file:")) { items.add(new ClipData.Item(android.net.Uri.parse(u))); continue; }
                String path = android.net.Uri.parse(u).getPath();
                try {
                    android.os.ParcelFileDescriptor fd = android.os.ParcelFileDescriptor.open(new java.io.File(path), android.os.ParcelFileDescriptor.MODE_READ_ONLY);
                    items.add(new ClipData.Item(AppConfig.document(fd, new java.io.File(path).getName())));
                } catch (java.io.IOException | RuntimeException e) {
                    D.warn("desktop drag: the desktop's drag " + n + ": the file " + path + ": " + e);
                }
            }
        } else if (inText != null) {
            String t = read(n, inText);
            if (t != null) items.add(new ClipData.Item(t));
        }
        IBinder token = inToken;
        ClipDescription d = new ClipDescription("desktop", inMimes);   // (the start's)
        inNo = null; inToken = null;   // its end comes with ended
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

    /** WindowManager ended the external drag of the desktop's drag n: the desktop hears whether a window consumed the drop */
    private static void ended(String n, boolean consumed) {
        if (n.equals(inNo)) { inNo = null; inToken = null; }
        D.log("desktop drag: the desktop's drag " + n + " ended: " + (consumed ? "consumed" : "not consumed"));
        DesktopTasks.dragLine("drag done " + n + (consumed ? " 1" : " 0"), null);
    }

    /** ends the external drag there is (it left, or another comes) */
    private static void end() {
        if (inToken != null) wm.cancelExternalDrag(inToken);
        inNo = null; inToken = null;
    }

    /** the files of the desktop's drag N as file:// URIs of the document portal (its FileTransfer's key); null: none */
    private static List<String> transfer(String n) {
        String key = read(n, TRANSFER);
        List<String> uris = key == null || key.trim().isEmpty() ? null : retrieve(key.trim(), "desktop drag: the desktop's drag " + n);
        if (uris != null) D.log("desktop drag: the desktop's drag " + n + ": " + uris.size() + " files of the document portal's transfer");
        return uris;
    }

    /** the files of a FileTransfer of the document portal (its key) as file:// URIs, as this program sees them; null: none
     *  (logged with what) */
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
                // the portal names its documents by its mount on the host; the Flatpak's sandbox has the documents granted to it
                // at /run/flatpak/doc (and at its runtime directory's doc/, which is the host's only where that is /run/user/UID)
                String mount = Dbus.FLATPAK ? mountPoint(b) : null;
                for (Object o : paths) {
                    String f = o.toString();
                    if (mount != null && f.startsWith(mount + "/")) f = "/run/flatpak/doc" + f.substring(mount.length());
                    uris.add(android.net.Uri.fromFile(new java.io.File(f)).toString());
                }
                return uris.isEmpty() ? null : uris;
            } finally { b.close(); }
        } catch (Dbus.Error | RuntimeException e) {
            D.warn(what + ": the document portal's transfer: " + e);
            return null;
        }
    }

    /** the desktop's drag N in TYPE, through a pipe given to the bridge; null: none, too large, or not in time */
    private static String read(String n, String type) {
        android.os.ParcelFileDescriptor[] p = null;
        try {
            p = android.os.ParcelFileDescriptor.createPipe();   // (close-on-exec)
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

    // ---- an app's drag that leaves its window

    private static IBinder outToken;   // the app's drag the bridge may carry on (ONE)

    private static Dbus outBus;   // the FileTransfer of the app's drag's files lives as long as this connection (ONE)

    /** an app's drag started (ONE): one that may leave its window goes to the bridge with its text, links and files, and
     *  its shadow (the drag's surface, touched at thumbX thumbY) as the desktop's drag icon */
    private static void appDrag(IBinder token, int flags, int uid, ClipData data, android.view.SurfaceControl shadow, float thumbX, float thumbY) {
        outToken = null;
        gone();
        outShadow = null;
        if ((flags & View.DRAG_FLAG_GLOBAL) == 0) {
            D.log("desktop drag: an app's drag (uid " + uid + ") within its window: Android's");
            return;
        }
        if (data == null) return;
        StringBuilder text = new StringBuilder(), uris = new StringBuilder();
        List<android.os.ParcelFileDescriptor> fds = new ArrayList<>();
        int files = 0;
        for (int i = 0; i < data.getItemCount(); i++) {
            ClipData.Item it = data.getItemAt(i);
            android.net.Uri u = it.getUri();
            if (u != null && ("content".equals(u.getScheme()) || "file".equals(u.getScheme()))) {
                files++;
                android.os.ParcelFileDescriptor f = (flags & View.DRAG_FLAG_GLOBAL_URI_READ) != 0 && "content".equals(u.getScheme()) ? open(u, uid) : null;
                if (f != null) fds.add(f);
                continue;
            }
            if (u != null) uris.append(u).append("\r\n");
            CharSequence t = it.getText() != null ? it.getText() : u != null ? u.toString() : null;
            if (t == null && it.getHtmlText() != null) t = android.text.Html.fromHtml(it.getHtmlText(), android.text.Html.FROM_HTML_MODE_LEGACY);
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
            fd = Os.memfd_create("ahl-drag", 1);   // MFD_CLOEXEC
            for (int o = 0; o < t.length; ) o += Os.write(fd, t, o, t.length - o);
            for (int o = 0; o < u.length; ) o += Os.write(fd, u, o, u.length - o);
            for (int o = 0; o < k.length; ) o += Os.write(fd, k, o, k.length - o);
            outToken = token;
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

    // the shadow of the app's drag the bridge may carry on, WindowManager's surface of the drag (valid while it lasts; ONE)
    private static android.view.SurfaceControl outShadow;
    private static float outThumbX, outThumbY;   // ... touched there

    /** the shadow's pixels to the bridge in a memfd: the drag's icon, touched at thumbX thumbY */
    private static void sendIcon(byte[] icon, int[] size, float thumbX, float thumbY) {
        FileDescriptor fd = null;
        try {
            fd = Os.memfd_create("ahl-drag-icon", 1);   // MFD_CLOEXEC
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

    /** the drag's shadow as the desktop's icon: premultiplied ARGB8888 (Wayland's: B, G, R, A bytes), its size in size; null:
     *  none (no surface: a drag of accessibility, or SurfaceFlinger captured nothing) */
    private static byte[] shadow(android.view.SurfaceControl shadow, int[] size) {
        if (shadow == null || !shadow.isValid()) return null;
        try {
            // its buffer's size as the app made the surface (SurfaceFlinger captures no layer without bounds)
            if (shadow.getWidth() <= 0 || shadow.getHeight() <= 0) { D.log("desktop drag: an app's drag: its shadow has no size"); return null; }
            android.window.ScreenCaptureInternal.ScreenshotHardwareBuffer b = android.window.ScreenCaptureInternal.captureLayers(shadow,
                    new android.graphics.Rect(0, 0, shadow.getWidth(), shadow.getHeight()), 1f);
            android.graphics.Bitmap hw = b == null ? null : b.asBitmap();
            if (hw == null) { D.log("desktop drag: an app's drag: its shadow was not captured"); return null; }
            android.graphics.Bitmap sw = hw.copy(android.graphics.Bitmap.Config.ARGB_8888, false);
            hw.recycle();
            b.getHardwareBuffer().close();
            int w = sw.getWidth(), h = sw.getHeight();
            int[] px = new int[w * h];
            sw.getPixels(px, 0, w, 0, 0, w, h);   // (not premultiplied)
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
            return out;
        } catch (RuntimeException e) {
            D.warn("desktop drag: an app's drag: its shadow: " + e);
            return null;
        }
    }

    /** an app's file it grants with its drag (content URI), opened by the system for the desktop as a drop's window opens it:
     *  the drag's read grant to the system's package for as long as it opens it (DragAndDropPermissionsHandler's way: a
     *  permission owner of its own, grantUriPermissionFromOwner from the app's uid); null: none, or no regular file */
    static android.os.ParcelFileDescriptor open(android.net.Uri u, int uid) {
        com.android.server.uri.UriGrantsManagerInternal ugm = LocalServices.getService(com.android.server.uri.UriGrantsManagerInternal.class);
        IBinder owner = ugm.newUriPermissionOwner("desktop drag");
        int user = android.os.UserHandle.getUserId(uid), read = android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION;
        try {
            android.app.UriGrantsManager.getService().grantUriPermissionFromOwner(owner, uid, "android", u, read, user, android.os.UserHandle.USER_SYSTEM);
            android.os.ParcelFileDescriptor f = SystemServices.ctx.getContentResolver().openFileDescriptor(u, "r");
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

    /** the files FDS (an app's: WHAT, for the log) as documents of the session's document portal (their links in DOCS) and a
     *  FileTransfer of them (its key; null: the portal took none). The transfer lives as long as its connection, KEEP[0]. */
    static String export(List<android.os.ParcelFileDescriptor> fds, List<String> docs, String what, Dbus[] keep) {
        Dbus b = null;
        List<android.os.ParcelFileDescriptor> paths = new ArrayList<>();
        try {
            b = Dbus.session();
            final String P = "org.freedesktop.portal.Documents", O = "/org/freedesktop/portal/documents";
            String mount = mountPoint(b);
            List<Integer> ns = new ArrayList<>();
            for (android.os.ParcelFileDescriptor f : fds) {
                // the portal takes a file by an O_PATH descriptor (Linux: 010000000; not in OsConstants) of a path it can
                // check: the app's descriptor names the file as its sandbox does (/data/data/PKG/...), where the world has
                // links to the same files (StandIns.Installd); opened by that name here, it is the place the portal sees,
                // and it must be the very file the app gave (device and inode), else it stays in the world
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

    /** the document portal's mount on the host (GetMountPoint); null: not known */
    static String mountPoint(Dbus b) throws Dbus.Error {
        Object m = b.call("org.freedesktop.portal.Documents", "/org/freedesktop/portal/documents", "org.freedesktop.portal.Documents", "GetMountPoint", "")[0];
        ByteArrayOutputStream o = new ByteArrayOutputStream();
        if (m instanceof byte[]) o.write((byte[]) m, 0, ((byte[]) m).length);
        else if (m instanceof java.util.List) for (Object x : (java.util.List<?>) m) o.write(((Number) x).intValue());
        else return null;
        String s = o.toString(StandardCharsets.UTF_8).replace("\0", "");
        return s.isEmpty() ? null : s;
    }

    /** the desktop's drag made of an app's drag ended (ONE): its files' transfer with it */
    private static void gone() {
        if (outBus != null) outBus.close();
        outBus = null;
    }

    /** the bridge carries the app's drag on as the desktop's: Android's ends without a drop, then the pointer's button goes */
    private static void out() {
        IBinder token = outToken;
        outToken = null;
        if (token != null) {   // its shadow as Android shows it now, before Android's drag ends
            int[] size = new int[2];
            byte[] icon = shadow(outShadow, size);
            // the app's buffer of it may not be in SurfaceFlinger yet (a busy machine): up to 1 s for it
            int waited = 0;
            for (; waited < 1000 && icon != null && drawn(icon) == 0; waited += 50) {
                android.os.SystemClock.sleep(50);
                icon = shadow(outShadow, size);
            }
            if (waited > 0) D.log("desktop drag: an app's drag's shadow: " + waited + " ms for its buffer");
            if (icon != null) sendIcon(icon, size, outThumbX, outThumbY);
        }
        outShadow = null;
        if (token != null) {
            try { wm.cancelDragAndDrop(token); D.log("desktop drag: an app's drag left its window: the desktop's now, Android's ended"); }
            catch (IllegalStateException e) { D.warn("desktop drag: an app's drag left its window, Android's had ended: " + e.getMessage()); }
        }
        DesktopTasks.dragLine("drag released", null);
    }
}

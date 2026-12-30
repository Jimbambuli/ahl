package ahl;

import android.content.ClipData;
import android.content.ClipDescription;
import android.content.Context;
import android.content.IClipboard;
import android.content.IOnPrimaryClipChangedListener;
import android.os.PersistableBundle;
import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;
import android.system.StructPollfd;
import java.io.ByteArrayOutputStream;
import java.io.FileDescriptor;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.ExecutorService;

/** The desktop's clipboard (wl_data_device). ClipboardService is unchanged and the world's only clipboard; the desktop's selection is one more participant in its clip, not a second store. */
final class DesktopClipboard {
    private DesktopClipboard() {}

    static final String MARK = "io.github.jimbambuli.ahl.desktop";
    static final int MAX = 1 << 20;
    static final int MAX_IMAGE = 64 << 20;
    static final int WAIT_MS = 3000;
    private static final String PKG = "android";
    private static final String[] TEXT = {"text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "TEXT", "STRING"};
    private static final String[] IMAGES = {"image/png", "image/jpeg", "image/webp", "image/gif", "image/bmp"};
    /** An image's type as an app's provider tells it: one word the bridge can take (63 characters) */
    private static final java.util.regex.Pattern IMAGE = java.util.regex.Pattern.compile("image/[A-Za-z0-9.+_-]{1,57}");
    private static final String URIS = "text/uri-list", TRANSFER = "application/vnd.portal.filetransfer";

    private static IClipboard clipboard;
    private static final ExecutorService ONE = D.worker("desktop-clipboard");
    /** changed() is waiting to run: it takes the clip there is then */
    private static final java.util.concurrent.atomic.AtomicBoolean CHANGED = new java.util.concurrent.atomic.AtomicBoolean();
    // the desktop's selection taken last: the bridge tells it at each focus of a world window, the same one again is not taken again (a newer app clip stays) until the desktop has a new one
    private static String inKey;
    private static final java.util.List<android.net.Uri> inDocs = new java.util.ArrayList<>();
    private static ClipData out;
    private static Dbus outBus;

    /** characters of HTML that Html.fromHtml is given: its time grows with the square of the tags */
    private static final int MAX_HTML = 64 << 10;

    /** The text of html; of a large one, or one Android's parser fails on, without its tags only */
    static CharSequence plain(String html) {
        if (html.length() <= MAX_HTML) try { return android.text.Html.fromHtml(html, android.text.Html.FROM_HTML_MODE_LEGACY); }
        catch (RuntimeException | StackOverflowError e) { D.warn("desktop clipboard: HTML not understood: " + e); }
        StringBuilder b = new StringBuilder();
        boolean tag = false;
        for (int i = 0; i < html.length(); i++) {
            char c = html.charAt(i);
            if (c == '<') tag = true;
            if (!tag) b.append(c);
            if (c == '>') tag = false;
        }
        return b;
    }

    static void start(Context ctx) throws android.os.RemoteException {
        clipboard = IClipboard.Stub.asInterface(android.os.ServiceManager.getService(Context.CLIPBOARD_SERVICE));
        clipboard.addPrimaryClipChangedListener(new IOnPrimaryClipChangedListener.Stub() {
            @Override public void dispatchPrimaryClipChanged() { if (!CHANGED.getAndSet(true)) ONE.execute(DesktopClipboard::changed); }
        }, PKG, null, 0, Context.DEVICE_ID_DEFAULT);
        D.log("desktop clipboard: ClipboardService's clip and the desktop's selection (the Wayland bridge)");
    }

    /** a line of the bridge: "clip offer N TYPES"; "clip lost": a desktop program replaced the world's clip as selection, which is new also with the same text */
    static void line(String[] w) {
        if (clipboard == null || w.length < 2) return;
        if (w[1].equals("lost")) { ONE.execute(() -> { inKey = null; }); return; }
        if (w.length < 4 || !w[1].equals("offer")) return;
        java.util.List<String> types = new java.util.ArrayList<>(java.util.Arrays.asList(w).subList(3, w.length));
        final String n = w[2];
        ONE.execute(() -> take(n, types));
    }

    private static String first(String[] want, java.util.List<String> types) {
        for (String t : want) if (types.contains(t)) return t;
        return null;
    }

    private static void take(String n, java.util.List<String> types) {
        java.util.List<String> uris = null;
        if (types.contains(TRANSFER)) {
            byte[] k = read(n, TRANSFER, MAX);
            if (k != null && !new String(k, StandardCharsets.UTF_8).trim().isEmpty())
                uris = DesktopDrag.retrieve(new String(k, StandardCharsets.UTF_8).trim(), "desktop clipboard: the desktop's selection " + n);
        }
        if (uris == null && types.contains(URIS)) {
            byte[] l = read(n, URIS, MAX);
            if (l != null) {
                uris = new java.util.ArrayList<>();
                for (String u : new String(l, StandardCharsets.UTF_8).split("\r?\n")) if (!u.trim().isEmpty() && !u.startsWith("#")) uris.add(u.trim());
                if (uris.isEmpty()) uris = null;
            }
        }
        String text = null, html = null, imageType = null;
        byte[] image = null;
        if (uris == null) {
            String textType = first(TEXT, types);
            text = textType != null ? string(read(n, textType, MAX)) : null;
            html = types.contains("text/html") ? string(read(n, "text/html", MAX)) : null;
            if (text == null && html != null) text = plain(html).toString();
            imageType = first(IMAGES, types);
            image = imageType != null ? read(n, imageType, MAX_IMAGE) : null;
        }
        if (text == null && uris == null && image == null) return;
        String key = text + "\0" + html + "\0" + uris + "\0" + (image == null ? "" : imageType + " " + java.util.Arrays.hashCode(image) + " " + image.length);
        if (key.equals(inKey)) {
            D.log("desktop clipboard: the desktop's selection " + n + " was taken before: the clip stays");
            return;
        }
        java.util.List<String> mimes = new java.util.ArrayList<>();
        java.util.List<ClipData.Item> items = new java.util.ArrayList<>();
        java.util.List<android.net.Uri> docs = new java.util.ArrayList<>();
        if (uris != null) {
            for (String u : uris) {
                String m = ClipDescription.MIMETYPE_TEXT_URILIST;
                android.net.Uri uri = android.net.Uri.parse(u);
                if (u.startsWith("file:")) {
                    try {
                        java.io.File f = new java.io.File(uri.getPath());
                        uri = AppConfig.document(AppConfig.desktopFile(f.getPath()), f.getName());
                        m = AppConfig.typeOf(f.getName());
                        docs.add(uri);
                    } catch (java.io.IOException | RuntimeException e) {
                        D.warn("desktop clipboard: the desktop's selection " + n + ": the file " + uri.getPath() + ": " + e);
                        continue;
                    }
                }
                if (!mimes.contains(m)) mimes.add(m);
                items.add(new ClipData.Item(uri));
            }
        } else {
            android.net.Uri doc = null;
            if (image != null) doc = imageDocument(n, image, imageType);
            if (doc != null) docs.add(doc);
            if (text != null) { mimes.add(ClipDescription.MIMETYPE_TEXT_PLAIN); if (html != null) mimes.add(ClipDescription.MIMETYPE_TEXT_HTML); }
            if (doc != null) mimes.add(imageType);
            if (text != null || doc != null) items.add(new ClipData.Item(text, html, null, doc));
        }
        if (items.isEmpty()) return;
        ClipDescription d = new ClipDescription("desktop", mimes.toArray(new String[0]));
        PersistableBundle x = new PersistableBundle();
        x.putBoolean(MARK, true);
        d.setExtras(x);
        ClipData clip = new ClipData(d, items.get(0));
        for (int i = 1; i < items.size(); i++) clip.addItem(items.get(i));
        try {
            if (docs.isEmpty()) clipboard.setPrimaryClip(clip, PKG, null, 0, Context.DEVICE_ID_DEFAULT);
            else {
                android.os.Bundle b = new android.os.Bundle();
                b.putParcelable("clip", clip);
                SystemServices.ctx.getContentResolver().call(AppConfig.DOCUMENTS, "clip", null, b);
            }
            inKey = key;
            for (android.net.Uri u : inDocs) AppConfig.forgetDocument(u);
            inDocs.clear();
            inDocs.addAll(docs);
            D.log("desktop clipboard: the desktop's selection " + n + " is the clip: " + (text != null ? text.length() : 0) + " chars of text"
                    + (html != null ? " and HTML" : "") + (uris != null ? ", " + items.size() + " links or files" : "")
                    + (image != null && !docs.isEmpty() ? ", an image " + imageType + " of " + image.length + " bytes" : "")
                    + (docs.isEmpty() ? "" : " (" + docs.size() + " documents of " + AppConfig.DESKTOP_FILES + ")"));
        } catch (android.os.RemoteException | RuntimeException e) {
            D.warn("desktop clipboard: the desktop's selection " + n + ": " + e);
            for (android.net.Uri u : docs) AppConfig.forgetDocument(u);
        }
    }

    private static android.net.Uri imageDocument(String n, byte[] image, String type) {
        FileDescriptor fd = null;
        try {
            fd = Os.memfd_create("ahl-clip-image", 1);
            for (int o = 0; o < image.length; ) o += Os.write(fd, image, o, image.length - o);
            String ext = android.webkit.MimeTypeMap.getSingleton().getExtensionFromMimeType(type);
            return AppConfig.document(android.os.ParcelFileDescriptor.dup(fd), "clipboard." + (ext != null ? ext : "png"));
        } catch (ErrnoException | java.io.IOException e) {
            D.warn("desktop clipboard: the desktop's selection " + n + " as " + type + ": " + e);
            return null;
        } finally {
            if (fd != null) try { Os.close(fd); } catch (ErrnoException e) { }
        }
    }

    private static String string(byte[] b) { return b == null ? null : new String(b, StandardCharsets.UTF_8); }

    private static byte[] read(String n, String type, int max) {
        android.os.ParcelFileDescriptor[] p = null;
        try {
            p = android.os.ParcelFileDescriptor.createPipe();
            try { DesktopTasks.clip("clip receive " + n + " " + type, p[1].getFileDescriptor()); } finally { p[1].close(); }
            FileDescriptor in = p[0].getFileDescriptor();
            ByteArrayOutputStream b = new ByteArrayOutputStream();
            byte[] buf = new byte[65536];
            long end = android.os.SystemClock.uptimeMillis() + WAIT_MS;
            for (;;) {
                StructPollfd f = new StructPollfd();
                f.fd = in;
                f.events = (short) OsConstants.POLLIN;
                long left = end - android.os.SystemClock.uptimeMillis();
                if (left <= 0 || Os.poll(new StructPollfd[] {f}, (int) left) == 0) {
                    D.warn("desktop clipboard: the desktop's selection " + n + " as " + type + ": not written in " + WAIT_MS + " ms");
                    return null;
                }
                int k = Os.read(in, buf, 0, buf.length);
                if (k <= 0) break;
                b.write(buf, 0, k);
                if (b.size() > max) {
                    D.log("desktop clipboard: the desktop's selection " + n + " as " + type + ": more than " + max + " bytes, not taken");
                    return null;
                }
            }
            return b.size() == 0 ? null : b.toByteArray();
        } catch (ErrnoException | java.io.IOException e) {
            D.warn("desktop clipboard: the desktop's selection " + n + " as " + type + ": " + e);
            return null;
        } finally {
            if (p != null) try { p[0].close(); } catch (java.io.IOException e) { }
        }
    }

    /** A file of the clip: open if it is a regular one, and its bytes if it is an image */
    private static final class ClipFile implements AutoCloseable {
        android.os.ParcelFileDescriptor file;
        byte[] image;
        String imageType;
        @Override public void close() throws java.io.IOException { if (file != null) file.close(); }
    }

    private static ClipFile open(android.content.ContentProviderClient c, android.net.Uri u, boolean wantsImage) throws Exception {
        ClipFile r = new ClipFile();
        android.os.ParcelFileDescriptor f = c.openFile(u, "r");
        if (f == null) return r;
        try {
            String type = wantsImage ? c.getType(u) : null;
            if (type != null && IMAGE.matcher(type).matches()) {
                r.image = readAll(f, MAX_IMAGE);
                if (r.image != null) r.imageType = type;
            }
            if (OsConstants.S_ISREG(Os.fstat(f.getFileDescriptor()).st_mode)) { r.file = f; f = null; }
        } finally { if (f != null) f.close(); }
        return r;
    }

    private static void changed() {
        CHANGED.set(false);
        ClipData clip;
        try { clip = clipboard.getPrimaryClip(PKG, null, 0, Context.DEVICE_ID_DEFAULT); }
        catch (android.os.RemoteException | RuntimeException e) { D.warn("desktop clipboard: the clip: " + e); return; }
        if (clip == null) {
            // cleared by an app, or by ClipboardService an hour after its last use: the desktop's copy of it goes too
            D.log("desktop clipboard: the clip was cleared: a selection the desktop has of it goes");
            out = null;
            DesktopTasks.clip("clip clear", null);
            return;
        }
        if (clip == out) return;
        out = clip;
        PersistableBundle x = clip.getDescription().getExtras();
        if (x != null && x.getBoolean(MARK)) return;
        if (outBus != null) { outBus.close(); outBus = null; }
        final boolean secret = x != null && x.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE);
        StringBuilder text = new StringBuilder();
        String html = null, imageType = null;
        byte[] image = null;
        java.util.List<android.os.ParcelFileDescriptor> fds = new java.util.ArrayList<>();
        int files = 0;
        final long end = android.os.SystemClock.uptimeMillis() + ProviderFiles.WAIT_MS;
        for (int i = 0; i < clip.getItemCount(); i++) {
            ClipData.Item it = clip.getItemAt(i);
            android.net.Uri u = it.getUri();
            if (u != null && "content".equals(u.getScheme())) {
                final boolean wantsImage = image == null;
                ClipFile f = ++files > ProviderFiles.MAX ? null : ProviderFiles.by(end, u, "desktop clipboard: the clip", c -> open(c, u, wantsImage));
                if (f != null && f.image != null) { image = f.image; imageType = f.imageType; }
                if (f != null && f.file != null) fds.add(f.file);
            }
            CharSequence t = it.getText();
            if (t == null && it.getHtmlText() != null) t = plain(it.getHtmlText());
            if (t == null && u != null && !"content".equals(u.getScheme())) t = u.toString();
            if (t == null) continue;
            if (text.length() > 0) text.append('\n');
            text.append(t);
            if (clip.getItemCount() == 1) html = it.getHtmlText();
        }
        StringBuilder uris = new StringBuilder();
        String key = null;
        int exported = 0;
        if (!fds.isEmpty()) {
            java.util.List<String> docs = new java.util.ArrayList<>();
            Dbus[] keep = new Dbus[1];
            key = DesktopDrag.export(fds, docs, "desktop clipboard: the clip", keep);
            outBus = keep[0];
            if (key != null) exported = docs.size();
            if (key != null) for (String d : docs) { uris.append(d).append("\r\n"); if (text.length() > 0) text.append('\n'); text.append(d); }
        }
        for (android.os.ParcelFileDescriptor f : fds) try { f.close(); } catch (java.io.IOException e) { }
        if (text.length() == 0 && image == null) {
            D.log("desktop clipboard: the clip has no text (" + clip.getDescription().getMimeTypeCount() + " types, "
                    + clip.getItemCount() + " items" + (files > 0 ? ", " + files + " files stay in the world" : "") + "): not offered to the desktop");
            DesktopTasks.clip("clip clear", null);   // (what the desktop has is of the clip before)
            return;
        }
        if (html == null && text.length() > 0) html = android.text.Html.escapeHtml(text);
        byte[] t = text.toString().getBytes(StandardCharsets.UTF_8), h = html == null ? new byte[0] : html.getBytes(StandardCharsets.UTF_8),
               ul = uris.toString().getBytes(StandardCharsets.UTF_8), k = key == null ? new byte[0] : key.getBytes(StandardCharsets.UTF_8),
               im = image == null ? new byte[0] : image;
        FileDescriptor fd = null;
        try {
            fd = Os.memfd_create("ahl-clip", 1);
            for (byte[] part : new byte[][] {t, h, ul, k, im}) for (int o = 0; o < part.length; ) o += Os.write(fd, part, o, part.length - o);
            D.log("desktop clipboard: the clip to the desktop: " + t.length + " bytes of text" + (h.length > 0 ? ", " + h.length + " of HTML" : "")
                    + (exported > 0 ? ", " + exported + " files through the document portal" : "")
                    + (im.length > 0 ? ", an image " + imageType + " of " + im.length + " bytes" : "")
                    + (files > exported ? " (" + (files - exported) + " files stay in the world)" : "") + (secret ? ", sensitive" : ""));
            DesktopTasks.clip("clip set " + t.length + " " + h.length + " " + ul.length + " " + k.length + " " + im.length
                    + (secret ? " 1" : " 0") + (im.length > 0 ? " " + imageType : ""), fd);
        } catch (ErrnoException | java.io.InterruptedIOException e) {
            D.warn("desktop clipboard: the clip to the desktop: " + e);
        } finally {
            if (fd != null) try { Os.close(fd); } catch (ErrnoException e) { }
        }
    }

    private static byte[] readAll(android.os.ParcelFileDescriptor f, int max) throws java.io.IOException {
        java.io.FileInputStream in = new java.io.FileInputStream(f.getFileDescriptor());
        ByteArrayOutputStream b = new ByteArrayOutputStream();
        byte[] buf = new byte[65536];
        for (int k; (k = in.read(buf)) > 0; ) { b.write(buf, 0, k); if (b.size() > max) return null; }
        return b.toByteArray();
    }
}

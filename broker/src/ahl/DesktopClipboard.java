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
import java.util.concurrent.Executors;

/**
 * The desktop's clipboard (AHL draft 7.3 §9, AHL 8.3 §7: wl_data_device). ClipboardService is unchanged and the world's only
 * clipboard; the desktop's selection is one more participant in its clip, not a second store. This class is a client of
 * ClipboardService through its own interface, as SystemUI's ClipboardListener is (addPrimaryClipChangedListener, the system's
 * READ_CLIPBOARD_IN_BACKGROUND), and sets the desktop's text as a clip of the system (setPrimaryClip, uid 1000, as AOSP's
 * EmulatorClipboardMonitor does). The Wayland bridge (composer3) is the desktop's side, on the socket of the desktop's tasks
 * (DesktopTasks):
 *  - the desktop's selection comes to the bridge only while a window of the world has the keyboard (wl_data_device.selection),
 *    which matches AOSP's rule that only the focused app reads the clip: "clip offer N TYPES" (text, HTML, text/uri-list, the
 *    document portal's FileTransfer, images); this class reads what it takes through pipes it gives the bridge ("clip receive
 *    N TYPE", wl_data_offer.receive) and sets it as the clip, marked as the desktop's (an extra of its description, MARK) so
 *    that it does not go back. Files (a FileTransfer, as a file manager offers its files to a sandboxed program, else
 *    text/uri-list's file:// URIs) and an image (image/png first) become documents of AhlDesktopFiles' provider; a clip with
 *    them is set by that provider's package (its call "clip"), as the owner of the documents, whose grant ClipboardService
 *    gives the app that reads the clip (the system's uid may issue none: UriGrantsManagerService). Links (other URIs) are
 *    URIs of the clip; files go before text (a file manager's text is the same paths), an image comes with the text there is;
 *  - an app's clip (any clip without the mark) goes to the desktop: its text (the items' text, an HTML item's text, joined by
 *    newlines as TextView pastes them) and HTML (one item's own, else the text escaped); its content URIs, which the system
 *    package reads with ClipboardService's grant: regular files as documents of the session's document portal (their places
 *    in its mount as text/uri-list and in the text, all of them a FileTransfer, alive until the next clip), the first image
 *    also as itself (its type); all in a memfd with "clip set T H U K I TYPE". The bridge makes it the desktop's selection
 *    when a window of the world has the keyboard (Wayland's rule; else the clip stays in the world). The desktop's selection
 *    the broker took last is not taken again at the next focus (an app's newer clip stays), until the bridge says that a
 *    program of the desktop made a new one ("clip lost").
 * A clip of an Intent is not offered to the desktop. A text or HTML of the desktop larger than MAX bytes is not taken (a clip
 * goes through a binder transaction), an image larger than MAX_IMAGE neither. Who may read the clip in the world is
 * ClipboardService's decision (the focused app; its notice "APP pasted from your clipboard" for a clip of another uid, as on
 * a device).
 */
final class DesktopClipboard {
    private DesktopClipboard() {}

    static final String MARK = "io.github.jimbambuli.ahl.desktop";   // the extra of a clip that came from the desktop
    static final int MAX = 1 << 20;            // bytes of a text type of the desktop's selection
    static final int MAX_IMAGE = 64 << 20;     // bytes of an image (a document: no binder transaction)
    static final int WAIT_MS = 3000;           // for the desktop's program to write its selection
    private static final String PKG = "android";
    private static final String[] TEXT = {"text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "TEXT", "STRING"};
    private static final String[] IMAGES = {"image/png", "image/jpeg", "image/webp", "image/gif", "image/bmp"};
    private static final String URIS = "text/uri-list", TRANSFER = "application/vnd.portal.filetransfer";

    private static IClipboard clipboard;
    private static final ExecutorService ONE = Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "desktop-clipboard"); t.setDaemon(true); return t; });
    // the desktop's selection taken last (its text, HTML, URIs and image): the bridge tells the selection at each focus of a
    // window of the world, the same one again is not taken again (a newer clip of an app stays), until the desktop has a new one
    private static String inKey;
    private static final java.util.List<android.net.Uri> inDocs = new java.util.ArrayList<>();   // its documents (ONE)
    private static ClipData out;   // the clip handed to the desktop last (ClipboardService tells a clip again once classified)
    private static Dbus outBus;    // the FileTransfer of its files lives as long as this connection (ONE)

    static void start(Context ctx) throws android.os.RemoteException {
        clipboard = IClipboard.Stub.asInterface(android.os.ServiceManager.getService(Context.CLIPBOARD_SERVICE));
        clipboard.addPrimaryClipChangedListener(new IOnPrimaryClipChangedListener.Stub() {
            @Override public void dispatchPrimaryClipChanged() { ONE.execute(DesktopClipboard::changed); }
        }, PKG, null, 0, Context.DEVICE_ID_DEFAULT);
        D.log("desktop clipboard: ClipboardService's clip and the desktop's selection (the Wayland bridge)");
    }

    /** a line of the bridge (DesktopTasks' connection): "clip offer N TYPES"; "clip lost", a program of the desktop replaced
     *  the world's clip as the desktop's selection: its selection is new, also with the same text */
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

    /** the desktop's selection N as the clip (ONE) */
    private static void take(String n, java.util.List<String> types) {
        java.util.List<String> uris = null;
        if (types.contains(TRANSFER)) {   // (a file manager's paths: not ours to open in a sandbox)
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
            if (text == null && html != null) text = android.text.Html.fromHtml(html, android.text.Html.FROM_HTML_MODE_LEGACY).toString();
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
                        uri = AppConfig.document(android.os.ParcelFileDescriptor.open(f, android.os.ParcelFileDescriptor.MODE_READ_ONLY), f.getName());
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
            else {   // by the documents' owner, whose grant the reader gets
                android.os.Bundle b = new android.os.Bundle();
                b.putParcelable("clip", clip);
                SystemServices.ctx.getContentResolver().call(AppConfig.DOCUMENTS, "clip", null, b);
            }
            inKey = key;
            for (android.net.Uri u : inDocs) AppConfig.forgetDocument(u);   // the clip before: its documents go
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

    /** an image of the desktop's selection as a document (a memfd named clipboard.EXT); null: none */
    private static android.net.Uri imageDocument(String n, byte[] image, String type) {
        FileDescriptor fd = null;
        try {
            fd = Os.memfd_create("ahl-clip-image", 1);   // MFD_CLOEXEC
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

    /** the desktop's selection N in TYPE, through a pipe given to the bridge; null: none, more than max bytes, or not in time */
    private static byte[] read(String n, String type, int max) {
        android.os.ParcelFileDescriptor[] p = null;
        try {
            p = android.os.ParcelFileDescriptor.createPipe();   // (close-on-exec)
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

    /** the clip changed (ONE): an app's goes to the desktop */
    private static void changed() {
        ClipData clip;
        try { clip = clipboard.getPrimaryClip(PKG, null, 0, Context.DEVICE_ID_DEFAULT); }
        catch (android.os.RemoteException | RuntimeException e) { D.warn("desktop clipboard: the clip: " + e); return; }
        if (clip == null) {
            D.warn("desktop clipboard: the clip is empty or not readable: the desktop keeps its selection");
            return;
        }
        if (clip == out) return;   // (the service's own object in this process: the same clip, told again)
        out = clip;
        PersistableBundle x = clip.getDescription().getExtras();
        if (x != null && x.getBoolean(MARK)) return;   // the desktop's own
        if (outBus != null) { outBus.close(); outBus = null; }   // the files of the clip before
        StringBuilder text = new StringBuilder();
        String html = null, imageType = null;
        byte[] image = null;
        java.util.List<android.os.ParcelFileDescriptor> fds = new java.util.ArrayList<>();
        int files = 0;
        for (int i = 0; i < clip.getItemCount(); i++) {
            ClipData.Item it = clip.getItemAt(i);
            android.net.Uri u = it.getUri();
            if (u != null && "content".equals(u.getScheme())) {   // read with the grant ClipboardService gave the system's package
                files++;
                try {
                    android.os.ParcelFileDescriptor f = SystemServices.ctx.getContentResolver().openFileDescriptor(u, "r");
                    String type = SystemServices.ctx.getContentResolver().getType(u);
                    if (f != null && image == null && type != null && type.startsWith("image/")) {
                        image = readAll(f, MAX_IMAGE);
                        if (image != null) imageType = type;
                    }
                    if (f != null && OsConstants.S_ISREG(Os.fstat(f.getFileDescriptor()).st_mode)) fds.add(f);
                    else if (f != null) f.close();
                } catch (java.io.IOException | ErrnoException | RuntimeException e) {
                    D.warn("desktop clipboard: the clip's " + u + ": " + e);
                }
            }
            CharSequence t = it.getText();
            if (t == null && it.getHtmlText() != null) t = android.text.Html.fromHtml(it.getHtmlText(), android.text.Html.FROM_HTML_MODE_LEGACY);
            if (t == null && u != null && !"content".equals(u.getScheme())) t = u.toString();   // a link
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
            return;
        }
        if (html == null && text.length() > 0) html = android.text.Html.escapeHtml(text);   // HTML with text: the bridge's selection keeps its types
        byte[] t = text.toString().getBytes(StandardCharsets.UTF_8), h = html == null ? new byte[0] : html.getBytes(StandardCharsets.UTF_8),
               ul = uris.toString().getBytes(StandardCharsets.UTF_8), k = key == null ? new byte[0] : key.getBytes(StandardCharsets.UTF_8),
               im = image == null ? new byte[0] : image;
        FileDescriptor fd = null;
        try {
            fd = Os.memfd_create("ahl-clip", 1);   // MFD_CLOEXEC
            for (byte[] part : new byte[][] {t, h, ul, k, im}) for (int o = 0; o < part.length; ) o += Os.write(fd, part, o, part.length - o);
            D.log("desktop clipboard: the clip to the desktop: " + t.length + " bytes of text" + (h.length > 0 ? ", " + h.length + " of HTML" : "")
                    + (exported > 0 ? ", " + exported + " files through the document portal" : "")
                    + (im.length > 0 ? ", an image " + imageType + " of " + im.length + " bytes" : "")
                    + (files > exported ? " (" + (files - exported) + " files stay in the world)" : ""));
            DesktopTasks.clip("clip set " + t.length + " " + h.length + " " + ul.length + " " + k.length + " " + im.length
                    + (im.length > 0 ? " " + imageType : ""), fd);
        } catch (ErrnoException | java.io.InterruptedIOException e) {
            D.warn("desktop clipboard: the clip to the desktop: " + e);
        } finally {
            if (fd != null) try { Os.close(fd); } catch (ErrnoException e) { }
        }
    }

    /** all of an open file, null: more than max bytes */
    private static byte[] readAll(android.os.ParcelFileDescriptor f, int max) throws java.io.IOException {
        java.io.FileInputStream in = new java.io.FileInputStream(f.getFileDescriptor());   // (f stays open: the caller's)
        ByteArrayOutputStream b = new ByteArrayOutputStream();
        byte[] buf = new byte[65536];
        for (int k; (k = in.read(buf)) > 0; ) { b.write(buf, 0, k); if (b.size() > max) return null; }
        return b.toByteArray();
    }
}

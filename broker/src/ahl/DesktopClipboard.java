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
 *    which matches AOSP's rule that only the focused app reads the clip: "clip offer N TYPES" (text and HTML types); this
 *    class reads the text (UTF-8 first) and the HTML through pipes it gives the bridge ("clip receive N TYPE",
 *    wl_data_offer.receive) and sets them as the clip, marked as the desktop's (an extra of its description, MARK) so that it
 *    does not go back;
 *  - an app's clip (any clip without the mark) goes to the desktop: its text (the items' text, an HTML item's text, joined by
 *    newlines as TextView pastes them) and HTML (one item's own, else the text escaped), in a memfd with "clip set T H"; the
 *    bridge makes it the desktop's selection when a window of the world has the keyboard (Wayland's rule; else the clip stays
 *    in the world). The desktop's selection the broker took last is not taken again at the next focus (an app's newer clip
 *    stays), until the bridge says that a program of the desktop made a new one ("clip lost").
 * A clip of URIs or an Intent is not offered to the desktop, nor is a selection of the desktop without text taken (images
 * and files: draft 7.3 §9, not built). A type of the desktop larger than MAX bytes is not taken (a clip goes through a binder
 * transaction). Who may read the clip in the world is ClipboardService's decision (the focused app; its notice "APP pasted
 * from your clipboard" for a clip of another uid, as on a device).
 */
final class DesktopClipboard {
    private DesktopClipboard() {}

    static final String MARK = "io.github.jimbambuli.ahl.desktop";   // the extra of a clip that came from the desktop
    static final int MAX = 1 << 20;            // bytes of one type of the desktop's selection
    static final int WAIT_MS = 3000;           // for the desktop's program to write its selection
    private static final String PKG = "android";
    private static final String[] TEXT = {"text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "TEXT", "STRING"};

    private static IClipboard clipboard;
    private static final ExecutorService ONE = Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "desktop-clipboard"); t.setDaemon(true); return t; });
    // the desktop's selection taken last (its text and HTML): the bridge tells the selection at each focus of a window of the
    // world, the same one again is not taken again (a newer clip of an app stays), until the desktop has a new one
    private static String inText, inHtml;
    private static ClipData out;   // the clip handed to the desktop last (ClipboardService tells a clip again once classified)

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
        if (w[1].equals("lost")) { ONE.execute(() -> { inText = null; inHtml = null; }); return; }
        if (w.length < 4 || !w[1].equals("offer")) return;
        java.util.List<String> types = java.util.Arrays.asList(w).subList(3, w.length);
        String text = null;
        for (String t : TEXT) if (types.contains(t)) { text = t; break; }
        final String n = w[2], textType = text;
        final boolean html = types.contains("text/html");
        ONE.execute(() -> take(n, textType, html));
    }

    /** the desktop's selection N as the clip (ONE) */
    private static void take(String n, String textType, boolean withHtml) {
        String text = textType != null ? read(n, textType) : null, html = withHtml ? read(n, "text/html") : null;
        if (text == null && html != null) text = android.text.Html.fromHtml(html, android.text.Html.FROM_HTML_MODE_LEGACY).toString();
        if (text == null) return;
        if (text.equals(inText) && java.util.Objects.equals(html, inHtml)) {
            D.log("desktop clipboard: the desktop's selection " + n + " was taken before: the clip stays");
            return;
        }
        ClipDescription d = new ClipDescription("desktop", html != null
                ? new String[] {ClipDescription.MIMETYPE_TEXT_PLAIN, ClipDescription.MIMETYPE_TEXT_HTML}
                : new String[] {ClipDescription.MIMETYPE_TEXT_PLAIN});
        PersistableBundle x = new PersistableBundle();
        x.putBoolean(MARK, true);
        d.setExtras(x);
        ClipData clip = new ClipData(d, html != null ? new ClipData.Item(text, html) : new ClipData.Item(text));
        try {
            clipboard.setPrimaryClip(clip, PKG, null, 0, Context.DEVICE_ID_DEFAULT);
            inText = text;
            inHtml = html;
            D.log("desktop clipboard: the desktop's selection " + n + " is the clip: " + text.length() + " chars of text"
                    + (html != null ? " and HTML" : ""));
        } catch (android.os.RemoteException | RuntimeException e) {
            D.log("desktop clipboard: the desktop's selection " + n + ": " + e);
        }
    }

    /** the desktop's selection N in TYPE, through a pipe given to the bridge; null: none, too large, or not in time */
    private static String read(String n, String type) {
        android.os.ParcelFileDescriptor[] p = null;
        try {
            p = android.os.ParcelFileDescriptor.createPipe();   // (close-on-exec)
            try { DesktopTasks.clip("clip receive " + n + " " + type, p[1].getFileDescriptor()); } finally { p[1].close(); }
            FileDescriptor in = p[0].getFileDescriptor();
            ByteArrayOutputStream b = new ByteArrayOutputStream();
            byte[] buf = new byte[16384];
            long end = android.os.SystemClock.uptimeMillis() + WAIT_MS;
            for (;;) {
                StructPollfd f = new StructPollfd();
                f.fd = in;
                f.events = (short) OsConstants.POLLIN;
                long left = end - android.os.SystemClock.uptimeMillis();
                if (left <= 0 || Os.poll(new StructPollfd[] {f}, (int) left) == 0) {
                    D.log("desktop clipboard: the desktop's selection " + n + " as " + type + ": not written in " + WAIT_MS + " ms");
                    return null;
                }
                int k = Os.read(in, buf, 0, buf.length);
                if (k <= 0) break;
                b.write(buf, 0, k);
                if (b.size() > MAX) {
                    D.log("desktop clipboard: the desktop's selection " + n + " as " + type + ": more than " + MAX + " bytes, not taken");
                    return null;
                }
            }
            return b.size() == 0 ? null : b.toString(StandardCharsets.UTF_8);
        } catch (ErrnoException | java.io.IOException e) {
            D.log("desktop clipboard: the desktop's selection " + n + " as " + type + ": " + e);
            return null;
        } finally {
            if (p != null) try { p[0].close(); } catch (java.io.IOException e) { }
        }
    }

    /** the clip changed (ONE): an app's goes to the desktop */
    private static void changed() {
        ClipData clip;
        try { clip = clipboard.getPrimaryClip(PKG, null, 0, Context.DEVICE_ID_DEFAULT); }
        catch (android.os.RemoteException | RuntimeException e) { D.log("desktop clipboard: the clip: " + e); return; }
        if (clip == null) {
            D.log("desktop clipboard: the clip is empty or not readable: the desktop keeps its selection");
            return;
        }
        if (clip == out) return;   // (the service's own object in this process: the same clip, told again)
        out = clip;
        PersistableBundle x = clip.getDescription().getExtras();
        if (x != null && x.getBoolean(MARK)) return;   // the desktop's own
        StringBuilder text = new StringBuilder();
        String html = null;
        for (int i = 0; i < clip.getItemCount(); i++) {
            ClipData.Item it = clip.getItemAt(i);
            CharSequence t = it.getText();
            if (t == null && it.getHtmlText() != null) t = android.text.Html.fromHtml(it.getHtmlText(), android.text.Html.FROM_HTML_MODE_LEGACY);
            if (t == null) continue;
            if (text.length() > 0) text.append('\n');
            text.append(t);
            if (clip.getItemCount() == 1) html = it.getHtmlText();
        }
        if (text.length() == 0) {
            D.log("desktop clipboard: the clip has no text (" + clip.getDescription().getMimeTypeCount() + " types, "
                    + clip.getItemCount() + " items): not offered to the desktop");
            return;
        }
        if (html == null) html = android.text.Html.escapeHtml(text);   // HTML always: the bridge's selection keeps its types
        byte[] t = text.toString().getBytes(StandardCharsets.UTF_8), h = html.getBytes(StandardCharsets.UTF_8);
        FileDescriptor fd = null;
        try {
            fd = Os.memfd_create("ahl-clip", 1);   // MFD_CLOEXEC
            for (int o = 0; o < t.length; ) o += Os.write(fd, t, o, t.length - o);
            for (int o = 0; o < h.length; ) o += Os.write(fd, h, o, h.length - o);
            D.log("desktop clipboard: the clip to the desktop: " + t.length + " bytes of text" + (h.length > 0 ? ", " + h.length + " of HTML" : ""));
            DesktopTasks.clip("clip set " + t.length + " " + h.length, fd);
        } catch (ErrnoException | java.io.InterruptedIOException e) {
            D.log("desktop clipboard: the clip to the desktop: " + e);
        } finally {
            if (fd != null) try { Os.close(fd); } catch (ErrnoException e) { }
        }
    }
}

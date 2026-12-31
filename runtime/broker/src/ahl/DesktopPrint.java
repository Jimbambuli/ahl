package ahl;

import android.os.Bundle;
import android.os.Message;
import android.os.Messenger;
import android.os.ParcelFileDescriptor;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.util.HashMap;
import java.util.Map;

/** Android's printing on the desktop's printers: AhlPrintSpooler asks for the desktop's print dialog (the Print portal's PreparePrint) and gives the document laid out for its answer (Print with the dialog's token). */
final class DesktopPrint {
    static final String PRINT = "org.freedesktop.portal.Print";
    private static final int DONE = 0, CANCELLED = 1, FAILED = 2;
    private static final java.util.function.LongUnaryOperator RESULT = Quirks.of("KdePrintResult", java.util.function.LongUnaryOperator.class, code -> code);

    private static final class Open {
        final String job; final Messenger to;
        Dbus bus; String path; boolean closed;
        Open(String job, Messenger to) { this.job = job; this.to = to; }
    }
    private static final Map<String, Open> OPEN = new HashMap<>();

    static void request(String what, Bundle x) {
        String job = x == null ? null : x.getString("job");
        if (job == null) throw new IllegalArgumentException("print: job");
        if ("close".equals(what)) {
            Open o;
            synchronized (OPEN) { o = OPEN.get(job); }
            if (o != null) end(o, true);
            return;
        }
        Messenger to = x.getParcelable("messenger", Messenger.class);
        ParcelFileDescriptor fd = x.getParcelable("fd", ParcelFileDescriptor.class);
        boolean dialog = "dialog".equals(what);
        if (to == null || !dialog && (!"document".equals(what) || fd == null)) throw new IllegalArgumentException("print " + what);
        Open o = new Open(job, to);
        synchronized (OPEN) { if (OPEN.putIfAbsent(job, o) != null) throw new IllegalStateException("print: job " + job + " is open"); }
        // the spooler's process went: the dialog goes
        try { to.getBinder().linkToDeath(() -> end(o, true), 0); } catch (android.os.RemoteException e) { end(o, false); return; }
        Thread t = new Thread(() -> {
            try (fd) { if (dialog) dialog(o, x); else document(o, x, fd); }
            catch (Throwable e) { D.warn("broker: print " + job + ": " + e); answer(o, FAILED, new Bundle()); }
        }, "desktop-print");
        t.setDaemon(true);
        t.start();
    }

    @SuppressWarnings("unchecked")
    private static void dialog(Open o, Bundle x) throws Dbus.Error {
        String parent = DesktopTasks.parentWindow(x.getInt("task"));
        Map<String, Object> options = new HashMap<>();
        options.put("supported_output_file_formats", java.util.List.of("pdf"));
        D.log("broker: print " + o.job + ": the desktop's dialog" + (parent.isEmpty() ? " without a parent" : " over task " + x.getInt("task")));
        send(o, "PreparePrint", "ssa{sv}a{sv}a{sv}", new Object[] {parent, x.getString("title", ""), map(x.getBundle("settings")), map(x.getBundle("page"))}, options, (code, r) -> {
            Object token = r == null ? null : r.get("token");
            if (code != 0) { answer(o, code == 1 ? CANCELLED : FAILED, new Bundle()); return; }
            Bundle b = new Bundle();
            b.putBundle("settings", bundle((Map<String, Object>) r.get("settings")));
            b.putBundle("page", bundle((Map<String, Object>) r.get("page-setup")));
            b.putLong("token", token instanceof Number ? ((Number) token).longValue() : 0);
            answer(o, DONE, b);
        });
    }

    private static void document(Open o, Bundle x, ParcelFileDescriptor in) throws Exception {
        java.io.FileDescriptor m = android.system.Os.memfd_create("print", android.system.OsConstants.MFD_CLOEXEC);
        try (ParcelFileDescriptor w = new ParcelFileDescriptor(m)) {
            long n = new FileInputStream(in.getFileDescriptor()).transferTo(new FileOutputStream(m));
            if (n == 0) throw new java.io.IOException("an empty document");
            try (ParcelFileDescriptor f = ParcelFileDescriptor.open(new java.io.File("/proc/self/fd/" + w.getFd()), ParcelFileDescriptor.MODE_READ_ONLY)) {
                Map<String, Object> options = new HashMap<>();
                options.put("token", new Dbus.Var("u", x.getLong("token")));
                D.log("broker: print " + o.job + ": " + n + " bytes to the desktop");
                send(o, "Print", "ssha{sv}", new Object[] {"", x.getString("title", ""), f.getFd()}, options, (code, r) -> {
                    long is = RESULT.applyAsLong(code);
                    D.log("broker: print " + o.job + ": the desktop answers " + code);
                    answer(o, is == 0 ? DONE : is == 1 ? CANCELLED : FAILED, new Bundle());
                });
            }
        }
    }

    private static void send(Open o, String method, String sig, Object[] args, Map<String, Object> options, Portal.Response r) throws Dbus.Error {
        Dbus bus = Dbus.session();
        synchronized (OPEN) {
            if (o.closed) { bus.close(); return; }
            o.bus = bus;
        }
        String path = Portal.request(bus, PRINT, method, sig, args, options, r);
        boolean closed;
        synchronized (OPEN) { closed = o.closed; o.path = path; }
        if (closed) { Portal.close(bus, path, true); shut(o); return; }
        synchronized (OPEN) {   // (never on a closed connection)
            if (!o.closed) bus.watch(Portal.NAME, false, there -> { if (!there) { D.warn("broker: print " + o.job + ": the portal went"); answer(o, FAILED, new Bundle()); } });
        }
    }

    private static void answer(Open o, int what, Bundle data) {
        synchronized (OPEN) { if (o.closed) return; }
        end(o, false);
        Message m = Message.obtain(null, what);
        m.setData(data);
        try { o.to.send(m); } catch (android.os.RemoteException e) { D.log("broker: print " + o.job + ": the spooler went"); }
    }

    /** ask: the portal's request is still open and goes, its dialog with it */
    private static void end(Open o, boolean ask) {
        synchronized (OPEN) {
            if (o.closed) return;
            o.closed = true;
            OPEN.remove(o.job, o);
            if (o.bus == null || ask && o.path == null) return;   // send ends it
        }
        Dbus b = o.bus;
        if (ask && b != null) Portal.close(b, o.path, true);
        shut(o);
    }
    private static void shut(Open o) {
        Dbus b;
        synchronized (OPEN) { b = o.bus; o.bus = null; }
        if (b != null) b.close();
    }

    private static Map<String, Object> map(Bundle b) {
        Map<String, Object> m = new HashMap<>();
        if (b != null) for (String k : b.keySet()) m.put(k, b.get(k));
        return m;
    }
    /** the texts and numbers of a portal's answer, as the backends send them */
    private static Bundle bundle(Map<String, Object> m) {
        Bundle b = new Bundle();
        if (m != null) for (Map.Entry<String, Object> e : m.entrySet()) {
            Object v = e.getValue();
            if (v instanceof String) b.putString(e.getKey(), (String) v);
            else if (v instanceof Number) b.putDouble(e.getKey(), ((Number) v).doubleValue());
            else if (v instanceof Boolean) b.putString(e.getKey(), v.toString());
        }
        return b;
    }
}

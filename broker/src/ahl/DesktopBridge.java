package ahl;

import android.net.LocalServerSocket;
import android.net.LocalSocket;
import android.net.LocalSocketAddress;
import android.os.ParcelFileDescriptor;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.FileDescriptor;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ExecutionException;
import java.util.function.Function;

/** The desktop's D-Bus for the broker in the device ART (bionic), which has no library for it: the desktop helper, a process of the desktop's side (rust/desktop, whose frame.rs and value.rs have the frames' form) the broker starts and talks to over a socket. */
final class DesktopBridge {
    static final int CONNECT = 1, CLOSE = 2, CALL = 3, SUBSCRIBE = 4, UNSUBSCRIBE = 5, WATCH = 6, EXPORT = 7, UNEXPORT = 8,
            UNIQUE_NAME = 11, REPLY = 12, ERROR = 13, EMIT = 14;
    private static final int ANSWER = 0, ON_SIGNAL = 101, ON_NAME = 102, ON_CALL = 103;
    /** rust/desktop's MAX_FDS and MAX_BODY (frame.rs); a frame beyond them ends the connection */
    private static final int MAX_FDS = 64, MAX_BODY = 128 << 20, HEAD = 16;

    private static Link link;
    private static Process process;
    private static boolean ending;
    private static int failures;

    /** What a helper has to be told again when it had to be started anew: the connections, registrations and names, by the broker's numbers, in their order */
    private static final class Kept {
        final long c; final int code; final Out o;
        Kept(long c, int code, Out o) { this.c = c; this.code = code; this.o = o; }
    }
    private static final Map<Integer, Kept> KEPT = new LinkedHashMap<>();
    static void keep(int id, long c, int code, Out o) { synchronized (KEPT) { KEPT.put(id, new Kept(c, code, o)); } }
    static void forget(int id) { synchronized (KEPT) { KEPT.remove(id); } }
    static void forgetConnection(long c) { synchronized (KEPT) { KEPT.values().removeIf(k -> k.c == c); } }

    /** the connection to one helper; its thread reads */
    private static final class Link extends Thread {
        private final LocalSocket socket;
        private final DataInputStream in;
        private final Map<Integer, CompletableFuture<In>> asked = new HashMap<>();
        private final long since = android.os.SystemClock.elapsedRealtime();
        private int last;
        private boolean ended;

        Link(LocalSocket s) throws IOException {
            super("desktop");
            socket = s; in = new DataInputStream(s.getInputStream());
            setDaemon(true);
        }

        In ask(int code, Out o) throws Dbus.Error {
            CompletableFuture<In> f = new CompletableFuture<>();
            int id;
            synchronized (asked) {
                if (ended) throw gone("it ended");
                asked.put(id = ++last, f);
            }
            try { o.writeTo(socket, id, code); }
            catch (IOException e) { synchronized (asked) { asked.remove(id); } throw gone(e.toString()); }
            try { return f.get(); }
            catch (InterruptedException e) { synchronized (asked) { asked.remove(id); } Thread.currentThread().interrupt(); throw gone("interrupted"); }
            catch (ExecutionException e) { throw gone(e.getCause().toString()); }
        }

        private static Dbus.Error gone(String why) { return new Dbus.Error("org.freedesktop.DBus.Error.Disconnected", "desktop helper: " + why); }

        @Override public void run() {
            IOException why = null;
            try { for (;;) frame(); } catch (IOException e) { why = e; }
            try { socket.close(); } catch (IOException e) { }
            List<CompletableFuture<In>> open;
            synchronized (asked) { ended = true; open = new ArrayList<>(asked.values()); asked.clear(); }
            for (CompletableFuture<In> f : open) f.completeExceptionally(why);
            DesktopBridge.ended(this, why);
        }

        private void frame() throws IOException {
            byte[] head = new byte[HEAD];
            in.readFully(head);
            FileDescriptor[] fds = socket.getAncillaryFileDescriptors();
            List<Integer> raw = new ArrayList<>();
            if (fds != null) for (FileDescriptor f : fds) raw.add(new ParcelFileDescriptor(f).detachFd());
            ByteBuffer h = ByteBuffer.wrap(head).order(ByteOrder.LITTLE_ENDIAN);
            int length = h.getInt(), id = h.getInt(), code = h.getInt(), n = h.getInt();
            if (length < 0 || length > MAX_BODY || n < 0 || n > MAX_FDS || n != raw.size()) { close(raw); throw new IOException("a broken frame"); }
            byte[] body = new byte[length];
            in.readFully(body);
            In v = new In(body, raw);
            if (code == ANSWER) {
                CompletableFuture<In> f;
                synchronized (asked) { f = asked.remove(id); }
                if (f == null) close(raw); else f.complete(v);
                return;
            }
            try {
                switch (code) {
                    case ON_SIGNAL: Dbus.onSignal(v.i32(), v.str(), v.str(), v.str(), v.value()); return;
                    case ON_NAME: Dbus.onName(v.i32(), v.u8() != 0); return;
                    case ON_CALL: Dbus.onCall(v.i32(), v.i64(), v.str(), v.str(), v.str(), v.value()); return;
                }
                throw new IllegalStateException("code " + code);
            } catch (RuntimeException e) { close(raw); D.warn("broker: desktop helper: " + e); }
        }

        private static void close(List<Integer> fds) {
            for (int fd : fds) try { ParcelFileDescriptor.adoptFd(fd).close(); } catch (IOException e) { }
        }
    }

    /** the helper is gone: another one a little later, so that signals come again without a call; again and again until one is there */
    private static synchronized void ended(Link l, IOException why) {
        if (link != l) return;
        link = null;
        if (ending) return;
        if (android.os.SystemClock.elapsedRealtime() - l.since > 60000) failures = 0;
        D.warn("broker: the desktop helper ended (" + why + ")");
        Thread t = new Thread(() -> {
            for (long delay; (delay = pause()) >= 0; ) {
                android.os.SystemClock.sleep(delay);
                try { start(); return; } catch (Dbus.Error e) { D.warn("broker: " + e.getMessage()); }
            }
        }, "desktop-again");
        t.setDaemon(true);
        t.start();
    }

    /** Before the next try, 1 to 64 s; -1: none, the world ends */
    private static synchronized long pause() {
        if (ending) return -1;
        long delay = 1000L << Math.min(failures++, 6);
        D.warn("broker: the next desktop helper in " + delay + " ms");
        return delay;
    }

    /** the world ends */
    static synchronized void stop() {
        ending = true;
        if (process != null) process.destroy();
    }

    static void start() throws Dbus.Error { link(); }

    private static synchronized Link link() throws Dbus.Error {
        if (link != null) return link;
        if (ending) throw new Dbus.Error("org.freedesktop.DBus.Error.Disconnected", "the world ends");
        String path = Broker.sockDir + "/desktop.sock";
        LocalSocket s = null;
        new java.io.File(path).delete();
        try (LocalSocket l = new LocalSocket(LocalSocket.SOCKET_STREAM)) {
            l.bind(new LocalSocketAddress(path, LocalSocketAddress.Namespace.FILESYSTEM));
            LocalServerSocket server = new LocalServerSocket(l.getFileDescriptor());
            if (process != null) process.destroyForcibly();
            // a glibc process: no loader variables of the broker's
            ProcessBuilder pb = new ProcessBuilder(System.getenv("AHL_N") + "/bin/ahl_desktop", path).redirectErrorStream(true);
            pb.environment().remove("LD_PRELOAD");
            pb.environment().remove("LD_LIBRARY_PATH");
            process = pb.start();
            D.follow(process, "desktop");
            s = accept(server, pid(process));
            Link n = new Link(s);
            n.start();
            again(n);
            link = n;
        } catch (IOException | android.system.ErrnoException e) {
            if (s != null) try { s.close(); } catch (IOException x) { }
            throw new Dbus.Error("org.freedesktop.DBus.Error.NotSupported", "no desktop helper (desktop.log): " + e);
        } finally { new java.io.File(path).delete(); }
        D.log("broker: desktop helper attached");
        return link;
    }

    /** the connection of the process started, no other's */
    private static LocalSocket accept(LocalServerSocket server, int pid) throws IOException, android.system.ErrnoException {
        android.system.StructPollfd p = new android.system.StructPollfd();
        p.fd = server.getFileDescriptor();
        p.events = (short) android.system.OsConstants.POLLIN;
        long end = android.os.SystemClock.elapsedRealtime() + 10000;
        while (android.os.SystemClock.elapsedRealtime() < end) {
            if (android.system.Os.poll(new android.system.StructPollfd[] {p}, 100) > 0) {
                LocalSocket s = server.accept();
                if (s.getPeerCredentials().getPid() == pid) return s;
                s.close();
            } else if (!process.isAlive()) throw new IOException("it ended with " + process.exitValue());
        }
        throw new IOException("it does not connect");
    }

    /** java.lang.Process of the device ART has no pid() (libcore's ProcessManager keeps it in a field) */
    private static int pid(Process p) throws IOException {
        try { java.lang.reflect.Field f = p.getClass().getDeclaredField("pid"); f.setAccessible(true); return f.getInt(p); }
        catch (ReflectiveOperationException e) { throw new IOException("the helper's pid: " + e); }
    }

    private static void again(Link n) {
        List<Kept> all;
        synchronized (KEPT) { all = new ArrayList<>(KEPT.values()); }
        int failed = 0;
        for (Kept k : all) try { if (n.ask(k.code, k.o).u8() == 'E') failed++; } catch (Dbus.Error | RuntimeException e) { failed++; }
        if (!all.isEmpty()) D.log("broker: desktop helper: " + all.size() + " connections and registrations made again, " + failed + " failed");
    }

    /** the operation's result as r reads it */
    static <T> T op(int code, Out o, Function<In, T> r) throws Dbus.Error {
        In in = link().ask(code, o);
        try {
            if (in.u8() == 'E') throw new Dbus.Error(in.str(), in.str());
            return r.apply(in);
        } catch (RuntimeException e) { throw new Dbus.Error("org.freedesktop.DBus.Error.Failed", "desktop helper: operation " + code + ": " + e); }
    }
    /** true if it was done; an error is only logged */
    static boolean quiet(int code, Out o) {
        try { op(code, o, in -> null); return true; } catch (Dbus.Error e) { D.warn("broker: dbus: " + e.getMessage()); return false; }
    }

    static final class Out {
        private final ByteArrayOutputStream b = new ByteArrayOutputStream();
        private final List<Integer> fds = new ArrayList<>();
        Out u8(int v) { b.write(v); return this; }
        Out i32(int v) { return raw(ByteBuffer.allocate(4).order(ByteOrder.LITTLE_ENDIAN).putInt(v).array()); }
        Out i64(long v) { return raw(ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN).putLong(v).array()); }
        Out f64(double v) { return raw(ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN).putDouble(v).array()); }
        Out str(String s) {
            if (s == null) return i32(-1);
            byte[] u = s.getBytes(StandardCharsets.UTF_8);
            return i32(u.length).raw(u);
        }
        private Out raw(byte[] a) { b.write(a, 0, a.length); return this; }
        Out params(String sig, Object[] args) { return typed("(" + (sig == null ? "" : sig) + ")", args); }

        @SuppressWarnings("unchecked")
        Out typed(String t, Object o) {
            char c = t.charAt(0);
            switch (c) {
                case 'b': return u8((Boolean) o ? 1 : 0);
                case 'd': return f64(((Number) o).doubleValue());
                case 's': case 'o': case 'g': return str((String) o);
                case 'v': {
                    if (o instanceof Dbus.Var) { Dbus.Var v = (Dbus.Var) o; return str(v.sig).typed(v.sig, v.value); }
                    String s = o instanceof String ? "s" : o instanceof Boolean ? "b" : o instanceof Integer ? "i" : o instanceof Long ? "x"
                            : o instanceof Double ? "d" : o instanceof byte[] ? "ay" : o instanceof Map ? "a{sv}" : "as";
                    return str(s).typed(s, o);
                }
                case 'a': {
                    if (t.equals("ay")) { byte[] a = (byte[]) o; return i32(a.length).raw(a); }
                    String el = t.substring(1, end(t, 1));
                    if (el.charAt(0) == '{') {
                        String k = el.substring(1, end(el, 1)), v = el.substring(1 + k.length(), el.length() - 1);
                        Map<Object, Object> m = (Map<Object, Object>) o;
                        i32(m.size());
                        for (Map.Entry<Object, Object> e : m.entrySet()) typed(k, e.getKey()).typed(v, e.getValue());
                        return this;
                    }
                    List<Object> l = (List<Object>) o;
                    i32(l.size());
                    for (Object x : l) typed(el, x);
                    return this;
                }
                case '(': {
                    Object[] a = (Object[]) o;
                    for (int i = 1, k = 0; i < t.length() - 1; k++) { int e = end(t, i); typed(t.substring(i, e), a[k]); i = e; }
                    return this;
                }
                case 'h': fds.add(((Number) o).intValue()); return i32(fds.size() - 1);
            }
            return i64(((Number) o).longValue());
        }
        void writeTo(LocalSocket s, int id, int code) throws IOException {
            if (fds.size() > MAX_FDS) throw new IOException(fds.size() + " descriptors");
            byte[] body = b.toByteArray();
            byte[] frame = ByteBuffer.allocate(HEAD + body.length).order(ByteOrder.LITTLE_ENDIAN).putInt(body.length).putInt(id).putInt(code)
                    .putInt(fds.size()).put(body).array();
            ParcelFileDescriptor[] own = new ParcelFileDescriptor[fds.size()];
            FileDescriptor[] send = new FileDescriptor[own.length];
            try {
                for (int i = 0; i < own.length; i++) { own[i] = ParcelFileDescriptor.fromFd(fds.get(i)); send[i] = own[i].getFileDescriptor(); }
                synchronized (s) {
                    s.setFileDescriptorsForSend(send.length == 0 ? null : send);
                    try { s.getOutputStream().write(frame); } finally { s.setFileDescriptorsForSend(null); }
                }
            } finally { for (ParcelFileDescriptor f : own) if (f != null) f.close(); }
        }
    }
    static int end(String s, int i) {
        char c = s.charAt(i);
        if (c == 'a') return end(s, i + 1);
        if (c != '(' && c != '{') return i + 1;
        int depth = 0;
        do { char x = s.charAt(i++); if (x == '(' || x == '{') depth++; else if (x == ')' || x == '}') depth--; } while (depth > 0);
        return i;
    }

    /** A body of the helper's; what does not fit its form is an IllegalStateException */
    static final class In {
        private final ByteBuffer b;
        private final List<Integer> fds;
        private int depth;
        In(byte[] body, List<Integer> fds) { b = ByteBuffer.wrap(body).order(ByteOrder.LITTLE_ENDIAN); this.fds = fds; }
        private void need(int n) { if (n < 0 || n > b.remaining()) throw new IllegalStateException("desktop helper: " + n + " bytes of " + b.remaining()); }
        int u8() { need(1); return b.get() & 0xff; }
        int i32() { need(4); return b.getInt(); }
        long i64() { need(8); return b.getLong(); }
        /** a number of elements, each at least a byte */
        private int count() { int n = i32(); need(n); return n; }
        String str() {
            int n = i32();
            if (n < 0) return null;
            need(n);
            byte[] u = new byte[n]; b.get(u);
            return new String(u, StandardCharsets.UTF_8);
        }
        Object value() {
            if (++depth > 128) throw new IllegalStateException("desktop helper: nested too deep");
            Object v = tagged();
            depth--;
            return v;
        }
        private Object tagged() {
            int tag = u8(), n;
            switch (tag) {
                case 'N': return null;
                case 'b': return u8() != 0;
                case 'i': return i32();
                case 'l': return i64();
                case 'd': return Double.longBitsToDouble(i64());
                case 's': return str();
                case 'B': { byte[] a = new byte[count()]; b.get(a); return a; }
                case 'L': { n = count(); ArrayList<Object> l = new ArrayList<>(n); for (int i = 0; i < n; i++) l.add(value()); return l; }
                case 'M': { n = count(); LinkedHashMap<Object, Object> m = new LinkedHashMap<>(); for (int i = 0; i < n; i++) m.put(value(), value()); return m; }
                case 'T': { n = count(); Object[] a = new Object[n]; for (int i = 0; i < n; i++) a[i] = value(); return a; }
                case 'h': n = i32(); if (n < 0 || n >= fds.size()) throw new IllegalStateException("desktop helper: descriptor " + n); return fds.get(n);
            }
            throw new IllegalStateException("desktop helper: tag " + tag);
        }
    }
}

package ahl;

import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicInteger;

/** The desktop's D-Bus (system and session bus) for the broker's hardware bridges, through GDBus (ahl.DesktopBridge, native/desktop.c). A bridge opens a connection when an app first needs it and closes it when none does any more. */
final class Dbus {
    /** A value of D-Bus type v with a type the Java class does not say (uint32, object paths, arrays ...). */
    static final class Var {
        final String sig; final Object value;
        Var(String sig, Object value) { this.sig = sig; this.value = value; }
    }
    static final class Error extends Exception {
        final String name;
        Error(String name, String message) { super(name + ": " + message); this.name = name; }
        /** no answer (the other side is slow, starts or went): another try may have one */
        boolean passing() {
            return name.equals(BUS + ".Error.NoReply") || name.equals(BUS + ".Error.Timeout") || name.equals(BUS + ".Error.TimedOut")
                    || name.equals(BUS + ".Error.Disconnected") || name.equals("g-io-error-quark");   // (GDBus' own timeout)
        }
    }
    interface Signal { void on(String path, String itf, String member, Object[] args) throws Exception; }
    interface Name { void changed(boolean present) throws Exception; }
    interface Method { Object[] call(String path, String itf, String method, Object[] args) throws Exception; }
    interface Deferred { void call(long inv, String path, String itf, String method, Object[] args) throws Exception; }

    static final String PROPS = "org.freedesktop.DBus.Properties";
    static final java.util.concurrent.ThreadPoolExecutor EXEC = new java.util.concurrent.ThreadPoolExecutor(1, 1, 10, java.util.concurrent.TimeUnit.SECONDS,
            new java.util.concurrent.LinkedBlockingQueue<>(), r -> { Thread t = new Thread(r, "dbus"); t.setDaemon(true); return t; });
    static { EXEC.allowCoreThreadTimeOut(true); }
    static final Map<Integer, Object> HANDLERS = new ConcurrentHashMap<>();
        static final AtomicInteger ids = new AtomicInteger();
    static boolean loaded;

    final long c;
    final java.util.Set<Integer> mine = ConcurrentHashMap.newKeySet();
    Dbus(long c) { this.c = c; }

    /** A new connection; throws if there is no such bus (no socket in the sandbox, no daemon). */
    static synchronized Dbus open(boolean system) throws Error {
        load();
        return new Dbus(nConnect(system));
    }
    void close() {
        for (int id : mine) { HANDLERS.remove(id); SUBTREES.remove(id); }
        DesktopBridge.forgetConnection(c);
        nClose(c);
    }
    /** A connection to the bus at an address (AT-SPI's own bus). */
    static synchronized Dbus open(String address) throws Error {
        load();
        return new Dbus(nConnectAddress(address));
    }
    private static void load() throws Error {
        if (loaded) return;
        DesktopBridge.start();
        loaded = true;
    }
    static Dbus system() throws Error { return open(true); }
    static Dbus session() throws Error { return open(false); }
    static final boolean FLATPAK = new java.io.File("/.flatpak-info").exists();

    Object[] call(String dest, String path, String itf, String method, String sig, Object... args) throws Error {
        return (Object[]) nCall(c, dest, path, itf, method, sig, args, 10000);
    }
    Object[] callLong(String dest, String path, String itf, String method, String sig, Object... args) throws Error {
        return (Object[]) nCall(c, dest, path, itf, method, sig, args, Integer.MAX_VALUE);
    }
    Object get(String dest, String path, String itf, String prop) throws Error { return call(dest, path, PROPS, "Get", "ss", itf, prop)[0]; }
    void set(String dest, String path, String itf, String prop, String sig, Object v) throws Error {
        call(dest, path, PROPS, "Set", "ssv", itf, prop, new Var(sig, v));
    }
    @SuppressWarnings("unchecked") Map<String, Object> getAll(String dest, String path, String itf) throws Error {
        return (Map<String, Object>) call(dest, path, PROPS, "GetAll", "s", itf)[0];
    }
    /** null for path/itf/member: any. Returns a handle for unsubscribe. */
    int subscribe(String sender, String path, String itf, String member, Signal h) {
        int id = ids.incrementAndGet();
        mine.add(id);
        HANDLERS.put(id, h);
        nSubscribe(c, id, sender, path, itf, member);
        return id;
    }
    void unsubscribe(int id) {
        if (!mine.contains(id)) return;
        nUnregister(DesktopBridge.UNSUBSCRIBE, c, id);
        HANDLERS.remove(id);
        mine.remove(id);
    }
    void watch(String name, boolean start, Name h) {
        int id = ids.incrementAndGet();
        mine.add(id);
        HANDLERS.put(id, h);
        nWatch(c, id, name, start);
    }
    int export(String path, String xml, Method h) throws Error { return exported(path, xml, h); }
    int exportDeferred(String path, String xml, Deferred h) throws Error { return exported(path, xml, h); }
    private int exported(String path, String xml, Object h) throws Error {
        int id = ids.incrementAndGet();
        mine.add(id);
        HANDLERS.put(id, h);
        nExport(DesktopBridge.EXPORT, c, id, path, xml);
        return id;
    }
    int exportSubtree(String path, String xml, Method h) throws Error {
        int id = ids.incrementAndGet();
        mine.add(id);
        HANDLERS.put(id, h);
        nExport(DesktopBridge.EXPORT_SUBTREE, c, id, path, xml);
        SUBTREES.add(id);
        return id;
    }
    private static final java.util.Set<Integer> SUBTREES = ConcurrentHashMap.newKeySet();
    private final Map<String, Integer> names = new ConcurrentHashMap<>();
    void unexport(int id) {
        if (!mine.contains(id)) return;
        nUnregister(SUBTREES.remove(id) ? DesktopBridge.UNEXPORT_SUBTREE : DesktopBridge.UNEXPORT, c, id);
        HANDLERS.remove(id);
        mine.remove(id);
    }
    void emit(String path, String itf, String member, String sig, Object... args) { nEmit(c, path, itf, member, sig, args); }
    String uniqueName() { return nUniqueName(c); }
    /** This connection's name and that of name's owner (none: ""): what a service made for this connection, a portal's session or an inhibitor, lasts as long as both. A new desktop helper is a new connection: watch() then says "present" once more. */
    String pair(String name) throws Error {
        String me = DesktopBridge.op(DesktopBridge.UNIQUE_NAME, out().i64(c), DesktopBridge.In::str);
        try { return me + " " + call(BUS, "/org/freedesktop/DBus", BUS, "GetNameOwner", "s", name)[0]; }
        catch (Error e) { if (e.name.equals(BUS + ".Error.NameHasNoOwner")) return ""; throw e; }
    }
    /** RequestName; true if this connection owns it now. */
    boolean own(String name) throws Error {
        Object[] args = {name, 4};
        boolean owned = ((Number) call(BUS, "/org/freedesktop/DBus", BUS, "RequestName", "su", args)[0]).intValue() == 1;
        if (owned) DesktopBridge.keep(names.computeIfAbsent(name, n -> ids.incrementAndGet()), c, DesktopBridge.CALL,
                callOut(c, BUS, "/org/freedesktop/DBus", BUS, "RequestName", "su", args, 10000));
        return owned;
    }
    void release(String name) throws Error {
        Integer id = names.remove(name);
        if (id != null) DesktopBridge.forget(id);
        call(BUS, "/org/freedesktop/DBus", BUS, "ReleaseName", "s", name);
    }
    private static final String BUS = "org.freedesktop.DBus";

    static void onSignal(int id, String path, String itf, String member, Object args) {
        EXEC.execute(() -> {
            Signal h = (Signal) HANDLERS.get(id);
            if (h != null) try { h.on(path, itf, member, (Object[]) args); } catch (Throwable e) { D.warn("broker: dbus " + itf + "." + member + ": " + e); }
        });
    }
    static void onName(int id, boolean present) {
        EXEC.execute(() -> {
            Name h = (Name) HANDLERS.get(id);
            if (h != null) try { h.changed(present); } catch (Throwable e) { D.warn("broker: dbus name: " + e); }
        });
    }
    static void onCall(int id, long inv, String path, String itf, String member, Object args) {
        EXEC.execute(() -> {
            try {
                Object o = HANDLERS.get(id);
                if (o == null) return;
                if (o instanceof Deferred) { ((Deferred) o).call(inv, path, itf, member, (Object[]) args); return; }
                Object[] r = ((Method) o).call(path, itf, member, (Object[]) args);
                nReply(inv, (String) r[0], java.util.Arrays.copyOfRange(r, 1, r.length));
            } catch (Error e) { nError(inv, e.name, String.valueOf(e.getMessage())); }
            catch (Throwable e) { D.warn("broker: dbus call " + itf + "." + member + ": " + e); nError(inv, "org.freedesktop.DBus.Error.Failed", String.valueOf(e)); }
        });
    }

    private static DesktopBridge.Out out() { return new DesktopBridge.Out(); }
    private static long connect(DesktopBridge.Out o, int c) throws Error {
        DesktopBridge.op(DesktopBridge.CONNECT, o, in -> null);
        DesktopBridge.keep(c, c, DesktopBridge.CONNECT, o);
        return c;
    }
    private static long nConnect(boolean system) throws Error { int c = ids.incrementAndGet(); return connect(out().i64(c).u8(system ? 1 : 0), c); }
    private static long nConnectAddress(String address) throws Error { int c = ids.incrementAndGet(); return connect(out().i64(c).u8(2).str(address), c); }
    private static void nExport(int code, long c, int id, String path, String xml) throws Error {
        DesktopBridge.Out o = out().i64(c).i32(id).str(path).str(xml);
        DesktopBridge.op(code, o, in -> null);
        DesktopBridge.keep(id, c, code, o);
    }
    private static String nUniqueName(long c) {
        try { return DesktopBridge.op(DesktopBridge.UNIQUE_NAME, out().i64(c), DesktopBridge.In::str); }
        catch (Error e) { D.warn("broker: dbus: " + e.getMessage()); return null; }
    }
    private static void nClose(long c) { DesktopBridge.quiet(DesktopBridge.CLOSE, out().i64(c)); }
    private static DesktopBridge.Out callOut(long c, String dest, String path, String itf, String method, String sig, Object[] args, int timeout) {
        return out().i64(c).str(dest).str(path).str(itf).str(method).str(sig).params(sig, args).i32(timeout);
    }
    private static Object nCall(long c, String dest, String path, String itf, String method, String sig, Object[] args, int timeout) throws Error {
        return DesktopBridge.op(DesktopBridge.CALL, callOut(c, dest, path, itf, method, sig, args, timeout), DesktopBridge.In::value);
    }
    private static void nSubscribe(long c, int id, String sender, String path, String itf, String member) {
        DesktopBridge.Out o = out().i64(c).i32(id).str(sender).str(path).str(itf).str(member);
        if (DesktopBridge.quiet(DesktopBridge.SUBSCRIBE, o)) DesktopBridge.keep(id, c, DesktopBridge.SUBSCRIBE, o);
    }
    private static void nWatch(long c, int id, String name, boolean start) {
        DesktopBridge.Out o = out().i64(c).i32(id).str(name).u8(start ? 1 : 0);
        if (DesktopBridge.quiet(DesktopBridge.WATCH, o)) DesktopBridge.keep(id, c, DesktopBridge.WATCH, o);
    }
    private static void nUnregister(int code, long c, int id) {
        DesktopBridge.forget(id);
        DesktopBridge.quiet(code, out().i64(c).i32(id));
    }
    static void nReply(long inv, String sig, Object[] args) { DesktopBridge.quiet(DesktopBridge.REPLY, out().i64(inv).str(sig).params(sig, args)); }
    static void nError(long inv, String name, String msg) { DesktopBridge.quiet(DesktopBridge.ERROR, out().i64(inv).str(name).str(msg)); }
    private static void nEmit(long c, String path, String itf, String member, String sig, Object[] args) {
        DesktopBridge.quiet(DesktopBridge.EMIT, out().i64(c).str(path).str(itf).str(member).str(sig).params(sig, args));
    }
}

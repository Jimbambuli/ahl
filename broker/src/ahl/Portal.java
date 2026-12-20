package ahl;

import android.os.SystemClock;
import java.util.Arrays;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

/** Requests of xdg-desktop-portal: a call whose answer is the Response signal of its request object. */
final class Portal {
    static final String NAME = "org.freedesktop.portal.Desktop", PATH = "/org/freedesktop/portal/desktop";
    interface Response { void on(long response, Map<String, Object> results) throws Exception; }   // 0 done, 1 the user said no, 2 ended

    static String request(Dbus bus, String itf, String method, String sig, Object[] args, Response r) throws Dbus.Error {
        return request(bus, itf, method, sig, args, new HashMap<>(), r);
    }
    /** args without the options (a{sv}, last in sig); returns the request's path. The handler runs on the "dbus" thread. */
    @SuppressWarnings("unchecked")
    static String request(Dbus bus, String itf, String method, String sig, Object[] args, Map<String, Object> options, Response r) throws Dbus.Error {
        options.put("handle_token", "ahl" + SystemClock.elapsedRealtimeNanos());
        // any request's Response is subscribed first: the answer may come before the call returns the object's path
        String[] mine = {null};
        int[] sub = {0};
        synchronized (mine) {
            sub[0] = bus.subscribe(NAME, null, "org.freedesktop.portal.Request", "Response", (path, i, m, a) -> {
                synchronized (mine) { if (!path.equals(mine[0])) return; }
                if (OPEN.remove(path) == null) return;   // closed (close) before its Response came
                bus.unsubscribe(sub[0]);
                r.on(((Number) a[0]).longValue(), (Map<String, Object>) a[1]);
            });
            Object[] full = Arrays.copyOf(args, args.length + 1);
            full[args.length] = options;
            try { mine[0] = (String) bus.call(NAME, PATH, itf, method, sig, full)[0]; }
            catch (Dbus.Error e) { bus.unsubscribe(sub[0]); throw e; }
            OPEN.put(mine[0], sub[0]);
        }
        return mine[0];
    }

    // the requests without their Response yet: path, the subscription of its Response
    private static final Map<String, Integer> OPEN = new ConcurrentHashMap<>();

    /** Ends a request before its Response: no Response handler runs for it any more; portal: the portal is there, which closes
     *  it (Request.Close: its dialog goes); else only forgotten (the portal went, its requests with it) */
    static void close(Dbus bus, String path, boolean portal) {
        Integer sub = path == null ? null : OPEN.remove(path);
        if (sub == null) return;
        bus.unsubscribe(sub);
        if (portal) {
            try { bus.call(NAME, path, "org.freedesktop.portal.Request", "Close", ""); }
            catch (Dbus.Error e) { D.warn("portal: Close " + path + ": " + e); }
        }
    }
}

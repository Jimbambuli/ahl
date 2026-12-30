package ahl;

import android.os.Bundle;
import android.os.Message;
import android.os.Messenger;
import android.os.RemoteException;
import android.os.SystemClock;
import java.io.IOException;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.HashMap;
import java.util.Map;
import java.util.TreeMap;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;

/** The location of the world's network provider, which is AHL Settings' (config_networkLocationProviderPackageName; GeoClue): the provider asks the broker for locations (AppConfig: location watch) and reports them to Android; the source is the desktop's location portal or a place set by hand. */
final class HostLocation {
    static final Path FILE = Paths.get("/data/misc/ahl_location/place");
    private static final String LOCATION = "org.freedesktop.portal.Location";
    /** how long a portal session may go without a location before the place set by hand is used meanwhile */
    static final long WAIT_MS = 30_000;
    static final float DEFAULT_ACCURACY = 1000;

    private static final HostLocation I = new HostLocation();
    private final ScheduledExecutorService timer = Executors.newSingleThreadScheduledExecutor(r -> { Thread t = new Thread(r, "location"); t.setDaemon(true); return t; });
    private Messenger client;
    private long interval;
    private ScheduledFuture<?> tick;
    private Dbus bus;
    private String session, peers = "";   // peers: whom the last session was asked of (Dbus.pair)
    private int tokens;
    private long threshold;   // the session's, in seconds: the portal tells no location sooner after another
    private long sessionStart, again;   // again: when the portal is asked for a session once more, 0: not
    private boolean desktopFix;
    private String desktop = "unknown";


    private static Map<String, String> load() {
        try { return read(); } catch (IOException e) { D.warn("location: " + FILE + ": " + e); return new TreeMap<>(); }
    }
    private static synchronized Map<String, String> read() throws IOException {
        Map<String, String> m = new TreeMap<>();
        String s = Stored.read(FILE.toFile());
        if (s != null) for (String l : s.split("\n")) { String[] f = l.split(" ", 2); if (f.length == 2) m.put(f[0], f[1]); }
        return m;
    }
    private static synchronized void save(Map<String, String> m) {
        StringBuilder sb = new StringBuilder();
        for (Map.Entry<String, String> e : m.entrySet()) sb.append(e.getKey()).append(' ').append(e.getValue()).append('\n');
        try { Stored.write(FILE.toFile(), sb.toString()); }
        catch (IOException e) { D.warn("location: " + FILE + " not written: " + e); }
    }
    private static boolean set(Map<String, String> m) { return m.containsKey("lat") && m.containsKey("lon"); }
    private static boolean on(Map<String, String> m, String k) { return "1".equals(m.get(k)); }
    private static String mode(Map<String, String> m) { String v = m.get("mode"); return "manual".equals(v) || "gps".equals(v) ? v : "desktop"; }
    private static boolean manual(Map<String, String> m) { return !mode(m).equals("desktop"); }


    static Bundle call(String arg, Bundle x) {
        switch (arg == null ? "" : arg) {
            case "get": return I.state(load());
            case "put": return I.put(x == null ? new Bundle() : x);
            case "watch": {
                Messenger m = x == null ? null : x.getParcelable("messenger", Messenger.class);
                I.watch(m, x == null ? 0 : x.getLong("interval"));
                return null;
            }
            default: throw new IllegalArgumentException("location: get, put or watch");
        }
    }

    private synchronized Bundle state(Map<String, String> m) {
        Bundle b = new Bundle();
        b.putBoolean("set", set(m));
        if (set(m)) {
            b.putDouble("latitude", Double.parseDouble(m.get("lat")));
            b.putDouble("longitude", Double.parseDouble(m.get("lon")));
            b.putDouble("altitude", m.containsKey("alt") ? Double.parseDouble(m.get("alt")) : 0);
            b.putFloat("accuracy", m.containsKey("acc") ? Float.parseFloat(m.get("acc")) : DEFAULT_ACCURACY);
        }
        b.putString("mode", mode(m));
        b.putBoolean("gnss", on(m, "gnss"));
        b.putBoolean("gps_world", new java.io.File("/product/etc/permissions/android.hardware.location.gps.xml").exists());
        b.putString("desktop", desktop);
        return b;
    }

    private static double num(Bundle x, String k) {
        Object o = x.get(k);
        if (o instanceof Number) return ((Number) o).doubleValue();
        try { return o instanceof String ? Double.parseDouble((String) o) : Double.NaN; } catch (NumberFormatException e) { return Double.NaN; }
    }

    private static double range(Bundle x, String k, double lo, double hi) {
        double v = num(x, k);
        if (!(v >= lo && v <= hi)) throw new IllegalArgumentException("location: " + k + " out of range");
        return v;
    }

    private Bundle put(Bundle x) {
        Map<String, String> m;
        try { m = read(); } catch (IOException e) { throw new IllegalStateException("location: " + FILE + ": " + e); }
        if (Boolean.TRUE.equals(x.get("clear")) || "true".equals(x.get("clear"))) { for (String k : new String[] {"lat", "lon", "alt", "acc", "mode"}) m.remove(k); }
        if (x.containsKey("latitude") != x.containsKey("longitude")) throw new IllegalArgumentException("location: latitude and longitude together");
        if (x.containsKey("latitude")) { m.put("lat", Double.toString(range(x, "latitude", -90, 90))); m.put("lon", Double.toString(range(x, "longitude", -180, 180))); }
        if (x.containsKey("accuracy")) {
            float a = (float) num(x, "accuracy");
            if (!(a >= 10 && a <= 100_000)) throw new IllegalArgumentException("location: accuracy out of range");
            m.put("acc", Float.toString(a));
        }
        if (x.containsKey("altitude")) m.put("alt", Double.toString(range(x, "altitude", -1000, 10_000)));
        if (x.containsKey("mode")) {
            String v = String.valueOf(x.get("mode"));
            if (!v.equals("desktop") && !v.equals("manual") && !v.equals("gps")) throw new IllegalArgumentException("location: mode desktop, manual or gps");
            if (v.equals("desktop")) m.remove("mode"); else m.put("mode", v);
        }
        if (manual(m) && !set(m)) throw new IllegalArgumentException("location: mode " + mode(m) + " without a place");
        save(m);
        D.log("location: the place set by hand " + (set(m) ? "set" : "none") + ", mode " + mode(m));
        synchronized (this) { if (client != null) apply(m); }
        return state(m);
    }


    private synchronized void watch(Messenger m, long ms) {
        if (m == null) { stop(); return; }
        boolean fresh = client == null;
        client = m; interval = Math.max(ms, 1000);
        D.log("location: the network provider wants locations (interval " + interval + " ms)");
        if (fresh) desktopFix = false;
        apply(load());
    }

    private synchronized void stop() {
        if (client == null) return;
        client = null;
        if (tick != null) { tick.cancel(false); tick = null; }
        closeSession();
        D.log("location: the network provider wants none");
    }

    /** the source as m says: the place set by hand alone (no portal session), else the desktop's with the place meanwhile; the tick reports at the provider's interval */
    private void apply(Map<String, String> m) {
        if (manual(m)) closeSession();
        else openSession();
        if (tick != null) tick.cancel(false);
        tick = timer.scheduleWithFixedDelay(this::tick, 0, interval, TimeUnit.MILLISECONDS);
    }

    private synchronized void tick() {
        if (client == null) return;
        Map<String, String> m = load();
        if (manual(m)) { if (set(m)) send(place(m)); return; }
        if (session == null && again != 0 && SystemClock.elapsedRealtime() >= again) openSession();
        boolean waiting = session != null && !desktopFix && SystemClock.elapsedRealtime() - sessionStart < WAIT_MS;
        if (!desktopFix && !waiting && set(m)) send(place(m));
    }

    private static Bundle place(Map<String, String> m) {
        Bundle b = new Bundle();
        b.putDouble("latitude", Double.parseDouble(m.get("lat")));
        b.putDouble("longitude", Double.parseDouble(m.get("lon")));
        b.putFloat("accuracy", m.containsKey("acc") ? Float.parseFloat(m.get("acc")) : DEFAULT_ACCURACY);
        b.putLong("time", System.currentTimeMillis());
        return b;
    }

    private void send(Bundle b) {
        Message msg = Message.obtain(null, 1);
        msg.setData(b);
        try { client.send(msg); }
        catch (RemoteException e) { D.warn("location: the network provider went"); client = null; closeSession(); if (tick != null) tick.cancel(false); }
    }


    private void openSession() {
        if (session != null && interval / 1000 < threshold) closeSession();   // (its threshold stays what it was made with)
        if (session != null) return;
        try {
            if (bus == null) {
                bus = Dbus.session();
                bus.subscribe(Portal.NAME, Portal.PATH, LOCATION, "LocationUpdated", (p, i, mb, a) -> fix((String) a[0], a[1]));
                bus.watch(Portal.NAME, false, this::portal);
            }
        } catch (Dbus.Error e) { D.warn("location: no session bus: " + e); desktop = "none"; return; }
        again = 0;
        String token = "ahlloc" + ++tokens;
        Map<String, Object> o = new HashMap<>();
        o.put("session_handle_token", new Dbus.Var("s", token));
        o.put("distance-threshold", new Dbus.Var("u", 0));
        threshold = interval / 1000;
        o.put("time-threshold", new Dbus.Var("u", (int) Math.min(threshold, Integer.MAX_VALUE)));
        o.put("accuracy", new Dbus.Var("u", 5));
        try {
            session = (String) bus.call(Portal.NAME, Portal.PATH, LOCATION, "CreateSession", "a{sv}", o)[0];
            peers = bus.pair(Portal.NAME);   // (after the call, which may start the portal)
        }
        catch (Dbus.Error e) {
            desktop = "org.freedesktop.portal.Error.NotAllowed".equals(e.name) ? "refused" : "none";
            session = null;
            D.warn("location: CreateSession: " + e);
            if (e.passing()) again = SystemClock.elapsedRealtime() + AGAIN_MS;
            return;
        }
        sessionStart = SystemClock.elapsedRealtime(); desktopFix = false;
        final String s = session;
        try {
            Portal.request(bus, LOCATION, "Start", "osa{sv}", new Object[] {s, ""}, (r, results) -> {
                synchronized (this) {
                    D.log("location: start " + (r == 0 ? "allowed" : r == 1 ? "refused" : "failed"));
                    if (r != 0 && s.equals(session)) { desktop = r == 1 ? "refused" : "none"; closeSession(); }
                }
            });
        } catch (Dbus.Error e) {
            D.warn("location: Start: " + e);
            desktop = "none";
            closeSession();
            if (e.passing()) again = SystemClock.elapsedRealtime() + AGAIN_MS;
            return;
        }
        D.log("location: a session of the location portal (interval " + interval + " ms)");
    }

    private static final long AGAIN_MS = 10_000;

    /** The portal went, or there is another one or another connection to it: the session is gone, and the provider that still wants locations gets a new one. */
    private synchronized void portal(boolean present) throws Dbus.Error {
        if (present && bus.pair(Portal.NAME).equals(peers)) return;
        if (session != null) D.log("location: the location portal went");
        session = null; desktopFix = false;
        if (present && client != null && !desktop.equals("refused") && !manual(load())) openSession();
    }

    private void closeSession() {
        if (session == null) return;
        try { bus.call(Portal.NAME, session, "org.freedesktop.portal.Session", "Close", ""); } catch (Dbus.Error e) { D.warn("location: Close: " + e); }
        session = null; desktopFix = false;
        D.log("location: the session of the location portal closed");
    }

    /** a location of the desktop: to the provider unless the place set by hand is the location; a satellite receiver (GeoClue's Description) is noted for the world's next start */
    @SuppressWarnings("unchecked")
    private synchronized void fix(String s, Object props) {
        if (session == null || !session.equals(s)) return;
        Map<String, Object> l = (Map<String, Object>) props;
        if (!(l.get("Latitude") instanceof Double) || !(l.get("Longitude") instanceof Double)) return;
        desktop = "located"; desktopFix = true;
        Object d = l.get("Description");
        Map<String, String> m = load();
        if (d instanceof String && ((String) d).startsWith("GPS ") && !on(m, "gnss")) {
            try { m = read(); m.put("gnss", "1"); save(m); } catch (IOException e) { D.warn("location: " + FILE + ": " + e); }
            D.log("location: the desktop's location comes from a satellite receiver (" + d + "): GPS from the world's next start");
        }
        if (client == null || manual(m)) return;
        Bundle b = new Bundle();
        b.putDouble("latitude", (Double) l.get("Latitude"));
        b.putDouble("longitude", (Double) l.get("Longitude"));
        double acc = l.get("Accuracy") instanceof Double ? (Double) l.get("Accuracy") : 0;
        b.putFloat("accuracy", (float) acc);
        if (l.get("Altitude") instanceof Double && (Double) l.get("Altitude") != -Double.MAX_VALUE) b.putDouble("altitude", (Double) l.get("Altitude"));
        if (l.get("Speed") instanceof Double && (Double) l.get("Speed") >= 0) b.putFloat("speed", ((Double) l.get("Speed")).floatValue());
        if (l.get("Heading") instanceof Double && (Double) l.get("Heading") >= 0) b.putFloat("bearing", ((Double) l.get("Heading")).floatValue());
        long t = System.currentTimeMillis();
        if (l.get("Timestamp") instanceof Object[]) { Object[] ts = (Object[]) l.get("Timestamp"); t = ((Number) ts[0]).longValue() * 1000 + ((Number) ts[1]).longValue() / 1000; }
        b.putLong("time", t);
        D.log(String.format("location: a location of the desktop (accuracy %.0f m)", acc));
        send(b);
    }

}

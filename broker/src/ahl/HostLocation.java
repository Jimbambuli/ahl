package ahl;

import android.os.Bundle;
import android.os.Message;
import android.os.Messenger;
import android.os.RemoteException;
import android.os.SystemClock;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.nio.file.StandardCopyOption;
import java.util.HashMap;
import java.util.Map;
import java.util.TreeMap;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;

/**
 * The location of the world's network provider (AHL 8.3 §8 Hardware: GeoClue; decision F-R26 of 19.12.2026), which is AHL
 * Settings' (the overlay's config_networkLocationProviderPackageName): AHL Settings' provider asks the broker for locations
 * (AppConfig: location watch) and reports what it gets. Which location:
 The user's choice in AHL Settings, one of three (owner's decision of 19.12.2026):
 * <ul>
 * <li>desktop (the default): the desktop's location, GeoClue's through xdg-desktop-portal's location portal (a session while
 *     the provider wants locations, exact accuracy asked; the portal lowers it to what the user allowed, and asks a Flatpak's
 *     user at the first use), each location as it comes, with GeoClue's accuracy; the place set by hand while the desktop gives
 *     none (no portal or GeoClue, the desktop's no, no location within {@link #WAIT_MS} of the session's start). A GPS only
 *     where the desktop has a satellite receiver (below);
 * <li>manual: the place set by hand alone, with its accuracy; no GPS at all, not the desktop's receiver either, so that the
 *     network's place and the GPS's never differ;
 * <li>gps: the place set by hand for both providers: the network provider's with its accuracy, the GPS's (the GNSS HAL's
 *     location helper, native/location.c) with its altitude and a receiver's accuracy.
 * </ul>
 * Without a place and a location of the desktop: no location, as a network provider without a fix.
 * Kept in /data/system/ahl-location ("KEY VALUE" lines: lat, lon, alt, acc, mode, gnss), per world; device-world.sh reads
 * mode and gnss at the world's start (the feature android.hardware.location.gps and the GNSS HAL: mode gps, or mode desktop
 * with gnss), the location helper of the GNSS HAL the place and the mode. gnss is set here, never by the user: a location of the desktop that GeoClue
 * made of a satellite receiver's sentences (its Description "GPS GGA", "GPS RMC" or "GPS GGA+RMC": gclue-location.c,
 * gclue_location_create_from_nmeas, of the sources modem GPS and NMEA alone) shows the desktop has one; with the world's next
 * start its GPS provider reports the desktop's satellite locations (owner's decision F-R26 (b)). The place never in a log.
 */
final class HostLocation {
    static final Path FILE = Paths.get("/data/system/ahl-location");
    private static final String LOCATION = "org.freedesktop.portal.Location";
    /** how long a session of the portal may go without a location before the place set by hand is used meanwhile */
    static final long WAIT_MS = 30_000;
    static final float DEFAULT_ACCURACY = 1000;

    private static final HostLocation I = new HostLocation();
    private final ScheduledExecutorService timer = Executors.newSingleThreadScheduledExecutor(r -> { Thread t = new Thread(r, "location"); t.setDaemon(true); return t; });
    private Messenger client;          // AHL Settings' provider (null: no location wanted)
    private long interval;             // its interval, ms
    private ScheduledFuture<?> tick;
    private Dbus bus;
    private String session;            // the portal's session (null: none)
    private int fixSub, tokens;
    private long sessionStart;         // elapsedRealtime of the session's start
    private boolean desktopFix;        // the session gave a location
    private String desktop = "unknown";   // the desktop's location: unknown, none (no portal or GeoClue), refused, located

    // ---- what is kept

    static synchronized Map<String, String> load() {
        Map<String, String> m = new TreeMap<>();
        try {
            if (Files.exists(FILE)) for (String l : Files.readAllLines(FILE)) { String[] f = l.split(" ", 2); if (f.length == 2) m.put(f[0], f[1]); }
        } catch (IOException e) { D.warn("location: " + FILE + ": " + e); }
        return m;
    }
    private static synchronized void save(Map<String, String> m) {
        StringBuilder sb = new StringBuilder();
        for (Map.Entry<String, String> e : m.entrySet()) sb.append(e.getKey()).append(' ').append(e.getValue()).append('\n');
        try {
            Path t = Paths.get(FILE + ".tmp");
            Files.createDirectories(FILE.getParent());
            Files.write(t, sb.toString().getBytes(StandardCharsets.UTF_8));
            Files.move(t, FILE, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
        } catch (IOException e) { D.warn("location: " + FILE + " not written: " + e); }
    }
    private static boolean set(Map<String, String> m) { return m.containsKey("lat") && m.containsKey("lon"); }
    private static boolean on(Map<String, String> m, String k) { return "1".equals(m.get(k)); }
    private static String mode(Map<String, String> m) { String v = m.get("mode"); return "manual".equals(v) || "gps".equals(v) ? v : "desktop"; }
    /** the place set by hand alone is the location (modes manual and gps), not the desktop's */
    private static boolean manual(Map<String, String> m) { return !mode(m).equals("desktop"); }

    // ---- AppConfig: location get | put | watch (AHL Settings alone)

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

    /** a number of put's extras: AHL Settings' are numbers, the shell's (box.sh am config) strings */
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
        Map<String, String> m = load();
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

    // ---- the provider's requests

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

    /** the source as m says: the place set by hand alone (no session of the portal), else the desktop's with the place
     *  meanwhile; the tick reports the place at the provider's interval */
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
        boolean waiting = session != null && !desktopFix && SystemClock.elapsedRealtime() - sessionStart < WAIT_MS;
        if (!desktopFix && !waiting && set(m)) send(place(m));   // the desktop gives none (yet)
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

    // ---- the desktop's: the location portal

    private void openSession() {
        if (session != null) return;
        try {
            if (bus == null) {
                bus = Dbus.session();
                fixSub = bus.subscribe(Portal.NAME, Portal.PATH, LOCATION, "LocationUpdated", (p, i, mb, a) -> fix((String) a[0], a[1]));
                bus.watch(Portal.NAME, false, present -> { synchronized (this) { if (!present && session != null) { D.log("location: the location portal went"); session = null; desktopFix = false; } } });
            }
        } catch (Dbus.Error e) { D.warn("location: no session bus: " + e); desktop = "none"; return; }
        String token = "ahlloc" + ++tokens;
        Map<String, Object> o = new HashMap<>();
        o.put("session_handle_token", new Dbus.Var("s", token));
        o.put("distance-threshold", new Dbus.Var("u", 0));
        o.put("time-threshold", new Dbus.Var("u", (int) (interval / 1000)));   // GeoClue's: seconds
        o.put("accuracy", new Dbus.Var("u", 5));                                // exact
        try { session = (String) bus.call(Portal.NAME, Portal.PATH, LOCATION, "CreateSession", "a{sv}", o)[0]; }
        catch (Dbus.Error e) {   // no portal, or the desktop's location services off (the portal's lockdown: not allowed)
            desktop = "org.freedesktop.portal.Error.NotAllowed".equals(e.name) ? "refused" : "none";
            D.warn("location: CreateSession: " + e);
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
        } catch (Dbus.Error e) { D.warn("location: Start: " + e); desktop = "none"; closeSession(); }
        D.log("location: a session of the location portal (interval " + interval + " ms)");
    }

    private void closeSession() {
        if (session == null) return;
        try { bus.call(Portal.NAME, session, "org.freedesktop.portal.Session", "Close", ""); } catch (Dbus.Error e) { D.warn("location: Close: " + e); }
        session = null; desktopFix = false;
        D.log("location: the session of the location portal closed");
    }

    /** a location of the desktop's: to the provider unless the place set by hand is the location; a satellite receiver's
     *  (GeoClue's Description) is noted for the world's next start */
    @SuppressWarnings("unchecked")
    private synchronized void fix(String s, Object props) {
        if (session == null || !session.equals(s)) return;
        Map<String, Object> l = (Map<String, Object>) props;
        if (!(l.get("Latitude") instanceof Double) || !(l.get("Longitude") instanceof Double)) return;
        desktop = "located"; desktopFix = true;
        Object d = l.get("Description");
        Map<String, String> m = load();
        if (d instanceof String && ((String) d).startsWith("GPS ") && !on(m, "gnss")) {
            m.put("gnss", "1"); save(m);
            D.log("location: the desktop's location comes from a satellite receiver (" + d + "): GPS from the world's next start");
        }
        if (client == null || manual(m)) return;
        Bundle b = new Bundle();
        b.putDouble("latitude", (Double) l.get("Latitude"));
        b.putDouble("longitude", (Double) l.get("Longitude"));
        double acc = l.get("Accuracy") instanceof Double ? (Double) l.get("Accuracy") : 0;
        b.putFloat("accuracy", (float) acc);
        if (l.get("Altitude") instanceof Double && (Double) l.get("Altitude") != -Double.MAX_VALUE) b.putDouble("altitude", (Double) l.get("Altitude"));   // GeoClue's unknown: -G_MAXDOUBLE
        if (l.get("Speed") instanceof Double && (Double) l.get("Speed") >= 0) b.putFloat("speed", ((Double) l.get("Speed")).floatValue());   // unknown: -1
        if (l.get("Heading") instanceof Double && (Double) l.get("Heading") >= 0) b.putFloat("bearing", ((Double) l.get("Heading")).floatValue());
        long t = System.currentTimeMillis();
        if (l.get("Timestamp") instanceof Object[]) { Object[] ts = (Object[]) l.get("Timestamp"); t = ((Number) ts[0]).longValue() * 1000 + ((Number) ts[1]).longValue() / 1000; }
        b.putLong("time", t);
        D.log(String.format("location: a location of the desktop (accuracy %.0f m)", acc));   // never the place itself
        send(b);
    }

}

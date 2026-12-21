package ahl;

import android.media.projection.IMediaProjectionManager;
import android.media.projection.IMediaProjectionWatcherCallback;
import android.media.projection.MediaProjectionInfo;
import android.media.projection.StopReason;
import android.os.Bundle;
import android.os.ResultReceiver;
import android.os.ServiceManager;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ScheduledThreadPoolExecutor;
import java.util.concurrent.TimeUnit;

/**
 * The desktop's consent to an app's screen capture (owner's decision 18.12.2026, G15; AHL 8.3 §8: Android's permission plus
 * the desktop's consent). After the yes in Android's dialog (AhlDesktopFiles' DesktopScreenCast, AOSP's MediaProjection
 * consent; AppConfig "desktop screencast" {package, result}) the desktop's ScreenCast portal is asked: CreateSession,
 * SelectSources (one monitor), Start (the desktop's dialog). Its answer goes back to the dialog (result 0: yes, 1: no), which
 * only then gives the app the projection. The projection's source is Android's display (AOSP's: the app's virtual display
 * mirrors it); the portal's stream is not used. Its session is the desktop's record of the sharing (its indicator, its
 * stop): held while the projection runs and closed when it ends (MediaProjectionManagerService's watcher: onStop), when it
 * has not started within the time of its token (5 min, MediaProjectionManagerService) or with the next consent. The
 * desktop's end of the sharing (the session's Closed) stops the projection (StopReason STOP_PRIVACY_CHIP, as the system's
 * indicator does). One at a time, as MediaProjectionManagerService has one projection.
 */
final class DesktopScreenCast {
    static final String SC = "org.freedesktop.portal.ScreenCast", SESSION = "org.freedesktop.portal.Session";
    private static final long START_MS = 5 * 60_000L + 10_000L;   // the token's time (MediaProjectionManagerService) and a little
    private static final ScheduledThreadPoolExecutor TIMER = new ScheduledThreadPoolExecutor(1, r -> { Thread t = new Thread(r, "screencast"); t.setDaemon(true); return t; });
    static { TIMER.setKeepAliveTime(10, TimeUnit.SECONDS); TIMER.allowCoreThreadTimeOut(true); }

    /** a portal session: of the consent being asked, or held for its projection */
    private static final class Held {
        final Dbus bus; final String pkg; String session; boolean granted, started, closed;
        Held(Dbus bus, String pkg) { this.bus = bus; this.pkg = pkg; }
    }
    private static Held held;
    private static IMediaProjectionManager service;

    static void request(Bundle x, int uid) {
        String pkg = x == null ? null : x.getString("package");
        ResultReceiver r = x == null ? null : x.getParcelable("result", ResultReceiver.class);
        if (pkg == null || r == null) throw new IllegalArgumentException("desktop screencast: package and result");
        Thread t = new Thread(() -> ask(pkg, r), "desktop-screencast");
        t.setDaemon(true);
        t.start();
    }

    private static void ask(String pkg, ResultReceiver r) {
        Held h;
        try {
            watch();
            h = new Held(Dbus.session(), pkg);
        } catch (Throwable e) { D.warn("broker: screen cast for " + pkg + ": " + e); r.send(1, null); return; }
        synchronized (DesktopScreenCast.class) {
            if (held != null) close(held, "the next consent");
            held = h;
        }
        D.log("broker: screen cast for " + pkg + ": the desktop asked (ScreenCast)");
        try {
            Map<String, Object> o = new HashMap<>();
            o.put("session_handle_token", "ahlcast" + android.os.SystemClock.elapsedRealtimeNanos());
            Portal.request(h.bus, SC, "CreateSession", "a{sv}", new Object[0], o, (code, res) -> {
                Object s = res == null ? null : res.get("session_handle");
                if (code != 0 || !(s instanceof String)) { answer(h, r, "CreateSession " + code); return; }
                synchronized (DesktopScreenCast.class) { h.session = (String) s; }
                h.bus.subscribe(Portal.NAME, h.session, SESSION, "Closed", (path, itf, m, a) -> ended(h));
                Map<String, Object> so = new HashMap<>();
                so.put("types", new Dbus.Var("u", 1));   // a monitor: the source a mirror of a display stands for
                so.put("multiple", false);
                Portal.request(h.bus, SC, "SelectSources", "oa{sv}", new Object[] {h.session}, so, (c2, r2) -> {
                    if (c2 != 0) { answer(h, r, "SelectSources " + c2); return; }
                    Portal.request(h.bus, SC, "Start", "osa{sv}", new Object[] {h.session, ""}, new HashMap<>(), (c3, r3) -> {
                        boolean yes = c3 == 0 && r3 != null && r3.get("streams") instanceof List && !((List<?>) r3.get("streams")).isEmpty();
                        answer(h, r, yes ? null : "Start " + c3);
                    });
                });
            });
        } catch (Dbus.Error e) { answer(h, r, e.toString()); }
    }

    /** the desktop's answer to the dialog: no (why) or yes (null); a yes is held for the projection */
    private static void answer(Held h, ResultReceiver r, String no) {
        synchronized (DesktopScreenCast.class) {
            if (no == null && !h.closed && held == h) {
                h.granted = true;
                D.log("broker: screen cast for " + h.pkg + ": the desktop said yes");
                TIMER.schedule(() -> { synchronized (DesktopScreenCast.class) { if (!h.started) close(h, "its projection did not start"); } }, START_MS, TimeUnit.MILLISECONDS);
                r.send(0, null);
                return;
            }
            D.log("broker: screen cast for " + h.pkg + ": the desktop said no (" + (no != null ? no : "ended") + ")");
            close(h, null);
        }
        r.send(1, null);
    }

    /** the desktop ended the sharing (its session's Closed): the projection stops */
    private static void ended(Held h) {
        boolean stop;
        synchronized (DesktopScreenCast.class) {
            if (h.closed) return;
            h.closed = true;
            stop = h.started;
            // a yes whose projection has not started yet: it is stopped when it starts (the watcher's onStart)
            if (held == h && (stop || !h.granted)) held = null;
            h.bus.close();
        }
        D.log("broker: screen cast for " + h.pkg + ": the desktop ended the sharing" + (stop ? ": the projection stops" : ""));
        if (!stop) return;
        // the active projection is this consent's (the watcher: its start; another one's start ended this session before)
        try { service.stopActiveProjection(StopReason.STOP_PRIVACY_CHIP); }
        catch (Exception e) { D.warn("broker: screen cast: stop: " + e); }
    }

    /** the session closed and its connection (why: logged) */
    private static void close(Held h, String why) {
        if (held == h) held = null;
        if (h.closed) return;
        h.closed = true;
        if (why != null) D.log("broker: screen cast for " + h.pkg + ": the desktop's session closed: " + why);
        if (h.session != null) try { h.bus.call(Portal.NAME, h.session, SESSION, "Close", ""); } catch (Dbus.Error e) { D.warn("broker: screen cast: Close: " + e); }
        h.bus.close();
    }

    /** MediaProjectionManagerService's watcher, once: the projection of the held consent starts and ends */
    private static synchronized void watch() throws android.os.RemoteException {
        if (service != null) return;
        IMediaProjectionManager s = IMediaProjectionManager.Stub.asInterface(ServiceManager.getService(android.content.Context.MEDIA_PROJECTION_SERVICE));
        s.addCallback(new IMediaProjectionWatcherCallback.Stub() {
            @Override public void onStart(MediaProjectionInfo i) {
                boolean stop = false;
                synchronized (DesktopScreenCast.class) {
                    if (held != null && held.granted && held.pkg.equals(i.getPackageName())) {
                        held.started = true;
                        if (held.closed) { stop = true; held = null; }   // the desktop ended the sharing before it started
                    }
                }
                if (stop) {
                    D.log("broker: screen cast for " + i.getPackageName() + ": the projection starts after the desktop ended the sharing: it stops");
                    try { service.stopActiveProjection(StopReason.STOP_PRIVACY_CHIP); }
                    catch (Exception e) { D.warn("broker: screen cast: stop: " + e); }
                }
            }
            @Override public void onStop(MediaProjectionInfo i) {
                synchronized (DesktopScreenCast.class) { if (held != null && held.started && held.pkg.equals(i.getPackageName())) close(held, "the projection ended"); }
            }
            @Override public void onRecordingSessionSet(MediaProjectionInfo i, android.view.ContentRecordingSession s) { }
            @Override public void onMediaProjectionEvent(android.media.projection.MediaProjectionEvent e, MediaProjectionInfo i, android.view.ContentRecordingSession s) { }
        });
        service = s;
    }
}

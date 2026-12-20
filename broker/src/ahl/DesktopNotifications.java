package ahl;

import android.app.ActivityOptions;
import android.app.Notification;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.ComponentName;
import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.drawable.Drawable;
import android.os.Handler;
import android.os.SystemClock;
import android.os.UserHandle;
import android.service.notification.NotificationListenerService;
import android.service.notification.NotificationStats;
import android.service.notification.StatusBarNotification;
import com.android.internal.statusbar.IStatusBarService;
import com.android.internal.statusbar.NotificationVisibility;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * SystemUI's notification side with the desktop's notification service as its surface (AHL 8.3 §7: only the parts of SystemUI
 * that are needed, no Android status bar; §8 Desktop). As SystemUI's NotificationListener, a NotificationListenerService
 * registered with NotificationManagerService as the system's (registerAsSystemService; NMS allows it to the system only) hears
 * every notification NMS posts and removes; the desktop shows them and the user's answers go back the way SystemUI sends them:
 * <ul>
 * <li>Shown: title, text (the big text where there is one), the large icon or else the app's icon, the app's name and desktop
 *     entry (natively), the notification's actions as buttons. NMS's importance as the desktop's urgency (min and low: low,
 *     default: normal, high: high). Not shown, as SystemUI shows none of them in its list: group summaries (the desktop has no
 *     groups: their children are shown), notifications of a suspended package, those Do Not Disturb hides from the list.
 *     Actions that need the user's text (RemoteInput: the desktop's notification service has no reply field) and contextual
 *     ones are not offered.</li>
 * <li>A click on it: its contentIntent sent as SystemUI sends it (StatusBarNotificationActivityStarter: from the system, a
 *     background activity start allowed, source TYPE_NOTIFICATION), then IStatusBarService.onNotificationClick (NMS cancels it
 *     when it auto-cancels). An action: its PendingIntent, then onNotificationActionClick. Both only for a notification this
 *     side showed, with the PendingIntents of that notification.</li>
 * <li>Dismissed by the user on the desktop: onNotificationClear (NMS keeps notifications that cannot be cleared). Removed in
 *     NMS (cancelled by the app, clicked, the package gone): removed on the desktop.</li>
 * </ul>
 * The desktop's side: natively the session bus's org.freedesktop.Notifications; in the Flatpak, whose bus rights have no such
 * name, the Notification portal (org.freedesktop.portal.Notification). The portal names the Flatpak, not the Android app, and
 * tells no dismissal (its version 2 has no such signal): there a notification dismissed on the desktop stays in NMS.
 * The broker's end (DeviceLife) takes its notifications off the desktop: NMS's end with it ends them.
 * The text toasts of StatusBarManagerService's bar (DesktopStatusBar) use the same desktop side (post, close) from a thread of
 * their own: a toast is not held up by the notifications waiting before it (CtsNotificationTestCases' pressure apps post
 * hundreds), as SystemUI's ToastUI does not wait for its notification list.
 */
final class DesktopNotifications extends NotificationListenerService {
    static final String SERVICE = "org.freedesktop.Notifications", PATH = "/org/freedesktop/Notifications";
    static final String PORTAL_ITF = "org.freedesktop.portal.Notification";
    static final boolean PORTAL = Dbus.FLATPAK;
    /** desktop urgency */
    static final int LOW = 0, NORMAL = 1, HIGH = 2;
    static final int ICON_PX = 128;

    /** What the desktop shows for a notification and what its answers may do. */
    static final class Shown {
        final String id, key, pkg; final int user;
        final PendingIntent content;
        final Map<String, Integer> actions = new HashMap<>();   // the desktop's action name -> index in Notification.actions
        final Notification.Action[] all;
        final int rank, count;
        Shown(String id, String key, String pkg, int user, PendingIntent content, Notification.Action[] all, int rank, int count) {
            this.id = id; this.key = key; this.pkg = pkg; this.user = user; this.content = content; this.all = all; this.rank = rank; this.count = count;
        }
    }

    static Handler handler;   // all desktop calls, in order, on "desktop notifications"
    private static Context ctx;
    private static IStatusBarService bar;
    private static final Map<String, Shown> BY_ID = new HashMap<>(), BY_KEY = new HashMap<>();   // only on handler
    private static Dbus bus;   // the notifications' and the toasts' thread: bus(), post and close are synchronized
    private static int portalIds;
    private static boolean noService;   // logged once

    /** Step desktopnotify (data/system-services.txt): the listener, as SystemUI registers its own, and the status bar. */
    static void start(Context sys) throws Exception {
        ctx = sys;
        android.os.HandlerThread t = new android.os.HandlerThread("desktop notifications");
        t.start();
        handler = t.getThreadHandler();
        bar = IStatusBarService.Stub.asInterface(android.os.ServiceManager.getService(Context.STATUS_BAR_SERVICE));
        new DesktopNotifications().registerAsSystemService(sys, new ComponentName(sys.getPackageName(), DesktopNotifications.class.getName()), UserHandle.USER_ALL);
        DesktopStatusBar.register(sys, bar);
    }

    // ---- NotificationManagerService's side (its calls arrive on the main looper: registerAsSystemService)
    @Override public void onListenerConnected() {
        StatusBarNotification[] active = getActiveNotifications();
        RankingMap rm = getCurrentRanking();
        if (active != null) for (StatusBarNotification sbn : active) onNotificationPosted(sbn, rm);
    }
    @Override public void onNotificationPosted(StatusBarNotification sbn, RankingMap rm) {
        Ranking r = new Ranking();
        boolean ranked = rm != null && rm.getRanking(sbn.getKey(), r);
        String why = ranked ? hidden(sbn, r) : "no ranking";
        if (why != null) { handler.post(() -> removed(sbn.getKey(), "not shown: " + why)); return; }   // an update may hide one shown before
        int rank = r.getRank(), count = rm.getOrderedKeys().length, importance = r.getImportance();
        handler.post(() -> show(sbn, rank, count, importance));
    }
    @Override public void onNotificationRemoved(StatusBarNotification sbn, RankingMap rm, int reason) {
        handler.post(() -> removed(sbn.getKey(), "removed, reason " + reason));
    }

    /** Why SystemUI's list would not show it (null: shown) */
    private static String hidden(StatusBarNotification sbn, Ranking r) {
        if (r.getImportance() < NotificationManager.IMPORTANCE_MIN) return "blocked";
        if (sbn.getNotification().isGroupSummary()) return "a group summary";
        if (r.isSuspended()) return "its package is suspended";
        if ((r.getSuppressedVisualEffects() & NotificationManager.Policy.SUPPRESSED_EFFECT_NOTIFICATION_LIST) != 0) return "Do Not Disturb";
        return null;
    }

    private static void show(StatusBarNotification sbn, int rank, int count, int importance) {
        Notification n = sbn.getNotification();
        String pkg = sbn.getPackageName();
        Context pc = packageContext(pkg, sbn.getUser());
        CharSequence label = label(pc, pkg);
        CharSequence title = n.extras.getCharSequence(Notification.EXTRA_TITLE), big = n.extras.getCharSequence(Notification.EXTRA_BIG_TEXT);
        CharSequence text = big != null ? big : n.extras.getCharSequence(Notification.EXTRA_TEXT);
        if (empty(title) && empty(text)) title = label;   // only custom views: the app's name, as their header has it
        Drawable icon = null;
        try { icon = n.getLargeIcon() != null ? n.getLargeIcon().loadDrawable(pc) : pc.getPackageManager().getApplicationIcon(pkg); }
        catch (Exception e) { D.warn("broker: notification icon of " + pkg + ": " + e); }
        List<String[]> buttons = new ArrayList<>();
        Notification.Action[] all = n.actions;
        Map<String, Integer> actions = new HashMap<>();
        if (all != null) for (int i = 0; i < all.length; i++) {
            Notification.Action a = all[i];
            if (a == null || a.actionIntent == null || a.isContextual() || (a.getRemoteInputs() != null && a.getRemoteInputs().length > 0)) continue;
            String name = "action" + i;
            actions.put(name, i);
            buttons.add(new String[] {name, String.valueOf(a.title)});
        }
        int urgency = importance <= NotificationManager.IMPORTANCE_LOW ? LOW : importance >= NotificationManager.IMPORTANCE_HIGH ? HIGH : NORMAL;
        Shown old = BY_KEY.get(sbn.getKey());
        String id = post(old == null ? null : old.id, pkg, label, title, text, bitmap(icon), urgency, n.contentIntent != null, buttons,
                false, !sbn.isClearable(), (n.flags & Notification.FLAG_AUTO_CANCEL) == 0);
        if (id == null) return;
        if (old != null) BY_ID.remove(old.id);
        Shown s = new Shown(id, sbn.getKey(), pkg, sbn.getUserId(), n.contentIntent, all, rank, count);
        s.actions.putAll(actions);
        BY_KEY.put(s.key, s); BY_ID.put(id, s);
        D.log("broker: desktop notification " + id + " for " + s.key + (old != null ? " (update)" : ""));
    }

    private static void removed(String key, String why) {
        Shown s = BY_KEY.remove(key);
        if (s == null) return;
        BY_ID.remove(s.id);
        close(s.id);
        D.log("broker: desktop notification " + s.id + " of " + key + " closed: " + why);
    }

    // ---- the desktop's answers (on handler)
    private static void invoked(String id, String action) {
        Shown s = BY_ID.get(id);
        if (s == null) { D.warn("broker: desktop notification " + id + ": action " + action + " of none shown here, ignored"); return; }
        NotificationVisibility nv = NotificationVisibility.obtain(s.key, s.rank, s.count, true);
        try {
            if (action.equals("default")) {
                if (s.content == null) return;
                send(s.content);
                bar.onNotificationClick(s.key, nv);
                D.log("broker: desktop notification " + id + " clicked: " + s.key);
                return;
            }
            Integer i = s.actions.get(action);
            if (i == null) { D.warn("broker: desktop notification " + id + ": no action " + action + ", ignored"); return; }
            send(s.all[i].actionIntent);
            bar.onNotificationActionClick(s.key, i, s.all[i], nv, false);
            D.log("broker: desktop notification " + id + " action " + i + ": " + s.key);
        } catch (Exception e) { D.warn("broker: desktop notification " + id + " " + action + ": " + e); }
        finally { nv.recycle(); }
    }
    private static void dismissed(String id) {
        Shown s = BY_ID.remove(id);
        if (s == null) return;   // a toast, or one closed meanwhile
        BY_KEY.remove(s.key);
        NotificationVisibility nv = NotificationVisibility.obtain(s.key, s.rank, s.count, true);
        try {
            bar.onNotificationClear(s.pkg, s.user, s.key, NotificationStats.DISMISSAL_SHADE, NotificationStats.DISMISS_SENTIMENT_NEUTRAL, nv, false);
            D.log("broker: desktop notification " + id + " dismissed by the user: " + s.key);
        } catch (Exception e) { D.warn("broker: desktop notification " + id + " dismissed: " + e); }
        finally { nv.recycle(); }
    }
    /** as SystemUI (CentralSurfaces.getActivityOptions): from the system, which may start the activity from the background */
    private static void send(PendingIntent pi) throws PendingIntent.CanceledException {
        ActivityOptions o = ActivityOptions.makeBasic();
        o.setSplashScreenStyle(android.window.SplashScreen.SPLASH_SCREEN_STYLE_SOLID_COLOR);
        o.setSourceInfo(ActivityOptions.SourceInfo.TYPE_NOTIFICATION, SystemClock.uptimeMillis());
        o.setPendingIntentBackgroundActivityStartMode(ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED);
        pi.send(ctx, 0, null, null, null, null, o.toBundle());
    }

    // ---- the desktop's notification service (on handler)
    /**
     * Shows or replaces (replace: its id) one; returns its id, null if the desktop has no notification service. transientHint:
     * not kept in the desktop's list (a toast); persistent: the user cannot dismiss it; resident: an action does not remove it.
     */
    static synchronized String post(String replace, String pkg, CharSequence app, CharSequence title, CharSequence body, Bitmap image, int urgency,
            boolean click, List<String[]> buttons, boolean transientHint, boolean persistent, boolean resident) {
        try {
            Dbus b = bus();
            if (PORTAL) {
                String id = replace != null ? replace : "ahl" + (++portalIds);
                Map<String, Object> o = new HashMap<>();
                o.put("title", str(title));
                if (!empty(body)) o.put("body", str(body));
                if (image != null) o.put("icon", new Dbus.Var("(sv)", new Object[] {"bytes", new Dbus.Var("ay", png(image))}));
                o.put("priority", urgency == LOW ? "low" : urgency == HIGH ? "high" : "normal");
                if (click) o.put("default-action", "default");
                List<Object> bl = new ArrayList<>();
                for (String[] a : buttons) { Map<String, Object> m = new HashMap<>(); m.put("label", a[1]); m.put("action", a[0]); bl.add(m); }
                if (!bl.isEmpty()) o.put("buttons", new Dbus.Var("aa{sv}", bl));
                List<String> hints = new ArrayList<>();
                if (transientHint) hints.add("transient");
                if (persistent) hints.add("persistent");
                if (!hints.isEmpty()) o.put("display-hint", new Dbus.Var("as", hints));
                b.call(Portal.NAME, Portal.PATH, PORTAL_ITF, "AddNotification", "sa{sv}", id, o);
                return id;
            }
            List<String> actions = new ArrayList<>();
            if (click) { actions.add("default"); actions.add(str(app)); }
            for (String[] a : buttons) { actions.add(a[0]); actions.add(a[1]); }
            Map<String, Object> hints = new HashMap<>();
            hints.put("urgency", new Dbus.Var("y", (long) urgency));
            if (transientHint) hints.put("transient", true);
            if (resident) hints.put("resident", true);
            File data = DesktopEntries.data();
            if (pkg != null && data != null && DesktopEntries.entry(data, pkg).exists()) hints.put("desktop-entry", DesktopEntries.PREFIX + pkg);
            if (image != null) {
                java.nio.ByteBuffer px = java.nio.ByteBuffer.allocate(image.getByteCount());
                image.copyPixelsToBuffer(px);   // ARGB_8888 is R, G, B, A in memory: the hint's byte order
                hints.put("image-data", new Dbus.Var("(iiibiiay)", new Object[] {(long) image.getWidth(), (long) image.getHeight(),
                        (long) image.getRowBytes(), true, 8L, 4L, px.array()}));
            }
            Object[] r = b.call(SERVICE, PATH, SERVICE, "Notify", "susssasa{sv}i", str(app), replace != null ? Long.parseLong(replace) : 0L, "",
                    str(title), str(body), actions, hints, -1L);
            return String.valueOf(((Number) r[0]).longValue());
        } catch (Dbus.Error e) {
            closed(e);
            if (!noService) D.warn("broker: no desktop notification service: " + e.getMessage());
            noService = true;
            return null;
        }
    }
    static synchronized void close(String id) {
        try {
            if (PORTAL) bus().call(Portal.NAME, Portal.PATH, PORTAL_ITF, "RemoveNotification", "s", id);
            else bus().call(SERVICE, PATH, SERVICE, "CloseNotification", "u", Long.parseLong(id));
        } catch (Dbus.Error e) { closed(e); D.warn("broker: desktop notification " + id + " not closed: " + e.getMessage()); }
    }
    /** The broker ends (DeviceLife): its notifications leave the desktop, as NMS's end ends them; waits at most 2 s. */
    static void endAll() {
        if (handler == null) return;
        java.util.concurrent.CountDownLatch done = new java.util.concurrent.CountDownLatch(1);
        handler.post(() -> {
            for (String id : new ArrayList<>(BY_ID.keySet())) close(id);
            BY_ID.clear(); BY_KEY.clear();
            done.countDown();
        });
        try { done.await(2, java.util.concurrent.TimeUnit.SECONDS); } catch (InterruptedException e) { /* ends anyway */ }
    }

    /** The connection, opened with its signals: only those of the desktop's service (a match on its bus name: its owner). */
    private static synchronized Dbus bus() throws Dbus.Error {
        if (bus != null) return bus;
        Dbus b = Dbus.session();
        if (PORTAL) {
            b.subscribe(Portal.NAME, Portal.PATH, PORTAL_ITF, "ActionInvoked", (p, i, m, a) -> {
                String id = (String) a[0], action = (String) a[1];
                handler.post(() -> invoked(id, action));
            });
        } else {
            b.subscribe(SERVICE, PATH, SERVICE, "ActionInvoked", (p, i, m, a) -> {
                String id = String.valueOf(((Number) a[0]).longValue()), action = (String) a[1];
                handler.post(() -> invoked(id, action));
            });
            b.subscribe(SERVICE, PATH, SERVICE, "NotificationClosed", (p, i, m, a) -> {
                String id = String.valueOf(((Number) a[0]).longValue());
                long reason = ((Number) a[1]).longValue();
                if (reason == 2) handler.post(() -> dismissed(id));   // 2: dismissed by the user; expired (1) or closed by us (3): a
                // notification stays in NMS, as one that left SystemUI's heads-up view stays in its list
            });
        }
        bus = b;
        return b;
    }
    private static synchronized void closed(Dbus.Error e) {
        if (bus != null && (e.name.contains("Disconnected") || String.valueOf(e.getMessage()).contains("is closed"))) { bus.close(); bus = null; }
    }

    // ---- helpers
    static Context packageContext(String pkg, UserHandle user) {
        try { return ctx.createPackageContextAsUser(pkg, 0, user); } catch (Exception e) { return ctx; }
    }
    static CharSequence label(Context pc, String pkg) {
        try { return pc.getPackageManager().getApplicationLabel(pc.getPackageManager().getApplicationInfo(pkg, 0)); }
        catch (Exception e) { return pkg; }
    }
    private static boolean empty(CharSequence s) { return s == null || s.length() == 0; }
    private static String str(CharSequence s) { return s == null ? "" : s.toString(); }
    static Bitmap bitmap(Drawable d) {
        if (d == null) return null;
        Bitmap b = Bitmap.createBitmap(ICON_PX, ICON_PX, Bitmap.Config.ARGB_8888);
        d.setBounds(0, 0, ICON_PX, ICON_PX);
        d.draw(new Canvas(b));
        return b;
    }
    private static byte[] png(Bitmap b) {
        ByteArrayOutputStream o = new ByteArrayOutputStream();
        b.compress(Bitmap.CompressFormat.PNG, 100, o);
        return o.toByteArray();
    }
}

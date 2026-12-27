package ahl;

import android.app.ActivityOptions;
import android.app.Notification;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.ComponentName;
import android.content.Context;
import android.graphics.Bitmap;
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

/** SystemUI's notification side with the desktop's notification service as its surface: a NotificationListenerService registered as the system's, as SystemUI's NotificationListener, with no Android status bar. */
final class DesktopNotifications extends NotificationListenerService {
    static final String SERVICE = "org.freedesktop.Notifications", PATH = "/org/freedesktop/Notifications";
    static final String PORTAL_ITF = "org.freedesktop.portal.Notification";
    static final boolean PORTAL = Dbus.FLATPAK;
    static final int LOW = 0, NORMAL = 1, HIGH = 2, URGENT = 3;
    static final int ICON_PX = 128;

    static final class Shown {
        final String id, key, pkg; final int user;
        final PendingIntent content;
        final Map<String, Integer> actions = new HashMap<>();
        final Notification.Action[] all;
        final int rank, count;
        Runnable ring;
        Shown(String id, String key, String pkg, int user, PendingIntent content, Notification.Action[] all, int rank, int count) {
            this.id = id; this.key = key; this.pkg = pkg; this.user = user; this.content = content; this.all = all; this.rank = rank; this.count = count;
        }
    }

    static Handler handler;
    private static Context ctx;
    private static IStatusBarService bar;
    private static final Map<String, Shown> BY_ID = new HashMap<>(), BY_KEY = new HashMap<>();
    private static Dbus bus;
    private static int portalIds;
    private static boolean noService;

    static void start(Context sys) throws Exception {
        ctx = sys;
        android.os.HandlerThread t = new android.os.HandlerThread("desktop notifications");
        t.start();
        handler = t.getThreadHandler();
        bar = IStatusBarService.Stub.asInterface(android.os.ServiceManager.getService(Context.STATUS_BAR_SERVICE));
        DesktopSounds.start(sys);
        new DesktopNotifications().registerAsSystemService(sys, new ComponentName(sys.getPackageName(), DesktopNotifications.class.getName()), UserHandle.USER_ALL);
        DesktopStatusBar.register(sys, bar);
    }

    @Override public void onListenerConnected() {
        StatusBarNotification[] active = getActiveNotifications();
        RankingMap rm = getCurrentRanking();
        if (active != null) for (StatusBarNotification sbn : active) onNotificationPosted(sbn, rm);
    }
    @Override public void onNotificationPosted(StatusBarNotification sbn, RankingMap rm) {
        Ranking r = new Ranking();
        boolean ranked = rm != null && rm.getRanking(sbn.getKey(), r);
        String why = ranked ? hidden(sbn, r) : "no ranking";
        if (why != null) {
            // a group that alerts with its summary (GROUP_ALERT_SUMMARY), which the desktop does not show: a child's sound
            DesktopSounds.Sound s = ranked && sbn.getNotification().isGroupSummary() ? DesktopSounds.of(sbn.getKey(), r.getLastAudiblyAlertedMillis()) : null;
            post(sbn.getKey(), () -> { removed(sbn.getKey(), "not shown: " + why); if (s != null) summary(sbn.getGroupKey(), s); });
            return;
        }
        int rank = r.getRank(), count = rm.getOrderedKeys().length, importance = r.getImportance();
        boolean full = fullScreen(sbn, r);
        DesktopSounds.Sound sound = DesktopSounds.of(sbn.getKey(), r.getLastAudiblyAlertedMillis());
        post(sbn.getKey(), () -> { shown(sbn, rank, count, importance, sound); if (full) ask(sbn); });
    }
    @Override public void onNotificationRemoved(StatusBarNotification sbn, RankingMap rm, int reason) {
        post(sbn.getKey(), () -> removed(sbn.getKey(), "removed, reason " + reason));
    }

    /** On the handler; an app's notification that fails there is that one's failure, whatever the error. */
    private static void post(String key, Runnable r) {
        handler.post(() -> { try { r.run(); } catch (Throwable e) { D.warn("broker: desktop notification for " + key + ": " + android.util.Log.getStackTraceString(e)); } });
    }

    private static String hidden(StatusBarNotification sbn, Ranking r) {
        if (r.getImportance() < NotificationManager.IMPORTANCE_MIN) return "blocked";
        if (sbn.getNotification().isGroupSummary()) return "a group summary";
        if (r.isSuspended()) return "its package is suspended";
        if ((r.getSuppressedVisualEffects() & NotificationManager.Policy.SUPPRESSED_EFFECT_NOTIFICATION_LIST) != 0) return "Do Not Disturb";
        return null;
    }

    /** Whether its full-screen intent may start, as SystemUI's FullScreenIntentDecisionProvider decides before it looks at the display. */
    private static boolean fullScreen(StatusBarNotification sbn, Ranking r) {
        Notification n = sbn.getNotification();
        return n.fullScreenIntent != null && r.getImportance() >= NotificationManager.IMPORTANCE_HIGH
                && !(sbn.isGroup() && n.suppressAlertingDueToGrouping()) && !n.isSilent()
                && (n.getBubbleMetadata() == null || !n.getBubbleMetadata().isNotificationSuppressed())
                && (r.getSuppressedVisualEffects() & NotificationManager.Policy.SUPPRESSED_EFFECT_FULL_SCREEN_INTENT) == 0;
    }
    private static final java.util.Set<String> ASKED = new java.util.HashSet<>();   // (handler) the notifications whose full-screen intent was asked for
    /** (handler) An incoming call's or alarm's activity, asked once per notification: sent with the desktop locked or idle, as on a device, and while the user works in a program of the desktop. */
    private static void ask(StatusBarNotification sbn) {
        boolean away = DesktopIdle.away() || !ctx.getSystemService(android.os.PowerManager.class).isInteractive();
        if (!ASKED.add(sbn.getKey())) return;
        if (!away && DesktopTasks.focused()) return;
        try {
            send(sbn.getNotification().fullScreenIntent, null);
            D.log("broker: full-screen intent of " + sbn.getKey() + (away ? " (the desktop is locked or idle)" : " (no window of Android has the focus)"));
        } catch (PendingIntent.CanceledException e) { D.warn("broker: full-screen intent of " + sbn.getKey() + ": " + e); }
    }

    /** An incoming call and what asks for the full screen stay until answered (SystemUI's sticky heads-up), an ongoing call does not. */
    private static int urgency(Notification n, int importance) {
        if (importance <= NotificationManager.IMPORTANCE_LOW) return LOW;
        if (importance < NotificationManager.IMPORTANCE_HIGH) return NORMAL;
        int call = n.extras.getInt(Notification.EXTRA_CALL_TYPE, Notification.CallStyle.CALL_TYPE_UNKNOWN);
        if (call == Notification.CallStyle.CALL_TYPE_ONGOING) return NORMAL;
        return n.fullScreenIntent != null || (n.flags & Notification.FLAG_FSI_REQUESTED_BUT_DENIED) != 0
                || call != Notification.CallStyle.CALL_TYPE_UNKNOWN || Notification.CATEGORY_CALL.equals(n.category) ? URGENT : HIGH;
    }

    // (handler) a child whose group alerts with the summary waits this long for it: a sound can only come with the notification
    private static final long SUMMARY_MS = 300;
    private static final Map<String, Runnable> WAITING = new java.util.LinkedHashMap<>();   // key: show()
    private static final Map<String, String> GROUP = new HashMap<>();   // the waiting key's group
    private static final Map<String, DesktopSounds.Sound> SUMMARY = new HashMap<>();   // group: its summary's sound, came first

    private static void shown(StatusBarNotification sbn, int rank, int count, int importance, DesktopSounds.Sound sound) {
        String key = sbn.getKey(), group = sbn.getGroupKey();
        Notification n = sbn.getNotification();
        waited(key);
        if (sound == null && sbn.isGroup() && n.getGroupAlertBehavior() == Notification.GROUP_ALERT_SUMMARY) {
            sound = SUMMARY.remove(group);
            if (sound == null) {
                Runnable r = () -> { WAITING.remove(key); show(sbn, rank, count, importance, SUMMARY.remove(GROUP.remove(key))); };
                WAITING.put(key, r); GROUP.put(key, group);
                handler.postDelayed(r, SUMMARY_MS);
                return;
            }
        }
        show(sbn, rank, count, importance, sound);
    }
    private static void waited(String key) {
        Runnable r = WAITING.remove(key);
        if (r != null) { handler.removeCallbacks(r); GROUP.remove(key); }
    }
    private static void summary(String group, DesktopSounds.Sound s) {
        SUMMARY.put(group, s);
        for (Map.Entry<String, Runnable> e : WAITING.entrySet())
            if (group.equals(GROUP.get(e.getKey()))) { handler.removeCallbacks(e.getValue()); e.getValue().run(); return; }
        handler.postDelayed(() -> SUMMARY.remove(group, s), SUMMARY_MS);
    }

    /** What the app itself gives for a notification: its image, and its sound as a file. */
    private static final class Load { volatile Bitmap image; volatile String wav; volatile boolean done; }
    private static final long LOAD_MS = 5000;   // an app that does not give them in this time: shown without them
    private static final Map<String, java.util.concurrent.ThreadPoolExecutor> LOADERS = new HashMap<>();   // (handler) by package: one thread, so its notifications keep their order
    private static final Map<String, List<Load>> LOADING = new HashMap<>();   // (handler) by notification

    /** (handler) Loads on the package's thread, then shows; the other packages' do not wait for it. */
    private static void show(StatusBarNotification sbn, int rank, int count, int importance, DesktopSounds.Sound sound) {
        String key = sbn.getKey(), pkg = sbn.getPackageName();
        Load l = new Load();
        LOADING.computeIfAbsent(key, k -> new ArrayList<>()).add(l);
        java.util.concurrent.ThreadPoolExecutor t = LOADERS.computeIfAbsent(pkg, k -> {
            java.util.concurrent.ThreadPoolExecutor x = new java.util.concurrent.ThreadPoolExecutor(1, 1, 10, java.util.concurrent.TimeUnit.SECONDS,
                    new java.util.concurrent.LinkedBlockingQueue<>(), r -> new Thread(r, "notification " + k));
            x.allowCoreThreadTimeOut(true);
            return x;
        });
        Runnable[] late = new Runnable[1];
        Runnable then = () -> {
            handler.removeCallbacks(late[0]);
            List<Load> of = LOADING.get(key);
            if (of == null || !of.remove(l)) return;   // shown already, or gone
            if (of.isEmpty()) LOADING.remove(key);
            if (!l.done) D.warn("broker: image or sound for " + key + " not loaded within " + LOAD_MS + " ms");
            show(sbn, rank, count, importance, sound, l);
        };
        Runnable job = () -> {
            try {
                android.graphics.drawable.Icon large = sbn.getNotification().getLargeIcon();
                Context pc = packageContext(pkg, sbn.getUser());
                l.image = large != null ? Icons.bitmap(large, pc, ICON_PX) : Icons.bitmap(pkg, pc, ICON_PX);
                if (sound != null && !PORTAL) l.wav = DesktopSounds.forDesktop(sound);
            } catch (Throwable e) { D.warn("broker: image or sound for " + key + ": " + e); }
            l.done = true;
            post(key, then);
        };
        late[0] = () -> { t.remove(job); try { then.run(); } catch (Throwable e) { D.warn("broker: desktop notification for " + key + ": " + android.util.Log.getStackTraceString(e)); } };
        handler.postDelayed(late[0], LOAD_MS);
        t.execute(job);
    }

    private static void show(StatusBarNotification sbn, int rank, int count, int importance, DesktopSounds.Sound sound, Load load) {
        Notification n = sbn.getNotification();
        String pkg = sbn.getPackageName();
        Context pc = packageContext(pkg, sbn.getUser());
        CharSequence label = label(pc, pkg);
        CharSequence title = n.extras.getCharSequence(Notification.EXTRA_TITLE), big = n.extras.getCharSequence(Notification.EXTRA_BIG_TEXT);
        CharSequence plain = big != null ? big : n.extras.getCharSequence(Notification.EXTRA_TEXT);
        boolean none = empty(title) && empty(plain);
        CharSequence text = none ? layoutText(n.contentView != null ? n.contentView : n.bigContentView) : plain;
        if (none) title = label;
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
        int urgency = urgency(n, importance);
        PendingIntent click = n.contentIntent != null ? n.contentIntent : n.fullScreenIntent;
        Shown old = BY_KEY.get(sbn.getKey());
        if (old != null) silence(old);
        String wav = load.wav;
        // an update with a sound is shown anew: KDE plays the sound of a new popup only
        CharSequence head = title;
        Bitmap image = load.image;
        java.util.function.UnaryOperator<String> post = replace -> post(replace, pkg, label, head, text, image, urgency, click != null, buttons,
                false, !sbn.isClearable(), (n.flags & Notification.FLAG_AUTO_CANCEL) == 0, wav);
        String id = post.apply(old == null || wav != null ? null : old.id);
        if (id == null) return;
        if (old != null && !old.id.equals(id)) close(old.id);
        if (sound != null && wav == null && load.done) DesktopSounds.play(sound, pkg);
        if (old != null) BY_ID.remove(old.id);
        Shown s = new Shown(id, sbn.getKey(), pkg, sbn.getUserId(), click, all, rank, count);
        if (wav != null && sound.looping) ring(s, post, DesktopSounds.lengthMs(wav));
        s.actions.putAll(actions);
        BY_KEY.put(s.key, s); BY_ID.put(id, s);
        D.log("broker: desktop notification " + id + " for " + s.key + (old != null ? " (update)" : ""));
    }

    /** (handler) An insistent sound (a call) where the desktop plays it: GNOME Shell plays it again with each update. */
    private static void ring(Shown s, java.util.function.UnaryOperator<String> post, long ms) {
        s.ring = () -> { if (post.apply(s.id) != null) handler.postDelayed(s.ring, ms); };
        handler.postDelayed(s.ring, ms);
    }
    private static void silence(Shown s) {
        if (s.ring != null) handler.removeCallbacks(s.ring);
    }

    private static void removed(String key, String why) {
        waited(key);
        LOADING.remove(key); ASKED.remove(key);
        Shown s = BY_KEY.remove(key);
        if (s == null) return;
        silence(s);
        BY_ID.remove(s.id);
        close(s.id);
        D.log("broker: desktop notification " + s.id + " of " + key + " closed: " + why);
    }

    private static final Map<String, String> TOKENS = new HashMap<>();   // (handler) by notification: the desktop's activation token of the click under way

    /** the activation token among an action's parameters of the portal (version 2: the target, then the platform's data) */
    private static String token(Object params) {
        if (params instanceof List) for (Object p : (List<?>) params)
            if (p instanceof Map && ((Map<?, ?>) p).get("activation-token") instanceof String) return (String) ((Map<?, ?>) p).get("activation-token");
        return null;
    }

    private static void invoked(String id, String action, String token) {
        Shown s = BY_ID.get(id);
        if (s == null) { D.warn("broker: desktop notification " + id + ": action " + action + " of none shown here, ignored"); return; }
        NotificationVisibility nv = NotificationVisibility.obtain(s.key, s.rank, s.count, true);
        try {
            if (action.equals("default")) {
                if (s.content == null) return;
                send(s.content, token);
                bar.onNotificationClick(s.key, nv);
                D.log("broker: desktop notification " + id + " clicked: " + s.key);
                return;
            }
            Integer i = s.actions.get(action);
            if (i == null) { D.warn("broker: desktop notification " + id + ": no action " + action + ", ignored"); return; }
            send(s.all[i].actionIntent, token);
            bar.onNotificationActionClick(s.key, i, s.all[i], nv, false);
            D.log("broker: desktop notification " + id + " action " + i + ": " + s.key);
        } catch (Exception e) { D.warn("broker: desktop notification " + id + " " + action + ": " + e); }
        finally { nv.recycle(); }
    }
    private static void dismissed(String id) {
        Shown s = BY_ID.remove(id);
        if (s == null) return;
        silence(s);
        BY_KEY.remove(s.key);
        NotificationVisibility nv = NotificationVisibility.obtain(s.key, s.rank, s.count, true);
        try {
            bar.onNotificationClear(s.pkg, s.user, s.key, NotificationStats.DISMISSAL_SHADE, NotificationStats.DISMISS_SENTIMENT_NEUTRAL, nv, false);
            D.log("broker: desktop notification " + id + " dismissed by the user: " + s.key);
        } catch (Exception e) { D.warn("broker: desktop notification " + id + " dismissed: " + e); }
        finally { nv.recycle(); }
    }
    private static void send(PendingIntent pi, String token) throws PendingIntent.CanceledException {
        ActivityOptions o = ActivityOptions.makeBasic();
        o.setSplashScreenStyle(android.window.SplashScreen.SPLASH_SCREEN_STYLE_SOLID_COLOR);
        o.setSourceInfo(ActivityOptions.SourceInfo.TYPE_NOTIFICATION, SystemClock.uptimeMillis());
        o.setPendingIntentBackgroundActivityStartMode(ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED);
        DesktopTasks.clickToken(token);
        try { pi.send(ctx, 0, null, null, null, null, o.toBundle()); } finally { DesktopTasks.clickToken(null); }
    }

    /** Shows or replaces (replace: its id) one; returns its id, null without a desktop notification service. transientHint: not kept in the desktop's list (a toast); persistent: not dismissable; resident: an action does not remove it; sound: the file the desktop plays with it, null: it is silent. */
    static synchronized String post(String replace, String pkg, CharSequence app, CharSequence title, CharSequence body, Bitmap image, int urgency,
            boolean click, List<String[]> buttons, boolean transientHint, boolean persistent, boolean resident, String sound) {
        try {
            Dbus b = bus();
            if (PORTAL) {
                String id = replace != null ? replace : "ahl" + (++portalIds);
                Map<String, Object> o = new HashMap<>();
                o.put("title", str(title));
                if (!empty(body)) o.put("body", str(body));
                if (image != null) o.put("icon", new Dbus.Var("(sv)", new Object[] {"bytes", new Dbus.Var("ay", png(image))}));
                o.put("priority", urgency == LOW ? "low" : urgency == NORMAL ? "normal" : urgency == HIGH ? "high" : "urgent");
                if (click) o.put("default-action", "default");
                List<Object> bl = new ArrayList<>();
                for (String[] a : buttons) { Map<String, Object> m = new HashMap<>(); m.put("label", a[1]); m.put("action", a[0]); bl.add(m); }
                if (!bl.isEmpty()) o.put("buttons", new Dbus.Var("aa{sv}", bl));
                List<String> hints = new ArrayList<>();
                if (transientHint) hints.add("transient");
                if (persistent) hints.add("persistent");
                o.put("sound", "silent");   // no desktop's portal plays one yet (KDE 6.8, GNOME 50: version 1): DesktopSounds.play
                if (!hints.isEmpty()) o.put("display-hint", new Dbus.Var("as", hints));
                b.call(Portal.NAME, Portal.PATH, PORTAL_ITF, "AddNotification", "sa{sv}", id, o);
                return id;
            }
            List<String> actions = new ArrayList<>();
            if (click) { actions.add("default"); actions.add(str(app)); }
            for (String[] a : buttons) { actions.add(a[0]); actions.add(a[1]); }
            Map<String, Object> hints = new HashMap<>();
            hints.put("urgency", new Dbus.Var("y", (long) Math.min(urgency, HIGH)));
            if (transientHint) hints.put("transient", true);
            if (resident) hints.put("resident", true);
            if (sound != null) hints.put("sound-file", sound); else hints.put("suppress-sound", true);
            File data = DesktopEntries.data();
            if (pkg != null && data != null && DesktopEntries.entry(data, pkg).exists()) hints.put("desktop-entry", DesktopEntries.PREFIX + pkg);
            if (image != null) {
                java.nio.ByteBuffer px = java.nio.ByteBuffer.allocate(image.getByteCount());
                image.copyPixelsToBuffer(px);
                hints.put("image-data", new Dbus.Var("(iiibiiay)", new Object[] {(long) image.getWidth(), (long) image.getHeight(),
                        (long) image.getRowBytes(), true, 8L, 4L, px.array()}));
            }
            Object[] r = b.call(SERVICE, PATH, SERVICE, "Notify", "susssasa{sv}i", str(app), replace != null ? Long.parseLong(replace) : 0L, "",
                    str(title), plain(b, str(body)), actions, hints, -1L);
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
    static void endAll() {
        if (handler == null) return;
        java.util.concurrent.CountDownLatch done = new java.util.concurrent.CountDownLatch(1);
        handler.post(() -> {
            for (Shown s : new ArrayList<>(BY_ID.values())) { silence(s); close(s.id); }
            BY_ID.clear(); BY_KEY.clear(); LOADING.clear();
            done.countDown();
        });
        try { done.await(2, java.util.concurrent.TimeUnit.SECONDS); } catch (InterruptedException e) { }
    }

    /** Android's text for a service that reads the body as markup (capability "body-markup"): the same characters, no markup. */
    private static String plain(Dbus b, String body) throws Dbus.Error {
        if (!body.matches("(?s).*[&<>].*") || !((List<?>) b.call(SERVICE, PATH, SERVICE, "GetCapabilities", "")[0]).contains("body-markup")) return body;
        return body.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;");
    }

    /** The notification service plays the sound of a notification (capability "sound"), under its own Do Not Disturb. */
    static synchronized boolean desktopPlays() {
        if (PORTAL) return false;
        try { return ((List<?>) bus().call(SERVICE, PATH, SERVICE, "GetCapabilities", "")[0]).contains("sound"); }
        catch (Dbus.Error e) { closed(e); return false; }
    }
    /** Whether Android may play the sound itself: only where the desktop's Do Not Disturb holds for it. */
    static synchronized boolean mayPlay() {
        if (PORTAL) return DesktopTasks.KDE;   // no portal tells it; KDE mutes the streams of notifications (media.role, native/audio_pipewire.c)
        try { return Boolean.FALSE.equals(bus().get(SERVICE, PATH, SERVICE, "Inhibited")); }
        catch (Dbus.Error e) { closed(e); return false; }
    }

    private static synchronized Dbus bus() throws Dbus.Error {
        if (bus != null) return bus;
        Dbus b = Dbus.session();
        if (PORTAL) {
            b.subscribe(Portal.NAME, Portal.PATH, PORTAL_ITF, "ActionInvoked", (p, i, m, a) -> {
                String id = (String) a[0], action = (String) a[1], token = token(a[2]);
                handler.post(() -> invoked(id, action, token));
            });
        } else {
            b.subscribe(SERVICE, PATH, SERVICE, "ActionInvoked", (p, i, m, a) -> {
                String id = String.valueOf(((Number) a[0]).longValue()), action = (String) a[1];
                handler.post(() -> { String token = TOKENS.remove(id); invoked(id, action, token); });
            });
            // before the action (Desktop Notifications 1.2)
            b.subscribe(SERVICE, PATH, SERVICE, "ActivationToken", (p, i, m, a) -> {
                String id = String.valueOf(((Number) a[0]).longValue()), token = (String) a[1];
                handler.post(() -> { if (BY_ID.containsKey(id)) TOKENS.put(id, token); });
            });
            b.subscribe(SERVICE, PATH, SERVICE, "NotificationClosed", (p, i, m, a) -> {
                String id = String.valueOf(((Number) a[0]).longValue());
                long reason = ((Number) a[1]).longValue();
                if (reason == 2) handler.post(() -> dismissed(id));
            });
        }
        bus = b;
        return b;
    }
    private static synchronized void closed(Dbus.Error e) {
        if (bus != null && (e.name.contains("Disconnected") || String.valueOf(e.getMessage()).contains("is closed"))) { bus.close(); bus = null; }
    }

    /** The texts an app sets in a layout of its own (DecoratedCustomViewStyle), read from its RemoteViews: nothing of the app is inflated here. */
    private static CharSequence layoutText(android.widget.RemoteViews views) {
        if (views == null) return null;
        StringBuilder all = new StringBuilder();
        try {
            java.lang.reflect.Field actions = android.widget.RemoteViews.class.getDeclaredField("mActions");
            actions.setAccessible(true);
            List<?> list = (List<?>) actions.get(views);
            if (list != null) for (Object a : list) {
                if (!a.getClass().getSimpleName().equals("ReflectionAction")) continue;
                java.lang.reflect.Field method = a.getClass().getSuperclass().getDeclaredField("mMethodName"), value = a.getClass().getDeclaredField("mValue");
                method.setAccessible(true); value.setAccessible(true);
                Object t = value.get(a);
                if (method.get(a).equals("setText") && t instanceof CharSequence && !empty((CharSequence) t)) all.append(all.length() > 0 ? "\n" : "").append((CharSequence) t);
            }
        } catch (ReflectiveOperationException e) { D.warn("broker: texts of a notification's layout: " + e); }
        return all;
    }

    static Context packageContext(String pkg, UserHandle user) {
        try { return ctx.createPackageContextAsUser(pkg, 0, user); } catch (Exception e) { return ctx; }
    }
    static CharSequence label(Context pc, String pkg) {
        try { return pc.getPackageManager().getApplicationLabel(pc.getPackageManager().getApplicationInfo(pkg, 0)); }
        catch (Exception e) { return pkg; }
    }
    private static boolean empty(CharSequence s) { return s == null || s.length() == 0; }
    private static String str(CharSequence s) { return s == null ? "" : s.toString(); }
    private static byte[] png(Bitmap b) {
        ByteArrayOutputStream o = new ByteArrayOutputStream();
        b.compress(Bitmap.CompressFormat.PNG, 100, o);
        return o.toByteArray();
    }
}

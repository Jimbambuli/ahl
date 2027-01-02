package ahl;

import android.app.ActivityManager;
import android.app.ActivityTaskManager;
import android.app.WindowConfiguration;
import android.content.ComponentName;
import android.graphics.Rect;
import android.net.LocalSocket;
import android.os.Binder;
import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;

/** The desktop's side of the tasks' windows: tells the Wayland bridge about tasks and applies its close, activate and resize requests. */
final class DesktopTasks {
    private DesktopTasks() {}

    static final String SOCKET = "/dev/socket/desktop/tasks";


    // ATMS calls a local listener under its lock, where getTasks and resizeTask must not run: the lines are made on this thread
    private static final java.util.concurrent.ScheduledExecutorService TASKS = java.util.concurrent.Executors.newSingleThreadScheduledExecutor(
            r -> { Thread t = new Thread(r, "desktop-tasks-told"); t.setDaemon(true); return t; });
    private static OutputStream bridge;
    private static LocalSocket bridgeSocket;
    private static final java.util.Set<Integer> untold = new java.util.HashSet<>();
    /** The task a new one was started behind (ActivityOptions.setLaunchTaskBehind), with the desktop's token for the user's last input there, and when the new one was shown (0: not yet) */
    private static final class Behind {
        final int front;
        final String token;
        volatile long shown;
        Behind(int front, String token) { this.front = front; this.token = token; }
    }
    private static final java.util.Map<Integer, Behind> behind = new java.util.concurrent.ConcurrentHashMap<>();

    // when a task was made (uptime, on TASKS); a new one waits up to OLDER ms for an app's older one to show its window first
    private static final java.util.Map<Integer, Long> made = new java.util.HashMap<>();
    private static final long OLDER = 1000;
    private static final java.util.Set<Integer> waiting = new java.util.HashSet<>();   // of the untold: for an older one
    private static final java.util.Map<Integer, String> told = new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.Set<Integer> dialogs = java.util.concurrent.ConcurrentHashMap.newKeySet();
    private static volatile String systemLabel = "android";
    // the launcher's activation token of a start under way (the shell's, AppConfig)
    private static final java.util.Map<String, String> launcherTokens = new java.util.concurrent.ConcurrentHashMap<>();
    private static volatile int active;
    private static volatile DesktopFocus focus;
    private static volatile HiddenApps unseen;
    // the task a user-wanted start is bringing up, until the desktop activates or refuses a window
    private static volatile int wanted;
    private static final java.util.Map<Integer, int[]> asked = new java.util.concurrent.ConcurrentHashMap<>();   // the size (W, H) the desktop asked for last
    // latest size of a task not yet applied (W, H), applied on RESIZE in order
    private static final java.util.Map<Integer, int[]> sizes = new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.concurrent.ExecutorService RESIZE = java.util.concurrent.Executors.newSingleThreadExecutor(
            r -> { Thread t = new Thread(r, "desktop-tasks-resize"); t.setDaemon(true); return t; });

    // the system's dialog start for an app under way: package to the app's uid (BiometricPrompt)
    private static final java.util.Map<String, Integer> startsFor = new java.util.concurrent.ConcurrentHashMap<>();

    /** the system's next start of pkg is a dialog for the app of uid: activated like that app's own start if it is the active one */
    static void systemStartFor(String pkg, int uid) { if (uid < 0) startsFor.remove(pkg); else startsFor.put(pkg, uid); }

    // the system's dialogs for an app: the task of the app that asked, by the dialog's activity until its task is told, then by its task
    private static final java.util.Map<ComponentName, Integer> asking = new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.Map<Integer, Integer> parents = new java.util.concurrent.ConcurrentHashMap<>();

    /** the system's next start of dialog is one the app pkg asked for: its window belongs to that app's window, the one used last */
    static void dialogFor(ComponentName dialog, String pkg) {
        asking.remove(dialog);
        if (served == null) return;
        for (ActivityManager.RunningTaskInfo i : served.getTasks(Integer.MAX_VALUE))
            if (i.topActivity != null && i.topActivity.getPackageName().equals(pkg) && kind(i) != WindowConfiguration.ACTIVITY_TYPE_HOME) {
                asking.put(dialog, i.taskId);
                return;
            }
    }

    private static void tellParent(int id, ComponentName activity) {
        // (one known already keeps its parent: what is expected now is another start's)
        Integer of = parents.get(id);
        if (of == null && (of = asking.remove(activity)) != null) parents.put(id, of);
        if (of != null && of != id) send("parent " + id + " " + of);
    }

    // the activation token of the user's click on a notification while its PendingIntent is sent: the start runs on this thread
    private static final ThreadLocal<String> clickToken = new ThreadLocal<>();

    static void clickToken(String token) { if (token == null || token.isEmpty()) clickToken.remove(); else clickToken.set(token); }

    /** The user wants the window of a task (the tray's menu): activated with the desktop's token, which brings its task to Android's front; without one the desktop marks it. */
    static void bring(int id, String token) {
        TASKS.execute(() -> {
            if (!told.containsKey(id)) return;
            D.log("desktop tasks: task " + id + " wanted from the tray" + (token == null ? " (no activation token)" : ""));
            if (background.contains(id)) { served.setFocusedTask(id); front(id); }   // (no window the desktop could activate or mark)
            if (token == null) { send("attention " + id); return; }
            send("activate " + id + " " + token);
            homeFirst.remove(id);
            wanted = id;
        });
    }

    static void launcherToken(String pkg, String token) {
        if (token == null || token.isEmpty()) launcherTokens.remove(pkg); else launcherTokens.put(pkg, token);
    }

    private static com.android.server.wm.ActivityTaskManagerService served;
    private static android.content.Context servedCtx;

    static void retell(String pkg) {
        if (served == null) return;
        TASKS.execute(() -> {
            for (ActivityManager.RunningTaskInfo i : served.getTasks(Integer.MAX_VALUE)) {
                ComponentName base = i.baseActivity != null ? i.baseActivity : i.topActivity;
                if (told.containsKey(i.taskId) && base != null && base.getPackageName().equals(pkg)) tell(served, servedCtx, i, false);
            }
        });
    }

    static void serve(com.android.server.wm.ActivityTaskManagerService atm, android.content.Context ctx) throws java.io.IOException {
        served = atm; servedCtx = ctx;
        Server srv = new Server(SOCKET, LocalSocket.SOCKET_STREAM);
        Broker.own(COMMANDS, new Commands());
        WindowBar.start(ctx);
        DesktopBack.start(ctx);
        focus = new DesktopFocus(atm, TASKS, shownTasks::contains);
        unseen = new HiddenApps(atm, TASKS, DesktopTasks::keeps);
        D.log("desktop tasks: hidden apps are " + (HiddenApps.on() ? "paused" : "not paused"));
        atm.registerTaskStackListener(new android.app.TaskStackListener() {
            @Override public void onTaskCreated(int id, ComponentName c) {
                final long at = android.os.SystemClock.uptimeMillis();
                TASKS.execute(() -> {
                    D.log("desktop tasks: onTaskCreated " + id + " " + (c != null ? c.flattenToShortString() : "") + " at uptime " + at + " ms");
                    if (c != null) Splash.appStep(c.getPackageName(), 1, "task");
                    if (told.containsKey(id)) return;   // a root task reused as the leaf task (Task.reuseAsLeafTask)
                    untold.add(id);
                    made.put(id, at);
                    tellUntold(atm, ctx);
                });
            }
            // a task's activity type is known once its activity is in it: by the next change
            @Override public void onTaskStackChanged() { TASKS.execute(() -> { tellUntold(atm, ctx); tellMinSizes(atm); }); }
            @Override public void onTaskMovedToFront(ActivityManager.RunningTaskInfo i) {
                // a new task comes to the front with its activity in it, not started yet: placed now it is made once, at its size
                placeFirst(atm, i.taskId);
                if (hidden.contains(i.taskId) || leaving.contains(i.taskId)) raised.add(i.taskId);
                unseen.moved(i.taskId);
                TASKS.execute(() -> { front(i.taskId); tellUntold(atm, ctx); });
            }
            @Override public void onTaskDescriptionChanged(ActivityManager.RunningTaskInfo i) {
                TASKS.execute(() -> {
                    ActivityManager.RunningTaskInfo now = info(atm, i.taskId);   // (i has the description alone, no activity)
                    if (now != null && told.containsKey(i.taskId)) tell(atm, ctx, now, false); else tellUntold(atm, ctx);
                    if (now != null && pinned.contains(i.taskId) && now.configuration.windowConfiguration.getWindowingMode() == WindowConfiguration.WINDOWING_MODE_PINNED) placePip(atm, now);
                });
            }
            // hidden by Android means minimized on the desktop, or without a window where it does not minimize; a task another one covers keeps its window
            @Override public void onTaskMovedToBack(ActivityManager.RunningTaskInfo i) {
                if (unseen.pausing(i.taskId)) return;
                TASKS.execute(() -> {
                    if (!shownTasks.contains(i.taskId) && !background.contains(i.taskId)) homeFirst.add(i.taskId);   // before its first frame: Android starts it all the same
                    if (!told.getOrDefault(i.taskId, "").startsWith("app ")) return;
                    D.log("desktop tasks: task " + i.taskId + " moved to the back: its window " + (minimizes ? "minimized" : "goes, the desktop does not minimize"));
                    minimize(i.taskId);
                    if (i.taskId == kept) left(atm, i.taskId);
                });
            }
            // picture-in-picture: the task is pinned
            @Override public void onActivityPinned(String pkg, int userId, int id, int rootTaskId) {
                TASKS.execute(() -> pip(atm, id, true));
            }
            @Override public void onActivityUnpinned() { TASKS.execute(() -> unpinned(atm)); }
            // an app starts its activity that is in picture-in-picture: it leaves it, as WMShell's PipController does
            @Override public void onActivityRestartAttempt(ActivityManager.RunningTaskInfo i, boolean homeTaskVisible, boolean clearedTask, boolean wasVisible) {
                if (!wasVisible || i.configuration.windowConfiguration.getWindowingMode() != WindowConfiguration.WINDOWING_MODE_PINNED) return;
                TASKS.execute(() -> {
                    ActivityManager.RunningTaskInfo me = info(atm, i.taskId);
                    if (me == null || me.configuration.windowConfiguration.getWindowingMode() != WindowConfiguration.WINDOWING_MODE_PINNED) return;
                    D.log("desktop tasks: task " + i.taskId + ": started while in picture-in-picture: back to the full window");
                    expanded.put(i.taskId, expandPip(atm, me));
                });
            }
            @Override public void onTaskRemoved(int id) {
                TASKS.execute(() -> {
                    remember(id);
                    forgetBounds(atm, pkgOf.get(id));
                    parents.remove(id);
                    own.remove(id);
                    grown.remove(id);
                    placed.remove(id);
                    shownTasks.remove(id);
                    focus.removed(id);
                    unseen.removed(id);
                    made.remove(id);
                    waiting.remove(id);
                    behind.remove(id);
                    tellUntold(atm, ctx);
                    hidden.remove(id);
                    leaving.remove(id);
                    background.remove(id);
                    raised.remove(id);
                    homeFirst.remove(id);
                    free.remove(id);
                    sized.remove(id);
                    turnedByDesktop.remove(id);
                    synchronized (DesktopTasks.class) { aspects.remove(id); aspectBars.remove(id); }
                    pkgOf.remove(id);
                    Meter.task(id, null);
                    states.remove(id);
                    pinned.remove(id);
                    windowed.remove(id);
                    asked.remove(id);
                    lowered.remove(id);
                    fieldsBefore.remove(id);
                    keyboards.remove(id);
                    rooms.remove(id);
                    untold.remove(id);
                    bars.remove(id);
                    minSizes.remove(id);
                    icons.remove(id);
                    WindowBar.removed(id);
                    if (wanted == id) wanted = 0;
                    if (active == id) active = 0;
                    if (told.remove(id) != null) send("removed " + id);
                });
            }
        });
        DesktopDisplay.start();
        // the product's start interceptor calls it for a started activity and for a task brought to the front
        com.android.server.LocalServices.getService(com.android.server.wm.ActivityTaskManagerInternal.class).registerActivityStartInterceptor(
                com.android.server.wm.ActivityInterceptorCallback.PRODUCT_ORDERED_ID, new com.android.server.wm.ActivityInterceptorCallback() {
            @Override public ActivityInterceptResult onInterceptActivityLaunch(ActivityInterceptorInfo info) { return DialogStarts.into(info); }
            @Override public void onActivityLaunched(android.app.TaskInfo task, android.content.pm.ActivityInfo a, ActivityInterceptorInfo info) {
                final int id = task.taskId, caller = info.getRealCallingUid();
                final ComponentName started = a.getComponentName();   // (a dialog's task that was there already)
                final String pkg = a.packageName, clicked = clickToken.get();
                final boolean home = task.configuration.windowConfiguration.getActivityType() == WindowConfiguration.ACTIVITY_TYPE_HOME;
                if (!home) placeFirst(atm, id);   // (a new task that did not come to the front)
                // now, on the thread of the start: the next one of the same dialog may be expected before the lines are made
                final Integer of = asking.remove(started), forApp = caller == android.os.Process.SYSTEM_UID ? startsFor.remove(pkg) : null;
                if (of != null) parents.put(id, of);
                // now: the app may end the active task right after its start
                final ActivityManager.RunningTaskInfo by = home ? null : activeTask(atm);
                final boolean front = (info.getIntent().getFlags() & android.content.Intent.FLAG_ACTIVITY_NEW_TASK) != 0;
                final boolean up = raised.remove(id);
                // (as ActivityStarter takes it: a document's task of its own)
                final android.app.ActivityOptions options = info.getCheckedOptions();
                final boolean back = options != null && options.getLaunchTaskBehind() && by != null && by.taskId != id && !shownTasks.contains(id)
                        && (info.getIntent().getFlags() & android.content.Intent.FLAG_ACTIVITY_NEW_DOCUMENT) != 0;
                TASKS.execute(() -> { if (of != null) tellParent(id, started); if (!home) again(atm, id); if (home) home(id); else if (back) launchedBehind(id, by.taskId); else launched(atm, ctx, id, pkg, forApp != null ? forApp : caller, by, clicked, front, up); });
            }
        });
        D.thread("desktop-tasks", () -> {
            for (LocalSocket next; (next = srv.accept()) != null; ) try {
                LocalSocket c = next;
                D.log("desktop tasks: the Wayland bridge connected");
                synchronized (DesktopTasks.class) { bridge = c.getOutputStream(); bridgeSocket = c; }
                hostFocus(com.android.server.wm.WindowManagerInternal.HOST_FOCUS_UNKNOWN);
                focus.forget();
                for (int h : hidden) hidden(h, false);
                for (int d : dialogs) WindowBar.removed(d);
                dialogs.clear();
                TASKS.execute(() -> send("system " + system(ctx)));
                TASKS.execute(unseen::forget);
                TASKS.execute(() -> { bars.clear(); minSizes.clear(); icons.clear(); DesktopBack.settings(); });
                TASKS.execute(() -> {   // the bridge may have layers of tasks it waits for
                    for (ActivityManager.RunningTaskInfo i : atm.getTasks(Integer.MAX_VALUE)) {
                        untold.remove(i.taskId);
                        if (kind(i) != WindowConfiguration.ACTIVITY_TYPE_UNDEFINED) tell(atm, ctx, i, true); else untold.add(i.taskId);
                    }
                });
                connection(c, atm, ctx);
                synchronized (DesktopTasks.class) { bridge = null; bridgeSocket = null; }
            } catch (java.io.IOException e) { D.warn("desktop tasks: " + e); }
        });
    }

    private static void connection(LocalSocket c, com.android.server.wm.ActivityTaskManagerService atm, android.content.Context ctx) {
        try (c; BufferedReader in = new BufferedReader(new InputStreamReader(c.getInputStream(), StandardCharsets.UTF_8))) {
            for (String line; (line = in.readLine()) != null; ) {
                if (line.startsWith("frames ")) {   // many a second: not logged
                    try { Performance.frames(line); } catch (RuntimeException e) { D.warn("desktop tasks: frames: " + e); }
                    continue;
                }
                String[] w = line.split(" ");
                int id;
                try { id = w.length > 1 ? Integer.parseInt(w[1]) : -1; } catch (NumberFormatException e) { id = -1; }
                D.log("desktop tasks: " + (w[0].equals("ime") ? DesktopInput.logged(w) : line));   // no text of the user's
                long token = Binder.clearCallingIdentity();
                try {
                    if (w[0].equals("shown") && id > 0) {
                        Splash.tell("done");
                        shownTasks.add(id);
                        focus.shown(id);
                        Behind b = behind.get(id);
                        if (b != null) b.shown = android.os.SystemClock.uptimeMillis();
                        final int shownId = id;
                        TASKS.execute(() -> {
                            background.remove(shownId);
                            tellUntold(atm, ctx);
                            grow(atm, shownId);
                            String shownPkg = pkgOf.get(shownId);
                            if (shownPkg != null) GameModes.shown(ctx, shownPkg);
                            if (homeFirst.remove(shownId)) toBack(atm, shownId, "home came before its first frame");
                        });
                    } else if (w[0].equals("unshown") && id > 0) {   // sent away before its first frame, where the desktop does not minimize
                        Splash.tell("done");
                        final int task = id;
                        TASKS.execute(() -> {
                            background.add(task);
                            leaving.remove(task);
                            if (homeFirst.remove(task)) toBack(atm, task, "sent away before its first frame");
                        });
                    } else if (w[0].equals("capabilities")) {
                        java.util.List<String> can = java.util.Arrays.asList(w);
                        minimizes = can.contains("minimize");
                        menus = can.contains("menu");
                        WindowBar.restyle();
                    } else if (w[0].equals("close") && id < 0) {
                        closeDialog(id);
                    } else if (w[0].equals("close")) {
                        close(atm, id);
                    } else if (w[0].equals("dialog") && w.length > 3 && id < 0) {
                        dialogs.add(id);
                        WindowBar.dialog(id, Integer.parseInt(w[2]), w.length > 4 ? label(ctx, Integer.parseInt(w[4])) : systemLabel);
                    } else if (w[0].equals("gone") && id > 0) {   // no "blur" for a window that ends while active
                        if (active == id) active = 0;
                        hidden(id, false);
                        final int task = id;
                        TASKS.execute(() -> unseen.shown(task, true));
                    } else if (w[0].equals("gone") && id < 0) {
                        dialogs.remove(id);
                        WindowBar.removed(id);
                    } else if (w[0].equals("decoration") && w.length > 2) {
                        WindowBar.decoration(id, w[2].equals("client"));
                    } else if (w[0].equals("state")) {
                        java.util.List<String> st = java.util.Arrays.asList(w);
                        WindowBar.state(id, st.contains("maximized"), st.contains("fullscreen"));
                        String was = states.put(id, line);
                        hidden(id, st.contains("away"));
                        final int task = id;
                        final boolean shows = !st.contains("suspended");
                        TASKS.execute(() -> unseen.shown(task, shows));
                        String pkg = pkgOf.get(id);
                        if (pkg != null && remembers(pkg) && !maximizes) AppConfig.put(pkg, "fullscreen", st.contains("fullscreen") ? "1" : null);
                        if (pkg != null && st.contains("fullscreen") && (was == null || !was.contains("fullscreen"))) forgetShape(id, pkg);
                    } else if (w[0].equals("session") && w.length > 2 && !w[1].matches("-?[0-9]+")) {
                        // the desktop's new session of an app's windows (its app id = the package): kept for its next windows
                        String pkg = w[1].startsWith(DesktopEntries.PREFIX) ? w[1].substring(DesktopEntries.PREFIX.length()) : w[1];
                        if (keepsPlace(pkg) && w[2].matches("[!-~]{1,200}")) AppConfig.put(pkg, "session", w[2]);
                    } else if (w[0].equals("size") && w.length > 3) {
                        final int task = id, width = Integer.parseInt(w[2]), height = Integer.parseInt(w[3]);
                        TASKS.execute(() -> kept(atm, task, width, height));
                    } else if (w[0].equals("resize") && w.length > 3) {
                        final int task = id;
                        final boolean turn = DesktopDisplay.justTurned();
                        final int[] wh = {Integer.parseInt(w[2]), Integer.parseInt(w[3]), turn ? 1 : 0};
                        if (turn) turnedByDesktop.add(task);
                        asked.put(task, wh);
                        if (sizes.put(task, wh) == null)
                            RESIZE.execute(() -> {
                                DesktopDisplay.awaitTurned();
                                int[] size = sizes.remove(task);
                                long t2 = Binder.clearCallingIdentity();
                                try { if (size != null) resize(atm, task, size[0], size[1], true, size[2] == 0); }
                                catch (RuntimeException e) {   // the size stays: the bridge's resize is answered
                                    D.warn("desktop tasks: resize " + task + ": " + e);
                                    send("kept " + task);
                                }
                                finally { Binder.restoreCallingIdentity(t2); }
                            });
                    } else if (w[0].equals("desktop") && w.length > 4) {
                        restoresPlace = w[1].equals("1");
                        maximizes = w[2].equals("1");
                        area = new int[] {Integer.parseInt(w[3]), Integer.parseInt(w[4])};
                        AppConfig.changed(null);
                    } else if (w[0].equals("display") && w.length > 2) {
                        DesktopDisplay.size(ctx, id, Integer.parseInt(w[2]));
                    } else if (w[0].equals("meter")) {
                        String pkg = pkgOf.get(id);
                        if (pkg != null) Meter.toggle(pkg);
                    } else if (w[0].equals("rate") && w.length > 2) {
                        GameModes.rate(ctx, Long.parseLong(w[1]), Integer.parseInt(w[2]));
                    } else if (w[0].equals("scale") && w.length > 1) {
                        DesktopDensity.scale(id);
                    } else if (w[0].equals("focus") && id < 0) {   // a window of no task: minus the layer id of its surface
                        WindowBar.focus(id, true);
                        hostFocus(-id);
                    } else if (w[0].equals("focus")) {
                        active = id;
                        wanted = 0;
                        leaving.remove(id);
                        TASKS.execute(() -> kept = 0);
                        WindowBar.focus(id, true);
                        Behind b = behind.remove(id);   // (at its first frame; later it is the user's word)
                        if (b != null && b.shown != 0 && android.os.SystemClock.uptimeMillis() - b.shown < 500) {
                            focus.behind(id, b.front);
                            send("activate " + b.front + " " + b.token);
                        } else focus.active(id);
                        raised.remove(id);
                        hostFocus(com.android.server.wm.WindowManagerInternal.HOST_FOCUS_TASK);
                        OverlayArea.follow(id);
                        DesktopInput.keyboard();
                    } else if (w[0].equals("owner") && id >= 0) {
                        final int uid = id;
                        TASKS.execute(() -> owner(ctx, uid));
                    } else if (w[0].equals("clip")) {
                        DesktopClipboard.line(w);
                    } else if (w[0].equals("drag")) {
                        DesktopDrag.line(w);
                    } else if (w[0].equals("ime") && w.length > 1) {
                        DesktopInput.line(w);
                    } else if (w[0].equals("exported") && w.length > 2) {
                        java.util.concurrent.CompletableFuture<String> f = exports.remove(id);
                        if (f != null) f.complete(w[2]);
                    } else if (w[0].equals("token") && w.length > 2) {
                        java.util.concurrent.CompletableFuture<String> f = tokens.remove(id);
                        if (f != null) f.complete(w[2]);
                    } else if (w[0].equals("outside")) {
                        hostFocus(com.android.server.wm.WindowManagerInternal.HOST_FOCUS_OUTSIDE);
                    } else if (w[0].equals("blur")) {
                        if (active == id) active = 0;
                        WindowBar.focus(id, false);
                        DesktopInput.keyboard();
                    } else if (w[0].equals("refused") && w.length > 2 && w[2].matches("[1-9][0-9]*")) {
                        // the desktop did not activate the task Android brought to the front: the active window keeps the focus
                        wanted = 0;
                        int before = Integer.parseInt(w[2]);
                        if (!unseen.paused(before)) focus.refused(id, before);   // (the active window may be one the desktop does not show)
                    }
                } catch (RuntimeException e) {
                    D.warn("desktop tasks: " + line + ": " + e);
                } finally {
                    Binder.restoreCallingIdentity(token);
                }
            }
        } catch (java.io.IOException e) {
            D.warn("desktop tasks: the Wayland bridge's connection: " + e);
        }
    }

    /** the app's name of uid (first package's label), the package without one; the system's name without a package */
    private static String label(android.content.Context ctx, int uid) {
        android.content.pm.PackageManager pm = ctx.getPackageManager();
        String[] pkgs = pm.getPackagesForUid(uid);
        if (pkgs == null || pkgs.length == 0) return systemLabel;
        try { return title(pm.getApplicationLabel(pm.getApplicationInfo(pkgs[0], 0))); }
        catch (android.content.pm.PackageManager.NameNotFoundException e) { return pkgs[0]; }
    }

    /** "owner UID APPID TITLE": a window of no task (an overlay of an app without a window) becomes a toplevel named as the app; a shared uid uses its first package */
    private static void owner(android.content.Context ctx, int uid) {
        String[] pkgs = ctx.getPackageManager().getPackagesForUid(uid);
        if (pkgs == null || pkgs.length == 0) {
            D.log("desktop tasks: owner " + uid + ": no package of the uid, its window has no name: none");
            return;
        }
        send("owner " + uid + " " + pkgs[0] + " " + label(ctx, uid));
    }

    /** An app that opens a second window at its start may have that one ready first; the desktop puts the window it shows last in front, so the older one has to come before */
    private static boolean olderStarting(java.util.List<ActivityManager.RunningTaskInfo> tasks, ActivityManager.RunningTaskInfo i) {
        for (ActivityManager.RunningTaskInfo o : tasks)
            if (o.taskId < i.taskId && o.isVisibleRequested && made.containsKey(o.taskId) && !shownTasks.contains(o.taskId) && kind(o) == WindowConfiguration.ACTIVITY_TYPE_STANDARD
                    && o.baseActivity != null && i.baseActivity != null && o.baseActivity.getPackageName().equals(i.baseActivity.getPackageName())) return true;
        return false;
    }

    private static void tellUntold(com.android.server.wm.ActivityTaskManagerService atm, android.content.Context ctx) {
        if (untold.isEmpty()) return;
        java.util.List<ActivityManager.RunningTaskInfo> tasks = atm.getTasks(Integer.MAX_VALUE);
        for (ActivityManager.RunningTaskInfo i : tasks)
            if (untold.contains(i.taskId) && kind(i) != WindowConfiguration.ACTIVITY_TYPE_UNDEFINED) {
                long wait = made.getOrDefault(i.taskId, 0L) + OLDER - android.os.SystemClock.uptimeMillis();
                if (wait > 0 && olderStarting(tasks, i)) {
                    if (waiting.add(i.taskId)) TASKS.schedule(() -> tellUntold(atm, ctx), wait, java.util.concurrent.TimeUnit.MILLISECONDS);
                    continue;
                }
                waiting.remove(i.taskId);
                untold.remove(i.taskId);
                tell(atm, ctx, i, true);
            }
    }

    /** "home ID" or "app ID APPID TITLE" of a task; a new one goes to a free place first */
    private static void tell(com.android.server.wm.ActivityTaskManagerService atm, android.content.Context ctx,
                             ActivityManager.RunningTaskInfo i, boolean fresh) {
        String line, title = null;
        if (kind(i) == WindowConfiguration.ACTIVITY_TYPE_HOME) {
            // the home task (the starter app's) is Android's, not the desktop's: no window
            if (fresh) D.log("desktop tasks: task " + i.taskId + " is the home task: no window of the desktop");
            line = "home " + i.taskId;
        } else {
            String app = app(ctx, i);
            if (app == null) return;
            if (fresh && !told.containsKey(i.taskId) && placed.add(i.taskId)) place(atm, i.taskId);
            line = "app " + i.taskId + " " + app;
            title = app.substring(app.indexOf(' ') + 1);
        }
        if (line.equals(told.put(i.taskId, line)) && !fresh) return;
        ComponentName base = i.baseActivity != null ? i.baseActivity : i.topActivity;
        if (title != null) WindowBar.title(i.taskId, title);
        if (line.startsWith("app ") && base != null) tellBar(i.taskId, base.getPackageName());
        if (line.startsWith("app ")) tellMinSize(i);
        if (line.startsWith("app ") && base != null && icons.add(i.taskId)) tellIcon(ctx, i.taskId, base);   // before "app": its toplevel has it from the start
        if (line.startsWith("app ") && base != null && fresh && !pkgOf.containsKey(i.taskId)) tellWindow(i.taskId, base.getPackageName());
        D.log("desktop tasks: told " + line + " at uptime " + android.os.SystemClock.uptimeMillis() + " ms");
        if (line.startsWith("app ") && base != null) tellParent(i.taskId, base);   // before "app": its window has it from the start
        send(line);
        if (line.startsWith("app ") && base != null)
            send("pointer " + i.taskId + (AppConfig.mouseAsTouch(base.getPackageName()) ? " touch" : " mouse"));
        if (line.startsWith("app ") && base != null) {
            tellGestures(i.taskId, base.getPackageName());
            tellVsync(i.taskId, base.getPackageName());
            Meter.task(i.taskId, base.getPackageName());
        }
    }

    private static void tellVsync(int id, String pkg) { send("vsync " + id + (GameModes.fast(pkg) ? " fast" : " on")); }

    private static void tellGestures(int id, String pkg) {
        send("gestures " + id + ("0".equals(AppConfig.get(pkg, "gestures")) ? " off" : " on"));
    }

    private static final java.util.Map<Integer, String> bars = new java.util.HashMap<>();
    // per task (TASKS): app, told states, own last size (dp), pinned
    private static final java.util.Map<Integer, String> pkgOf = new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.Map<Integer, String> states = new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.Map<Integer, String> lastSize = new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.Set<Integer> pinned = java.util.concurrent.ConcurrentHashMap.newKeySet();
    private static final java.util.Map<Integer, Rect> windowed = new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.Map<Integer, Integer> expanded = new java.util.HashMap<>();   // (TASKS) a pinned task whose activity an app started: the task it went back to

    // a non-resizable app's own size (px): the task's before its first frame, as WindowManager keeps it (size compatibility)
    private static final java.util.Map<Integer, int[]> own = new java.util.concurrent.ConcurrentHashMap<>();
    // per task (TASKS): grown by the world's bars, first window shown
    private static final java.util.Set<Integer> grown = java.util.concurrent.ConcurrentHashMap.newKeySet();
    private static final java.util.Set<Integer> placed = java.util.concurrent.ConcurrentHashMap.newKeySet();
    // (TASKS) tasks the home screen came before without a frame yet: Android starts them behind it, their activity stops once drawn
    private static final java.util.Set<Integer> homeFirst = new java.util.HashSet<>();
    private static final java.util.Set<Integer> shownTasks = java.util.concurrent.ConcurrentHashMap.newKeySet();
    /** the app bounds of a non-resizable app's task at b with the world's bars (WindowBar.fit); null: no such app */
    static Rect appBounds(int id, Rect b, int[] bars) {
        int[] a = own.get(id);
        if (a == null) return null;
        return bars[0] + bars[1] == 0 || !grown.contains(id) && b.width() == a[0] && b.height() == a[1] ? new Rect() : new Rect(b.left, b.top + bars[0], b.right, b.bottom - bars[1]);
    }

    static boolean remembers(String pkg) { return !"off".equals(AppConfig.get(pkg, "remember")); }

    static final boolean KDE = java.util.Arrays.asList(String.valueOf(System.getenv("XDG_CURRENT_DESKTOP")).split(":")).contains("KDE");
    // the bridge's "desktop": an app's next window opens where its last was; new windows are maximized unasked (a phone's shell); the area it leaves a window (logical pixels, 0: not told)
    private static volatile boolean restoresPlace, maximizes;
    private static volatile int[] area = new int[2];
    static boolean restoresPlace() { return restoresPlace; }
    static boolean maximizes() { return maximizes; }
    /** the app's window place is remembered: where the desktop restores it, on unless "off" */
    static boolean keepsPlace(String pkg) { return restoresPlace && !"off".equals(AppConfig.get(pkg, "place")); }

    /** the largest window (px): the area the desktop leaves a window, else the display's */
    static int[] largest(int width, int height) {
        int[] a = area;
        float s = DesktopDensity.scale();
        return new int[] {a[0] > 0 ? Math.min(width, (int) (a[0] * s)) : width, a[1] > 0 ? Math.min(height, (int) (a[1] * s)) : height};
    }

    private static void tellWindow(int id, String pkg) {
        pkgOf.put(id, pkg);
        if (keepsPlace(pkg)) {
            String session = AppConfig.get(pkg, "session");
            // "own": the window opens at the app's size, not at the one the desktop keeps with its place
            boolean chosen = AppConfig.get(pkg, "chosen") != null || !remembers(pkg);
            send("session " + id + " " + (session != null ? session : "-") + (chosen ? " own" : ""));
        }
        if (!maximizes && "1".equals(AppConfig.get(pkg, "fullscreen"))) send("fullscreen " + id);
    }

    // per task: the free window's size (W, H, logical pixels) as it was made or chosen, and what the display holds of it (W, H)
    private static final java.util.Map<Integer, int[]> free = new java.util.concurrent.ConcurrentHashMap<>();

    // tasks whose size the desktop itself changed with the display's last turn
    private static final java.util.Set<Integer> turnedByDesktop = java.util.concurrent.ConcurrentHashMap.newKeySet();
    static void turns() { turnedByDesktop.clear(); }

    private static int[] logical(int width, int height) {
        float s = DesktopDensity.scale();
        return new int[] {Math.round(width / s), Math.round(height / s)};
    }
    private static void free(int id, int[] chosen, Rect b) {
        int[] held = logical(b.width(), b.height());
        free.put(id, new int[] {chosen[0], chosen[1], held[0], held[1]});
    }
    private static boolean near(int[] size, int w, int h) { return Math.abs(size[0] - w) <= 1 && Math.abs(size[1] - h) <= 1; }

    /** AHL Settings' size of the app's next window: what its open windows had before is older, and so is the desktop's (chosen, until a window has it) */
    static void sizeSet(String pkg) {
        AppConfig.put(pkg, "chosen", "1");
        for (java.util.Map.Entry<Integer, String> e : pkgOf.entrySet()) if (e.getValue().equals(pkg)) lastSize.remove(e.getKey());
    }

    // tasks whose window told its size (kept)
    private static final java.util.Set<Integer> sized = java.util.concurrent.ConcurrentHashMap.newKeySet();

    private static void remember(int id) {
        String pkg = pkgOf.get(id), size = lastSize.remove(id);
        if (pkg == null || size == null || !remembers(pkg)) return;
        D.log("desktop tasks: task " + id + " (" + pkg + "): its window's size " + size + " dp remembered");
        AppConfig.put(pkg, "size", size);
        AppConfig.put(pkg, "chosen", null);
    }

    /** (TASKS) the desktop keeps this size (px) of the window with its place: the app's size is the same one, also when the world ends at once; written when it is not dragged any more */
    private static void kept(com.android.server.wm.ActivityTaskManagerService atm, int id, int width, int height) {
        ActivityManager.RunningTaskInfo me = info(atm, id);
        String pkg = pkgOf.get(id);
        if (me == null || pkg == null || !keepsPlace(pkg)) return;
        int[] f = free.get(id), held = logical(width, height);
        if (f != null && near(held, f[2], f[3]) && !near(held, f[0], f[1])) {   // the display holds no more of it: the user's size stays, for the next window
            if (AppConfig.get(pkg, "size") != null) AppConfig.put(pkg, "chosen", "1");
            return;
        }
        int[] a = own.get(id), hs = a == null || !grown.contains(id) && width == a[0] && height == a[1] ? new int[2] : WindowBar.heights(id);
        String size = dp(width, height - hs[0] - hs[1], me.configuration.densityDpi / (float) android.util.DisplayMetrics.DENSITY_DEFAULT);
        // a window opened before AHL Settings' size was chosen tells it the size it opened with: that is no later choice
        if (sized.add(id) && AppConfig.get(pkg, "chosen") != null && AppConfig.get(pkg, "size") != null && !size.equals(AppConfig.get(pkg, "size"))) return;
        lastSize.put(id, size);
        TASKS.schedule(() -> { if (size.equals(lastSize.get(id))) remember(id); }, 500, java.util.concurrent.TimeUnit.MILLISECONDS);
    }

    /** Android keeps the bounds of each activity's last window itself and gives them to a task again with every activity started into it: only the app's size here and the desktop's place count */
    private static void forgetBounds(com.android.server.wm.ActivityTaskManagerService atm, String pkg) {
        if (pkg != null) atm.clearLaunchParamsForPackages(java.util.List.of(pkg));
    }
    private static final java.util.Map<Integer, String> minSizes = new java.util.HashMap<>();
    private static final java.util.Set<Integer> icons = new java.util.HashSet<>();
    static final int ICON = 256;   // px: as the icon of a desktop entry (DesktopEntries)

    /** "icon ID SIZE" with a memfd of SIZE x SIZE premultiplied ARGB8888 pixels: the base activity's icon, for the toplevel (xdg-toplevel-icon-v1) */
    private static void tellIcon(android.content.Context ctx, int id, ComponentName base) {
        android.graphics.Bitmap b;
        try { b = Icons.bitmap(ctx.getPackageManager().getActivityInfo(base, 0), ctx.getPackageManager(), ICON); }
        catch (android.content.pm.PackageManager.NameNotFoundException e) { return; }
        D.log("desktop tasks: task " + id + " icon of " + base.flattenToShortString() + " " + ICON + " px");
        sendPicture("icon " + id + " " + ICON, b);
        b.recycle();
    }

    /** The line with a memfd of the picture's pixels, premultiplied ARGB8888 as Wayland has it */
    private static void sendPicture(String line, android.graphics.Bitmap b) {
        java.nio.ByteBuffer px = java.nio.ByteBuffer.allocate(b.getWidth() * b.getHeight() * 4);
        b.copyPixelsToBuffer(px);
        byte[] a = px.array();
        for (int o = 0; o < a.length; o += 4) { byte r = a[o]; a[o] = a[o + 2]; a[o + 2] = r; }
        java.io.FileDescriptor fd = null;
        try {
            fd = android.system.Os.memfd_create("ahl-picture", 1);
            for (int o = 0; o < a.length; ) o += android.system.Os.write(fd, a, o, a.length - o);
            send(line, fd);
        } catch (android.system.ErrnoException | java.io.InterruptedIOException e) {
            D.warn("desktop tasks: " + line + ": " + e);
        } finally {
            if (fd != null) try { android.system.Os.close(fd); } catch (android.system.ErrnoException e) { }
        }
    }

    /** The overlay of measured values on the task's window, y logical pixels below its top; null: none */
    static void meter(int id, android.graphics.Bitmap b, int y) {
        if (b == null) send("meter " + id + " off"); else sendPicture("meter " + id + " " + b.getWidth() + " " + b.getHeight() + " " + y, b);
    }

    static boolean away(int id) { return hidden.contains(id); }

    /** the task's minimal size (px) as WindowManager keeps it: the root activity's WindowLayout, else the display's default */
    private static int[] minSize(ActivityManager.RunningTaskInfo i) {
        int fallback = (int) (i.defaultMinSize * (float) i.configuration.densityDpi / android.util.DisplayMetrics.DENSITY_DEFAULT);
        return new int[] {i.minWidth >= 0 ? i.minWidth : fallback, i.minHeight >= 0 ? i.minHeight : fallback};
    }

    /** "minsize ID W H DPI": the desktop does not make the window smaller, the task's density for the gestures made for it; told with "app" and on change */
    private static void tellMinSize(ActivityManager.RunningTaskInfo i) {
        int[] m = minSize(i);
        String line = "minsize " + i.taskId + " " + m[0] + " " + m[1] + " " + i.configuration.densityDpi;
        if (line.equals(minSizes.put(i.taskId, line))) return;
        D.log("desktop tasks: task " + i.taskId + " minimal size " + m[0] + "x" + m[1] + " at " + i.configuration.densityDpi + " dpi");
        send(line);
    }

    /** after a change of the density */
    static void minSizes() {
        com.android.server.wm.ActivityTaskManagerService atm = served;
        if (atm != null) TASKS.execute(() -> tellMinSizes(atm));
    }

    private static void tellMinSizes(com.android.server.wm.ActivityTaskManagerService atm) {
        for (ActivityManager.RunningTaskInfo i : atm.getTasks(Integer.MAX_VALUE)) {
            String line = told.get(i.taskId);
            if (line != null && line.startsWith("app ")) { tellMinSize(i); tellAspect(i); }
        }
    }

    private static final java.util.Map<Integer, String> aspects = new java.util.HashMap<>();
    private static final java.util.Map<Integer, Integer> aspectBars = new java.util.HashMap<>();
    /** the world's bars above and below the task's window (px) while it is not fullscreen; tells the aspect anew */
    static synchronized void aspectBars(ActivityManager.RunningTaskInfo i, int bars) {
        aspectBars.put(i.taskId, bars);
        tellAspect(i);
        final int id = i.taskId;
        if (served != null) TASKS.execute(() -> grow(served, id));
    }
    /** "aspect ID RATIO BARS": a non-resizable app's ratio and the world's bars; "ratio ID LO HI ORIENT BARS": other apps' ratio limits (0: none; ORIENT 1 upright, 2 across). */
    static synchronized void tellAspect(ActivityManager.RunningTaskInfo i) {
        int[] a = own.get(i.taskId);
        int bars = aspectBars.getOrDefault(i.taskId, 0);
        float[] lim = limits(i.topActivityInfo);
        int o = orientation(i.topActivityInfo);
        String line;
        if (a != null) {
            float r = i.appCompatTaskInfo.topNonResizableActivityAspectRatio;
            Rect ab = i.appCompatTaskInfo.topActivityAppBounds;
            if (r < 1 || ab.isEmpty()) return;
            float rl = Math.max(lim[0], Math.min(lim[1] > 0 ? lim[1] : Float.MAX_VALUE, r));
            r = ab.width() < ab.height() ? 1 / rl : rl;
            line = String.format(java.util.Locale.ROOT, "aspect %d %.6f %d", i.taskId, r, bars);
        } else {
            double mn = lim[0], mx = lim[1], lo = 0, hi = 0;
            if (o == 1) { lo = mx > 0 ? 1 / mx : 0; hi = mn > 1 ? 1 / mn : 0; }
            else if (o == 2) { lo = mn > 1 ? mn : 0; hi = mx > 0 ? mx : 0; }
            else if (mx > 0) { lo = 1 / mx; hi = mx; }
            if (lo == 0 && hi == 0 && o == 0) {
                if (aspects.remove(i.taskId) != null) send("aspect " + i.taskId + " -");
                return;
            }
            line = String.format(java.util.Locale.ROOT, "ratio %d %.6f %.6f %d %d", i.taskId, lo, hi, o, bars);
        }
        if (line.equals(aspects.put(i.taskId, line))) return;
        D.log("desktop tasks: task " + i.taskId + " " + line);
        send(line);
    }

    /** fixed orientation of an activity: 1 upright, 2 across, 0 none */
    private static int orientation(android.content.pm.ActivityInfo a) {
        if (a == null) return 0;
        switch (a.screenOrientation) {
            case android.content.pm.ActivityInfo.SCREEN_ORIENTATION_PORTRAIT:
            case android.content.pm.ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT:
            case android.content.pm.ActivityInfo.SCREEN_ORIENTATION_REVERSE_PORTRAIT:
            case android.content.pm.ActivityInfo.SCREEN_ORIENTATION_USER_PORTRAIT: return 1;
            case android.content.pm.ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE:
            case android.content.pm.ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE:
            case android.content.pm.ActivityInfo.SCREEN_ORIENTATION_REVERSE_LANDSCAPE:
            case android.content.pm.ActivityInfo.SCREEN_ORIENTATION_USER_LANDSCAPE: return 2;
            default: return 0;
        }
    }

    /** the manifest's min/maxAspectRatio of an activity (long side to short, 0: none) */
    private static float[] limits(android.content.pm.ActivityInfo a) {
        return a == null ? new float[2] : new float[] {a.getMinAspectRatio(), a.getMaxAspectRatio()};
    }

    /** a fullscreen window ends the remembered shape: the next window starts at the screen's ratio */
    private static void forgetShape(int id, String pkg) {
        lastSize.remove(id);
        if (remembers(pkg) && AppConfig.get(pkg, "size") != null) {
            D.log("desktop tasks: task " + id + " (" + pkg + ") fullscreen: its remembered size is gone (the next window: the screen's ratio)");
            AppConfig.put(pkg, "size", null);
            AppConfig.put(pkg, "chosen", "1");   // the desktop's session has the size of before still
        }
    }

    /** a non-resizable app's window grows by the world's bars, which lie outside its own size, as soon as they are known: a window that grew once shown would move, a compositor centres a size of the client's own (KWin) */
    private static void grow(com.android.server.wm.ActivityTaskManagerService atm, int id) {
        int[] a = own.get(id);
        int[] h = WindowBar.heights(id);
        if (a == null || h[0] + h[1] == 0 || grown.contains(id)) return;
        long token = Binder.clearCallingIdentity();
        try {
            ActivityManager.RunningTaskInfo me = info(atm, id);
            String st = states.getOrDefault(id, "");
            if (!freeform(me) || st.contains("maximized") || st.contains("fullscreen") || st.contains("tiled")) return;
            Rect b = me.configuration.windowConfiguration.getBounds(), max = me.configuration.windowConfiguration.getMaxBounds();
            if (b.width() != a[0] || b.height() != a[1]) return;
            Rect to = new Rect(b.left, b.top, b.right, b.bottom + h[0] + h[1]);
            to.offset(0, Math.min(0, max.bottom - to.bottom));
            if (to.top < max.top) to.top = max.top;
            grown.add(id);
            windowed.put(id, new Rect(to));
            free(id, logical(to.width(), to.height()), to);
            D.log("desktop tasks: task " + id + " " + b.toShortString() + " grows by the bars (" + h[0] + " + " + h[1] + " px): " + to.toShortString());
            android.window.WindowContainerTransaction wct = new android.window.WindowContainerTransaction();
            wct.setBounds(me.token, to);
            synchronized (WindowBar.FIT) {
                WindowBar.fit(wct, id, me.token, to);
                try { atm.getWindowOrganizerController().applyTransaction(wct); }
                catch (android.os.RemoteException e) { throw e.rethrowAsRuntimeException(); }
            }
            OverlayArea.follow(id);
        } catch (RuntimeException e) {
            D.warn("desktop tasks: task " + id + " grow: " + e);
        } finally { Binder.restoreCallingIdentity(token); }
    }

    /** "decoration ID client|server": the world's bar (back) is client side, the desktop's (system, nav) server side (AppConfig.bar) */
    private static void tellBar(int id, String pkg) {
        String bar = AppConfig.bar(pkg);
        if (bar.equals(bars.put(id, bar))) return;
        WindowBar.bar(id, bar);
        String decoration = bar.equals("back") ? "client" : "server";
        D.log("desktop tasks: task " + id + " (" + pkg + ") window bar " + bar + ": decoration " + decoration);
        send("decoration " + id + " " + decoration);
    }

    /** the starter changed the window bar of pkg (null: all apps) */
    static void settingsChanged(String pkg) {
        if (served == null) return;
        TASKS.execute(() -> {
            if (pkg == null) DesktopBack.settings();
            for (ActivityManager.RunningTaskInfo i : served.getTasks(Integer.MAX_VALUE)) {
                ComponentName base = i.baseActivity != null ? i.baseActivity : i.topActivity;
                if (base == null || !told.getOrDefault(i.taskId, "").startsWith("app ") || (pkg != null && !base.getPackageName().equals(pkg)))
                    continue;
                tellBar(i.taskId, base.getPackageName());
                tellGestures(i.taskId, base.getPackageName());
                tellVsync(i.taskId, base.getPackageName());
                Meter.task(i.taskId, base.getPackageName());
            }
        });
    }

    /** the desktop's active task (any thread, also under ATMS's lock); null: none, or Android has it no more and the desktop's word is under way */
    /** the task whose window shows an app of uid on top: the active one, else the one used last; null: none, or the user sent it away */
    static ActivityManager.RunningTaskInfo shownTask(int uid) {
        long token = Binder.clearCallingIdentity();
        try {
            ActivityManager.RunningTaskInfo found = null;
            for (ActivityManager.RunningTaskInfo i : served.getTasks(Integer.MAX_VALUE)) {
                if (i.topActivityInfo == null || i.topActivityInfo.applicationInfo.uid != uid || kind(i) != WindowConfiguration.ACTIVITY_TYPE_STANDARD
                        || !shownTasks.contains(i.taskId) || hidden.contains(i.taskId) || leaving.contains(i.taskId) || pinned.contains(i.taskId)) continue;
                if (i.taskId == active) return i;
                if (found == null) found = i;
            }
            return found;
        } finally { Binder.restoreCallingIdentity(token); }
    }

    private static ActivityManager.RunningTaskInfo activeTask(com.android.server.wm.ActivityTaskManagerService atm) {
        final int id = active;
        if (id == 0) return null;
        long token = Binder.clearCallingIdentity();
        try { return info(atm, id); } finally { Binder.restoreCallingIdentity(token); }
    }

    /** The desktop puts a new window in front whatever Android says: the one it was started behind is activated again with the user's input there. Without any the desktop decides */
    private static void launchedBehind(int id, int front) {
        String token = ask("token", tokens, front);
        D.log("desktop tasks: task " + id + " started behind task " + front + (token == null ? ", no input of the user there" : ""));
        if (token != null) behind.put(id, new Behind(front, token));
    }

    /** an activity of pkg started into task id by uid caller: from the launcher or a notification "activate ID TOKEN"; by the app of the active task b "launched ID BY" (also its system dialog); else nothing, or "attention ID" for a window the desktop does not show */
    private static void launched(com.android.server.wm.ActivityTaskManagerService atm, android.content.Context ctx, int started, String pkg, int caller, ActivityManager.RunningTaskInfo b, String clicked, boolean front, boolean up) {
        Integer full = expanded.remove(started);   // out of picture-in-picture: the task its activity is in now
        final int id = full != null ? full : started;
        // the keyguard's prompt takes the token of the shell's start it holds up (Shell.unlocked)
        String token = caller == android.os.Process.SHELL_UID || pkg.equals(AppConfig.DESKTOP_FILES) && caller == uid(ctx, pkg) ? launcherTokens.remove(pkg) : null;
        if (token == null) token = clicked;
        if (token != null) {
            D.log("desktop tasks: task " + id + " started from " + (clicked == null ? "the launcher" : "a notification") + " (its activation token)");
            send("activate " + id + " " + token);
            homeFirst.remove(id);
            wanted = id;
            return;
        }
        // nobody sees what starts in a window the desktop does not show: another app's dialog there, or an app that wants to the front
        final boolean unseen = (hidden.contains(id) || leaving.contains(id)) && (front || caller != uid(ctx, pkg));
        if (b == null || b.taskId == id) { if (unseen) attention(id, up); return; }
        final int by = b.taskId;
        // the app goes on to its next activity before its window is active (PackageInstaller): still the wanted start
        if (id == wanted && caller == uid(ctx, pkg)) return;
        // its last activity may be ending already (finish, then the start)
        int uid = b.topActivityInfo != null ? b.topActivityInfo.applicationInfo.uid : b.effectiveUid;
        D.log("desktop tasks: task " + id + " (" + pkg + ") started by uid " + caller + ", the active task " + by + " is uid " + uid);
        // the shell's start the keyguard prompt held up: the user confirmed the credential there
        boolean prompt = caller == android.os.Process.SHELL_UID && b.baseActivity != null
                && b.baseActivity.flattenToString().equals(AppConfig.DESKTOP_FILES + "/" + AppConfig.DESKTOP_FILES + ".DesktopKeyguardPrompt");
        if (uid == caller || prompt) { send("launched " + id + " " + by); homeFirst.remove(id); wanted = id; return; }
        // nothing shows the user wants it: the focus stays with the desktop's active window
        if (focus.keep(by)) {
            D.log("desktop tasks: task " + id + " started without the user: the focus stays with task " + by);
            kept = by;
        }
        if (unseen) attention(id, up);
    }

    // tasks whose window the desktop does not show (minimized): Android keeps them resumed, their apps count as in the background
    private static final java.util.Set<Integer> hidden = java.util.concurrent.ConcurrentHashMap.newKeySet();

    // tasks whose window the desktop was asked to minimize, until it is active again: it tells of it later (KWin 0.3 s)
    private static final java.util.Set<Integer> leaving = java.util.concurrent.ConcurrentHashMap.newKeySet();

    // tasks away on the desktop that Android has brought to its front: the start was allowed to come before the user
    private static final java.util.Set<Integer> raised = java.util.concurrent.ConcurrentHashMap.newKeySet();
    private static final boolean GNOME = java.util.Arrays.asList(String.valueOf(System.getenv("XDG_CURRENT_DESKTOP")).split(":")).contains("GNOME");

    /** KWin shows the window instead of marking it where no window is active: not for a start that Android keeps in the background (up false) */
    private static void attention(int id, boolean up) {
        if (up || active != 0 || GNOME) send("attention " + id);
        else D.log("desktop tasks: task " + id + " started in the background, no window of Android active: no attention asked for");
    }

    // what the desktop can do of a window (the bridge's "capabilities"); all, unless it says otherwise
    private static volatile boolean minimizes = true, menus = true;
    static boolean minimizes() { return minimizes; }
    static boolean menus() { return menus; }

    // (TASKS) tasks sent away where the desktop does not minimize: no window until Android shows them again, as an app on a phone
    private static final java.util.Set<Integer> background = new java.util.HashSet<>();

    /** Android brought a task to its front: where the desktop does not minimize it may have a window again */
    private static void front(int id) {
        background.remove(id);
        if (!minimizes) send("front " + id);
    }

    /** an activity was started into task id: one in the background may be shown by that, without a word of its coming to the front */
    private static void again(com.android.server.wm.ActivityTaskManagerService atm, int id) {
        ActivityManager.RunningTaskInfo i = background.contains(id) ? info(atm, id) : null;
        if (i != null && i.isVisibleRequested) front(id);
    }

    private static void minimize(int id) {
        if (!minimizes) {
            if (pinned.contains(id) || !background.add(id)) return;
            shownTasks.remove(id);   // (its next window is a new one)
            unseen.removed(id);
        } else leaving.add(id);
        send("minimize " + id);
    }

    private static void hidden(int id, boolean now) {
        if (!(now ? hidden.add(id) : hidden.remove(id))) return;
        com.android.server.LocalServices.getService(com.android.server.wm.WindowManagerInternal.class).setTaskHiddenByHost(id, now);
    }

    /** AHL Settings' "Pause hidden apps" is another one */
    static void hiddenApps() { if (unseen != null) TASKS.execute(unseen::settings); }

    /** Why the task's activities go on though the desktop does not show its window; null: nothing needs them */
    private static String keeps(int id) {
        if (!shownTasks.contains(id) || wanted == id) return "it is starting";
        if (pinned.contains(id)) return "picture-in-picture";
        for (java.util.Map.Entry<Integer, Integer> e : parents.entrySet())
            if (e.getValue() == id && e.getKey() != id && told.containsKey(e.getKey()) && !states.getOrDefault(e.getKey(), "").contains("suspended")) return "its dialog, task " + e.getKey() + ", is shown";
        if (DesktopScreenCast.runs()) return "the screen is recorded";
        return null;
    }

    private static int kept;   // the task that got the focus back from the last one started without the user

    /** the app moved the task to the back as it lost the focus (onPause) and the focus given back crossed that: it goes back, its activity stops */
    private static void left(com.android.server.wm.ActivityTaskManagerService atm, int id) {
        kept = 0;
        ActivityManager.RunningTaskInfo i = info(atm, id);
        if (i == null || !i.isVisible) return;
        toBack(atm, id, "had left when it got the focus back");
    }

    /** the task behind all others in Android: its activity stops there */
    private static void toBack(com.android.server.wm.ActivityTaskManagerService atm, int id, String why) {
        ActivityManager.RunningTaskInfo i = info(atm, id);
        if (i == null) return;
        D.log("desktop tasks: task " + id + ": " + why + ": to the back");
        android.window.WindowContainerTransaction wct = new android.window.WindowContainerTransaction();
        wct.reorder(i.token, false);
        try { atm.getWindowOrganizerController().applyTransaction(wct); }
        catch (android.os.RemoteException e) { throw e.rethrowAsRuntimeException(); }
    }

    /** Every task to the back, and MS at most until none is visible and their activities had the time to stop */
    static void allToBack(String why, int ms) throws InterruptedException {
        final com.android.server.wm.ActivityTaskManagerService atm = (com.android.server.wm.ActivityTaskManagerService) android.app.ActivityTaskManager.getService();
        try { TASKS.submit(() -> { for (int id : new java.util.ArrayList<>(told.keySet())) toBack(atm, id, why); }).get(ms, java.util.concurrent.TimeUnit.MILLISECONDS); }
        catch (java.util.concurrent.ExecutionException | java.util.concurrent.TimeoutException e) { D.warn("desktop tasks: " + why + ": " + e); }
        for (long end = android.os.SystemClock.uptimeMillis() + ms; android.os.SystemClock.uptimeMillis() < end - 1000; Thread.sleep(50)) {
            boolean visible = false;
            for (int id : told.keySet()) { ActivityManager.RunningTaskInfo i = info(atm, id); visible |= i != null && i.isVisible; }
            if (!visible) break;
        }
        Thread.sleep(1000);
    }

    /** HOME on the desktop is "show the desktop": every world window is minimized (the home activity is no window); activating a window brings its task back */
    private static void home(int id) {
        int n = 0;
        focus.forget();
        homeFirst.addAll(waiting);   // (their windows come after this)
        for (java.util.Map.Entry<Integer, String> e : told.entrySet())
            // (not the window of a task that has just ended, the home app's own among them: the desktop would restore it minimized)
            if (e.getValue().startsWith("app ") && (served == null || info(served, e.getKey()) != null)) {
                if (!shownTasks.contains(e.getKey()) && !background.contains(e.getKey())) homeFirst.add(e.getKey());
                minimize(e.getKey());
                n++;
            }
        D.log("desktop tasks: task " + id + " (the home screen) started: " + n + " windows of the apps " + (minimizes ? "minimized" : "gone"));
    }

    /** Android's focus is where the desktop's is: with a task's window, a window of no task (the layer id of its surface) or none (frameworks/base display-focus-of-the-host) */
    /** the task whose window the desktop shows active; 0: none */
    static int active() { return active; }

    private static void hostFocus(int focus) {
        hostFocus = focus;
        com.android.server.LocalServices.getService(com.android.server.wm.WindowManagerInternal.class)
                .setDisplayHostFocus(android.view.Display.DEFAULT_DISPLAY, focus);
    }

    private static volatile int hostFocus = com.android.server.wm.WindowManagerInternal.HOST_FOCUS_UNKNOWN;
    static boolean focused() {
        return hostFocus != com.android.server.wm.WindowManagerInternal.HOST_FOCUS_UNKNOWN && hostFocus != com.android.server.wm.WindowManagerInternal.HOST_FOCUS_OUTSIDE;
    }

    private static int uid(android.content.Context ctx, String pkg) {
        try { return ctx.getPackageManager().getApplicationInfo(pkg, 0).uid; }
        catch (android.content.pm.PackageManager.NameNotFoundException e) { return -1; }
    }

    /** What the window bar of task id asks of the desktop: "move", "edge EDGES", "menu X Y", "minimize", "maximize on|off". False: no such window or request. */
    static boolean request(int id, String what, String... args) {
        String line;
        try {
            switch (what) {
                case "move": case "minimize": case "close": line = what + " " + id; break;
                case "edge": line = "edge " + id + " " + Integer.parseUnsignedInt(args[0]); break;
                case "menu": line = "menu " + id + " " + Integer.parseInt(args[0]) + " " + Integer.parseInt(args[1]); break;
                case "maximize":
                    if (!args[0].equals("on") && !args[0].equals("off")) return false;
                    line = "maximize " + id + " " + args[0];
                    break;
                default: return false;
            }
        } catch (RuntimeException e) { return false; }
        try {
            return TASKS.submit(() -> {
                if (!told.getOrDefault(id, "").startsWith("app ") && !(what.equals("move") && dialogs.contains(id))) return false;
                D.log("desktop tasks: task " + id + " asks the desktop: " + line);
                if (what.equals("close")) {
                    long token = Binder.clearCallingIdentity();
                    try { close(served, id); } finally { Binder.restoreCallingIdentity(token); }
                } else if (what.equals("minimize")) {
                    if (!minimizes && !pinned.contains(id)) {   // without a window its activity has to stop
                        long token = Binder.clearCallingIdentity();
                        try { toBack(served, id, "the desktop does not minimize"); } finally { Binder.restoreCallingIdentity(token); }
                    }
                    minimize(id);
                }
                else send(line);
                return true;
            }).get(5, java.util.concurrent.TimeUnit.SECONDS);
        } catch (java.util.concurrent.ExecutionException | java.util.concurrent.TimeoutException e) {
            return false;
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            return false;
        }
    }

    static final String COMMANDS = "ahl.desktop_tasks";

    /** Shell commands for tests and debugging: "request ID WHAT [ARGS]". Only the shell and root. */
    private static final class Commands extends Binder {
        @Override public void onShellCommand(java.io.FileDescriptor in, java.io.FileDescriptor out, java.io.FileDescriptor err,
                String[] args, android.os.ShellCallback callback, android.os.ResultReceiver result) {
            int uid = Binder.getCallingUid();
            java.io.PrintWriter pw = new java.io.PrintWriter(new java.io.FileOutputStream(out != null ? out : java.io.FileDescriptor.out), true);
            int code;
            if (uid != android.os.Process.SHELL_UID && uid != android.os.Process.ROOT_UID) {
                pw.println("Error: uid " + uid + " is not the shell");
                code = 255;
            } else if (args.length >= 3 && args[0].equals("request")) {
                boolean ok;
                try { ok = request(Integer.parseInt(args[1]), args[2], java.util.Arrays.copyOfRange(args, 3, args.length)); }
                catch (NumberFormatException e) { ok = false; }
                pw.println(ok ? "Success" : "Failure");
                code = ok ? 0 : 1;
            } else {
                pw.println("usage: request ID move|edge EDGES|menu X Y|minimize|maximize on|off|close");
                code = 2;
            }
            pw.flush();
            if (result != null) result.send(code, null);
        }
    }

    /** removes the task as the caption's close button does */
    private static void close(com.android.server.wm.ActivityTaskManagerService atm, int id) {
        boolean removed = atm.removeTask(id);
        D.log("desktop tasks: task " + id + " removed: " + removed);
        // after the last task's layers SurfaceFlinger may compose no further frame
        if (removed) send("removed " + id);
    }

    /** Back to the focused dialog, as its Escape key: a crash dialog closes the app; one that cannot be cancelled stays */
    private static void closeDialog(int id) {
        if (!dialogs.contains(id)) return;
        D.log("desktop tasks: dialog " + id + " closed on the desktop: Back to it");
        long now = android.os.SystemClock.uptimeMillis();
        DesktopBack.inject(android.view.Display.DEFAULT_DISPLAY, now, android.view.KeyEvent.ACTION_DOWN, 0);
        DesktopBack.inject(android.view.Display.DEFAULT_DISPLAY, now, android.view.KeyEvent.ACTION_UP, 0);
    }

    static com.android.server.wm.ActivityTaskManagerService served() { return served; }

    /** null: no such task (any thread but under ATMS's lock) */
    static ActivityManager.RunningTaskInfo task(int id) { return served == null ? null : info(served, id); }

    /** The name of the app PKG where a task shows it or is about to, else null */
    static String opened(String pkg) {
        if (served != null) for (ActivityManager.RunningTaskInfo i : served.getTasks(Integer.MAX_VALUE))
            if ((i.isVisible || i.isVisibleRequested) && i.topActivity != null && i.topActivity.getPackageName().equals(pkg)) return title(String.valueOf(DesktopNotifications.label(SystemServices.ctx, pkg)));
        return null;
    }

    private static synchronized void send(String line) { send(line, null); }

    private static final java.util.Map<Integer, java.util.concurrent.CompletableFuture<String>> exports = new java.util.concurrent.ConcurrentHashMap<>();
    /** The task's window as a portal's parent_window (xdg-foreign); "" where it has none or the compositor lacks the protocol. Waits for the bridge */
    static String parentWindow(int id) {
        String h = ask("export", exports, id);
        return h == null ? "" : "wayland:" + h;
    }

    private static final java.util.Map<Integer, java.util.concurrent.CompletableFuture<String>> tokens = new java.util.concurrent.ConcurrentHashMap<>();
    /** An activation token for a program of the desktop that the active task's app opens, for the user's last input there (xdg-activation-v1); null: none. Waits for the bridge */
    static String activationToken() {
        int id = active;
        return id == 0 ? null : ask("token", tokens, id);
    }

    /** the bridge's answer to "WHAT ID", null for none */
    private static String ask(String what, java.util.Map<Integer, java.util.concurrent.CompletableFuture<String>> asked, int id) {
        java.util.concurrent.CompletableFuture<String> f = asked.computeIfAbsent(id, k -> new java.util.concurrent.CompletableFuture<>());
        send(what + " " + id);
        try {
            String h = f.get(2, java.util.concurrent.TimeUnit.SECONDS);
            return h.equals("-") ? null : h;
        } catch (InterruptedException | java.util.concurrent.ExecutionException | java.util.concurrent.TimeoutException e) {
            asked.remove(id, f);
            D.warn("desktop tasks: " + what + " " + id + ": " + e);
            return null;
        }
    }

    static void frames(int id, boolean on) { send("frames " + id + (on ? " on" : " off")); }

    static void clip(String line, java.io.FileDescriptor fd) { send(line, fd); }

    static void dragLine(String line, java.io.FileDescriptor fd) { send(line, fd); }

    static void imeLine(String line) { send(line, null); }

    /** the line with the descriptor fd (null: none) in the same write (SCM_RIGHTS on its first byte) */
    private static synchronized void send(String line, java.io.FileDescriptor fd) {
        if (bridge == null) return;
        if (line.indexOf('\n') >= 0) {   // the rest would be a line of its own
            D.warn("desktop tasks: a line for the bridge with a line break, not sent: " + line.split("[ \n]", 2)[0]);
            return;
        }
        try {
            if (fd != null) bridgeSocket.setFileDescriptorsForSend(new java.io.FileDescriptor[] {fd});
            bridge.write((line + "\n").getBytes(StandardCharsets.UTF_8));
        } catch (java.io.IOException e) {
            D.warn("desktop tasks: " + (line.startsWith("ime ") ? line.split(" ")[1] : line) + ": " + e);   // no text of the user's
        } finally {
            if (fd != null) bridgeSocket.setFileDescriptorsForSend(null);
        }
    }

    private static int kind(ActivityManager.RunningTaskInfo i) { return i.configuration.windowConfiguration.getActivityType(); }

    private static ActivityManager.RunningTaskInfo info(com.android.server.wm.ActivityTaskManagerService atm, int id) {
        for (ActivityManager.RunningTaskInfo i : atm.getTasks(Integer.MAX_VALUE)) if (i.taskId == id) return i;
        return null;
    }

    private static boolean freeform(ActivityManager.RunningTaskInfo i) {
        return i != null && i.configuration.windowConfiguration.getWindowingMode() == WindowConfiguration.WINDOWING_MODE_FREEFORM;
    }

    /** runs on the starting thread under WindowManager's lock, before the activity paused: placed from TASKS it raced with the app's own size (size compatibility) */
    private static void placeFirst(com.android.server.wm.ActivityTaskManagerService atm, int id) {
        boolean known = told.containsKey(id) || !placed.add(id);
        long token = Binder.clearCallingIdentity();
        try {
            ActivityManager.RunningTaskInfo me = info(atm, id);
            if (known) {   // a start in its task that maximized it again (CLEAR_TASK): the window the desktop has stays
                if (maximizedByStart(me)) window(atm, me, windowed.get(id));
                return;
            }
            ComponentName c = me != null ? (me.baseActivity != null ? me.baseActivity : me.topActivity) : null;
            if (c == null || kind(me) == WindowConfiguration.ACTIVITY_TYPE_HOME || kind(me) == WindowConfiguration.ACTIVITY_TYPE_UNDEFINED) {
                placed.remove(id);
                return;
            }
            place(atm, id);
        } catch (RuntimeException e) {
            placed.remove(id);
            D.warn("desktop tasks: task " + id + " not placed by its start: " + e);
        } finally { Binder.restoreCallingIdentity(token); }
    }

    /** an app not resizable in the display's orientation, which every start of its task maximizes (TaskLaunchParamsModifier); nothing else here makes a task fullscreen for WindowManager */
    private static boolean maximizedByStart(ActivityManager.RunningTaskInfo me) {
        return me != null && !me.isResizeable && kind(me) == WindowConfiguration.ACTIVITY_TYPE_STANDARD
                && me.configuration.windowConfiguration.getWindowingMode() == WindowConfiguration.WINDOWING_MODE_FULLSCREEN;
    }

    /** AOSP 16's desktop windowing windows such an app and scales it (size compatibility); b null: its first window, its last size is its own from the start, so it is not scaled */
    private static void window(com.android.server.wm.ActivityTaskManagerService atm, ActivityManager.RunningTaskInfo me, Rect b) {
        if (b == null) {
            Rect max = me.configuration.windowConfiguration.getMaxBounds();
            b = new Rect(0, 0, max.width() * 3 / 4, max.height() * 3 / 4);
            b.offset(max.left + (max.width() - b.width()) / 2, max.top + (max.height() - b.height()) / 2);
            b = sized(me, b, max);
        }
        android.window.WindowContainerTransaction wct = new android.window.WindowContainerTransaction();
        wct.setWindowingMode(me.token, WindowConfiguration.WINDOWING_MODE_FREEFORM);
        wct.setBounds(me.token, b);
        try { atm.getWindowOrganizerController().applyTransaction(wct); }
        catch (android.os.RemoteException e) { throw e.rethrowAsRuntimeException(); }
        D.log("desktop tasks: task " + me.taskId + " not resizable, launched maximized: a window of the desktop " + b.toShortString());
    }

    /** a new freeform task goes to the first free place of the display; where none is free it stays where WMS put it */
    private static void place(com.android.server.wm.ActivityTaskManagerService atm, int id) {
        ActivityManager.RunningTaskInfo me = info(atm, id);
        if (maximizedByStart(me)) {
            window(atm, me, null);
            me = info(atm, id);
        }
        if (!freeform(me)) return;
        ComponentName c = me.baseActivity != null ? me.baseActivity : me.topActivity;
        forgetBounds(atm, c == null ? null : c.getPackageName());
        Rect now = me.configuration.windowConfiguration.getBounds(), max = me.configuration.windowConfiguration.getMaxBounds();
        Rect b = sized(me, now, max);
        if (!me.isResizeable) own.put(id, new int[] {b.width(), b.height()});
        free(id, logical(b.width(), b.height()), b);
        java.util.List<Rect> others = new java.util.ArrayList<>();
        java.util.TreeSet<Integer> xs = new java.util.TreeSet<>(), ys = new java.util.TreeSet<>();
        xs.add(max.left);
        ys.add(max.top);
        for (ActivityManager.RunningTaskInfo o : atm.getTasks(Integer.MAX_VALUE)) {
            if (o.taskId == id || !o.isVisible || !freeform(o)) continue;
            Rect ob = o.configuration.windowConfiguration.getBounds();
            others.add(ob);
            xs.add(ob.right);
            ys.add(ob.bottom);
        }
        for (int y : ys) for (int x : xs) {
            Rect to = new Rect(x, y, x + b.width(), y + b.height());
            boolean free = max.contains(to);
            for (Rect ob : others) free &= !Rect.intersects(ob, to);
            if (!free) continue;
            if (to.equals(now)) return;
            D.log("desktop tasks: task " + id + " " + now.toShortString() + " placed: " + to.toShortString());
            windowed.put(id, new Rect(to));
            setBounds(atm, me, to);
            return;
        }
        D.log("desktop tasks: task " + id + " " + b.toShortString() + ": no free place on the display " + max.toShortString());
        if (!b.equals(now)) setBounds(atm, me, b);
    }

    /** the task's bounds without a transition (resizeTask's change transition made a starting task take it after its first frame) */
    private static void setBounds(com.android.server.wm.ActivityTaskManagerService atm, ActivityManager.RunningTaskInfo me, Rect b) {
        android.window.WindowContainerTransaction wct = new android.window.WindowContainerTransaction();
        wct.setBounds(me.token, b);
        try { atm.getWindowOrganizerController().applyTransaction(wct); }
        catch (android.os.RemoteException e) { throw e.rethrowAsRuntimeException(); }
        TASKS.execute(() -> OverlayArea.follow(me.taskId));   // not here: a start holds WindowManager's lock, which follow takes inside its own
    }

    /** the bounds of a new task: WMS's, or the app's start size, within the display */
    private static Rect sized(ActivityManager.RunningTaskInfo me, Rect b, Rect max) {
        ComponentName c = me.baseActivity != null ? me.baseActivity : me.topActivity;
        int[] wh = startSize(c == null ? null : AppConfig.get(c.getPackageName(), "size"), me.isResizeable, me.topActivityInfo,
                me.configuration.densityDpi / (float) android.util.DisplayMetrics.DENSITY_DEFAULT, minSize(me), max.width(), max.height());
        if (wh == null) return b;
        Rect r = new Rect(b.left, b.top, b.left + wh[0], b.top + wh[1]);
        r.offset(Math.min(0, max.right - r.right), Math.min(0, max.bottom - r.bottom));
        return r;
    }

    /** the size (px) of an app's new window on a display of width x height: the app's size (AppConfig size, dp); apps of a fixed shape start at the screen's ratio within their limits, a size remembered in the other orientation is turned; null: WindowManager's */
    static int[] startSize(String size, boolean resizeable, android.content.pm.ActivityInfo a, float dp, int[] min, int width, int height) {
        int o = orientation(a);
        boolean shaped = !resizeable || o != 0;
        int w, h;
        if (size != null && size.matches("[0-9.]+x[0-9.]+")) {
            String[] wh = size.split("x");
            w = Math.round(Float.parseFloat(wh[0]) * dp);
            h = Math.round(Float.parseFloat(wh[1]) * dp);
            if (o == 1 && w > h || o == 2 && h > w) { int t = w; w = h; h = t; }
            if (shaped) {
                float[] lim = limits(a);
                float rl = Math.max(w, h) / (float) Math.max(1, Math.min(w, h));
                if (lim[1] > 0 && rl > lim[1]) { if (w >= h) w = Math.round(h * lim[1]); else h = Math.round(w * lim[1]); }
                else if (lim[0] > 0 && rl < lim[0]) { if (w >= h) h = Math.round(w / lim[0]); else w = Math.round(h / lim[0]); }
            }
        } else if (shaped) {
            float[] lim = limits(a);
            float sr = width / (float) height;
            float r = o == 1 ? Math.min(sr, 1 / sr) : o == 2 ? Math.max(sr, 1 / sr) : sr;
            float rl = Math.max(r, 1 / r);
            if (lim[1] > 0) rl = Math.min(rl, lim[1]);
            if (lim[0] > 0) rl = Math.max(rl, lim[0]);
            r = r >= 1 ? rl : 1 / rl;
            float bw = width * 0.75f, bh = height * 0.75f;
            w = Math.round(Math.min(bw, bh * r));
            h = Math.round(w / r);
        } else return null;
        int[] most = largest(width, height);
        return new int[] {Math.max(min[0], Math.min(most[0], w)), Math.max(min[1], Math.min(most[1], h))};
    }

    /** The app's next window for AHL Settings, {width, height} in the screen's pixels: "start", "least", "most", "screen"; whether the desktop leaves its size to it ("sized") and opens it where it was ("placed"). Without them: an app with no window of its own. */
    static void window(android.content.Context ctx, String pkg, android.os.Bundle r) {
        android.content.pm.PackageManager pm = ctx.getPackageManager();
        android.content.Intent launch = pm.getLaunchIntentForPackage(pkg);
        android.content.pm.ActivityInfo a = launch == null ? null : launch.resolveActivityInfo(pm, 0);
        if (a == null) return;
        android.util.DisplayMetrics m = new android.util.DisplayMetrics();
        ctx.getSystemService(android.hardware.display.DisplayManager.class).getDisplay(android.view.Display.DEFAULT_DISPLAY).getRealMetrics(m);
        int[] min = least(ctx, a, m.density), most = largest(m.widthPixels, m.heightPixels);
        // as ActivityRecord.isResizeable
        boolean resizeable = android.content.pm.ActivityInfo.isResizeableMode(a.resizeMode) || a.supportsPictureInPicture();
        int[] start = startSize(AppConfig.get(pkg, "size"), resizeable, a, m.density, min, m.widthPixels, m.heightPixels);
        if (start == null) start = defaultSize(a, m.density, m.widthPixels, m.heightPixels);
        r.putIntArray("start", start);
        r.putIntArray("least", min);
        r.putIntArray("most", most);
        r.putIntArray("screen", new int[] {m.widthPixels, m.heightPixels});
        r.putBoolean("sized", !maximizes);
        r.putBoolean("placed", restoresPlace && !maximizes);
    }

    /** the activity's smallest window (px): its WindowLayout, else the display's default (DisplayContent.getMinimalTaskSizeDp) */
    private static int[] least(android.content.Context ctx, android.content.pm.ActivityInfo a, float density) {
        android.content.res.Resources res = ctx.getResources();
        int fallback = (int) (res.getDimension(res.getIdentifier("default_minimal_size_resizable_task", "dimen", "android")) / res.getDisplayMetrics().density * density);
        android.content.pm.ActivityInfo.WindowLayout l = a.windowLayout;
        return new int[] {l != null && l.minWidth >= 0 ? l.minWidth : fallback, l != null && l.minHeight >= 0 ? l.minHeight : fallback};
    }

    /** WindowManager's own size of a resizable app's first window (LaunchParamsUtil.getDefaultFreeformSize): the activity's WindowLayout, else a phone's upright, within the display's shape and the activity's ratio limits */
    private static int[] defaultSize(android.content.pm.ActivityInfo a, float dp, int width, int height) {
        android.content.pm.ActivityInfo.WindowLayout l = a.windowLayout;
        int tall = Math.min(width, height), narrow = tall * tall / Math.max(width, height);
        int w = Math.min(narrow, Math.max((int) (412 * dp + 0.5f), l == null ? -1 : l.minWidth));
        int h = Math.min(tall, Math.max((int) (732 * dp + 0.5f), l == null ? -1 : l.minHeight));
        float[] lim = limits(a);
        float r = Math.max(w, h) / (float) Math.min(w, h);
        if (lim[0] >= 1 && r < lim[0]) w = (int) (h / lim[0] + 0.5f);
        else if (lim[1] >= 1 && r > lim[1]) w = (int) (h / lim[1] + 0.5f);
        if (l == null || !l.hasSpecifiedSize()) return new int[] {w, h};
        return new int[] {l.width > 0 ? l.width : l.widthFraction > 0 ? (int) (width * l.widthFraction) : w,
                l.height > 0 ? l.height : l.heightFraction > 0 ? (int) (height * l.heightFraction) : h};
    }

    /** the size of the app's next window, in the screen's pixels, as AppConfig keeps it (dp) */
    static String size(android.content.Context ctx, int width, int height) {
        android.util.DisplayMetrics m = new android.util.DisplayMetrics();
        ctx.getSystemService(android.hardware.display.DisplayManager.class).getDisplay(android.view.Display.DEFAULT_DISPLAY).getRealMetrics(m);
        return dp(width, height, m.density);
    }
    private static String dp(int width, int height, float density) {
        java.text.DecimalFormat f = new java.text.DecimalFormat("0.##", java.text.DecimalFormatSymbols.getInstance(java.util.Locale.ROOT));
        return f.format(width / (double) density) + "x" + f.format(height / (double) density);
    }

    /** Picture-in-picture as WMShell's PiP places it: bottom right, 16 dp from the edges, shorter edge 23 % of the display's (at least 108 dp), at the app's aspect ratio within 1:2.39 to 2.39:1 (none: 16:9) */
    private static void pip(com.android.server.wm.ActivityTaskManagerService atm, int id, boolean on) {
        ActivityManager.RunningTaskInfo me = info(atm, id);
        // the pinned task is told before its transition put it there
        for (int i = 0; i < 20 && (me == null || me.configuration.windowConfiguration.getWindowingMode() != WindowConfiguration.WINDOWING_MODE_PINNED); i++) {
            android.os.SystemClock.sleep(50);
            me = info(atm, id);
        }
        if (me == null || me.configuration.windowConfiguration.getWindowingMode() != WindowConfiguration.WINDOWING_MODE_PINNED) {
            D.log("desktop tasks: task " + id + " pinned, but not in the pinned mode: " + (me == null ? "gone" : me.configuration.windowConfiguration));
            return;
        }
        pinned.add(id);
        placePip(atm, me);
        send("pip " + id + " on");
    }

    /** the pinned task's bounds and controls by its activity's parameters */
    private static void placePip(com.android.server.wm.ActivityTaskManagerService atm, ActivityManager.RunningTaskInfo me) {
        Rect max = me.configuration.windowConfiguration.getMaxBounds();
        float density = me.configuration.densityDpi / (float) android.util.DisplayMetrics.DENSITY_DEFAULT;
        float ar = 16f / 9f;
        android.app.PictureInPictureParams params = me.pictureInPictureParams;
        if (params != null && params.hasSetAspectRatio()) ar = Math.max(1f / 2.39f, Math.min(2.39f, params.getAspectRatioFloat()));
        float edge = Math.max(108 * density, Math.min(max.width(), max.height()) * 0.23f);
        int w = Math.round(ar >= 1 ? edge * ar : edge), h = Math.round(ar >= 1 ? edge : edge / ar);
        // the app's own size for it (<layout> minWidth, minHeight), as PhoneSizeSpecSource's override: at least 48 dp, at the aspect ratio
        android.content.pm.ActivityInfo.WindowLayout l = me.topActivityInfo != null ? me.topActivityInfo.windowLayout : null;
        if (l != null && l.minWidth > 0 && l.minHeight > 0) {
            int least = Math.round(48 * density);
            w = Math.max(l.minWidth, least);
            h = Math.max(l.minHeight, least);
            if (w / (float) h > ar) h = (int) (w / ar); else w = (int) (h * ar);
        }
        int inset = Math.round(16 * density);
        Rect b = new Rect(max.right - inset - w, max.bottom - inset - h, max.right - inset, max.bottom - inset);
        if (!b.equals(me.configuration.windowConfiguration.getBounds())) {
            android.window.WindowContainerTransaction wct = new android.window.WindowContainerTransaction();
            wct.setBounds(me.token, b);
            try { atm.getWindowOrganizerController().applyTransaction(wct); }
            catch (android.os.RemoteException e) { throw e.rethrowAsRuntimeException(); }
        }
        D.log("desktop tasks: task " + me.taskId + " in picture-in-picture: " + b.toShortString() + " (aspect ratio " + ar + ")");
        WindowBar.pip(me.taskId, true, params);
    }

    private static void unpinned(com.android.server.wm.ActivityTaskManagerService atm) {
        for (Integer id : new java.util.ArrayList<>(pinned)) {
            ActivityManager.RunningTaskInfo me = info(atm, id);
            if (me != null && me.configuration.windowConfiguration.getWindowingMode() == WindowConfiguration.WINDOWING_MODE_PINNED) continue;
            pinned.remove(id);
            D.log("desktop tasks: task " + id + " out of picture-in-picture");
            WindowBar.pip(id, false, null);
            send("pip " + id + " off");
        }
    }

    /** Android's PiP controls (WindowBar): back to the full window (expand) or closed (task removed) */
    static void pipControl(int id, boolean expand) {
        if (served == null) return;
        TASKS.execute(() -> {
            long token = Binder.clearCallingIdentity();
            try {
                ActivityManager.RunningTaskInfo me = info(served, id);
                if (me == null || !pinned.contains(id)) return;
                if (!expand) { D.log("desktop tasks: task " + id + ": picture-in-picture closed"); close(served, id); return; }
                D.log("desktop tasks: task " + id + ": picture-in-picture back to the full window");
                served.setFocusedTask(expandPip(served, me));
            } catch (RuntimeException e) {
                D.warn("desktop tasks: task " + id + " picture-in-picture: " + e);
            } finally { Binder.restoreCallingIdentity(token); }
        });
    }

    /** Out of picture-in-picture; the task its activity is in then: the one it was in before, where that still is (Task.setWindowingMode moves it there), else its own at the window's bounds */
    private static int expandPip(com.android.server.wm.ActivityTaskManagerService atm, ActivityManager.RunningTaskInfo me) {
        int before = me.lastParentTaskIdBeforePip;
        boolean back = before > 0 && before != me.taskId && info(atm, before) != null;
        android.window.WindowContainerTransaction wct = new android.window.WindowContainerTransaction();
        wct.setActivityWindowingMode(me.token, WindowConfiguration.WINDOWING_MODE_UNDEFINED);
        wct.setWindowingMode(me.token, WindowConfiguration.WINDOWING_MODE_UNDEFINED);
        if (!back) {
            Rect max = me.configuration.windowConfiguration.getMaxBounds(), b = windowed.get(me.taskId);
            wct.setBounds(me.token, b != null ? b : new Rect(max.width() / 5, max.height() / 5, max.width() * 4 / 5, max.height() * 4 / 5));
        }
        try { atm.getWindowOrganizerController().applyTransaction(wct); }
        catch (android.os.RemoteException e) { throw e.rethrowAsRuntimeException(); }
        if (back) D.log("desktop tasks: task " + me.taskId + ": its activity is back in task " + before);
        return back ? before : me.taskId;
    }

    // the height (px) a task's configuration is of, where the desktop's on-screen keyboard gave the window another. Wayland does not tell the keyboard's height
    private static final java.util.Map<Integer, Integer> lowered = new java.util.concurrent.ConcurrentHashMap<>();
    // DesktopInput.editors() when the window last got higher or another width; the tasks whose window got its height back since a text field had the input
    private static final java.util.Map<Integer, Integer> fieldsBefore = new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.Set<Integer> keyboards = java.util.concurrent.ConcurrentHashMap.newKeySet();
    private static final java.util.Map<Integer, Room> rooms = new java.util.concurrent.ConcurrentHashMap<>();   // the windows the desktop sizes

    /** The height the desktop has for a window of this width, and whether its on-screen keyboard takes some of it now */
    private static final class Room {
        int width, height, whole;   // now (px), and the most it had
        int beside;                 // what the desktop keeps of the display's height beside that (its panels)
        volatile boolean under, closing;   // above the keyboard; the user closed that, the size is yet to come
    }

    private static final java.util.Map<Integer, int[]> above = new java.util.concurrent.ConcurrentHashMap<>();   // width -> a window's height above the keyboard, and without it

    /** The desktop's on-screen keyboard is open at the active window, as far as its height tells */
    static boolean keyboardOpen() { Room r = rooms.get(active); return r != null && r.under; }

    /**
     * The window gets the size TO: lower than it was with a text field on is above the keyboard, and so is another window of that size, whose field may come later or which may be new
     * there. When the display turns below an open keyboard, what the desktop kept beside the window tells its whole height.
     * Only on a phone or tablet: a computer's windows get lower for other reasons, as tiles do, and its Back is the app's.
     */
    private static void room(int id, Rect b, Rect to, Rect display, boolean typed) {
        if (!Handheld.is()) return;
        Room r = rooms.get(id);
        boolean was = r != null && r.under;
        if (r == null || r.width != to.width()) {
            int whole = was ? display.height() - r.beside : r == null && b.width() == to.width() ? b.height() : 0;
            r = new Room();
            r.width = to.width();
            r.whole = whole;
        }
        int[] k = above.get(r.width);
        boolean known = k != null && k[0] == to.height();
        if (r.closing && to.height() > r.height) above.put(r.width, new int[] {r.height, to.height()});
        r.height = to.height();
        r.whole = Math.max(Math.max(r.whole, r.height), known ? k[1] : 0);
        r.beside = display.height() - r.whole;
        r.under = r.height < r.whole && (typed || was || known);
        r.closing = false;
        if (r.under) above.put(r.width, new int[] {r.height, r.whole});
        rooms.put(id, r);
    }

    /** The active window's activity has OnBackInvokedCallback; one without gets Back as KEYCODE_BACK */
    static boolean backCallbacks() {
        ActivityManager.RunningTaskInfo t = info(served, active);
        return t != null && t.topActivityInfo != null && android.window.WindowOnBackInvokedDispatcher.isOnBackInvokedCallbackEnabled(
                t.topActivityInfo, t.topActivityInfo.applicationInfo, () -> null);
    }

    /** The user closed it. A window that stays as low was lower for another reason: its next Back is the app's. */
    static void keyboardClosed() {
        Room r = rooms.get(active);
        if (r == null) return;
        r.under = false;
        r.closing = true;
        above.remove(r.width);   // until the window gets its height back
    }

    /**
     * An on-screen keyboard of the desktop makes a maximized window lower, and higher again. A device's keyboard changes no configuration, so no activity is made again and what was typed
     * stays: the task keeps the screen size of its configuration, as WMShell's split screen keeps it when the keyboard moves a task (SplitLayout.applyLayoutOffsetTarget). The app is laid
     * out in the bounds either way; the next size that is no keyboard's gives the task its own configuration again.
     * The desktop's size comes some time after the text field that called the keyboard, which may have gone by then: the new configuration makes the activity again, its field calls the
     * keyboard again, and so on without end. So once a window got its height back after a text field had the input, a lower size is the keyboard's until the window has another width.
     */
    private static void keyboard(android.window.WindowContainerTransaction wct, ActivityManager.RunningTaskInfo me, Rect b, Rect to, Rect display, boolean byDesktop) {
        Room r = rooms.get(me.taskId);
        boolean below = r != null && r.closing;   // until now: the user closed it
        int id = me.taskId, whole = lowered.getOrDefault(id, b.height()), fields = DesktopInput.editors();
        boolean kept = lowered.containsKey(id), height = byDesktop && to.width() == b.width(), higher = to.height() > b.height();
        boolean keep = height && to.height() != whole
                && (DesktopInput.editor() || below || to.height() < whole && (kept && higher || keyboards.contains(id)));   // (the text field may go before the keyboard has gone)
        if (!height) keyboards.remove(id);
        else if (higher && !kept && fields != fieldsBefore.getOrDefault(id, fields)) keyboards.add(id);
        if (higher || !height) fieldsBefore.put(id, fields);
        if (keep) {
            lowered.put(id, whole);
            wct.setScreenSizeDp(me.token, me.configuration.screenWidthDp, me.configuration.screenHeightDp);
        } else if (kept) {
            lowered.remove(id);
            wct.setScreenSizeDp(me.token, android.content.res.Configuration.SCREEN_WIDTH_DP_UNDEFINED, android.content.res.Configuration.SCREEN_HEIGHT_DP_UNDEFINED);
        }
        if (byDesktop) room(id, b, to, display, keep || DesktopInput.editor()); else rooms.remove(id);
        DesktopInput.keyboard();
        if (keep != kept) D.log("desktop tasks: task " + id + (keep ? (to.height() < whole ? " lower" : " higher") + " while its user types: keeps its configuration" : " has the configuration of its size"));
    }

    /** the desktop's size of the window (W x H) is the task's, within the display; answer: the bridge waits for one (another "kept" would answer the desktop's configure before the app drew its size); user: not of the display's turn */
    private static void resize(com.android.server.wm.ActivityTaskManagerService atm, int id, int width, int height, boolean answer, boolean user) {
        ActivityManager.RunningTaskInfo me = info(atm, id);
        if (!freeform(me)) { if (answer) send("kept " + id); return; }
        Rect b = me.configuration.windowConfiguration.getBounds(), max = me.configuration.windowConfiguration.getMaxBounds();
        int[] min = minSize(me);
        Rect to = new Rect(b.left, b.top, b.left + Math.max(min[0], Math.min(width, max.width())),
                b.top + Math.max(min[1], Math.min(height, max.height())));
        to.offset(Math.min(0, max.right - to.right), Math.min(0, max.bottom - to.bottom));
        String st = states.getOrDefault(id, "");
        boolean byDesktop = st.contains("maximized") || st.contains("fullscreen") || st.contains("tiled");
        if (to.equals(b)) {
            if (byDesktop && !rooms.containsKey(id)) room(id, b, to, max, false);
            if (answer) send("kept " + id);
            return;
        }
        D.log("desktop tasks: task " + id + " " + b.toShortString() + " resized: " + to.toShortString());
        windowed.put(id, new Rect(to));
        if (!byDesktop) {
            int[] f = free.get(id), size = logical(width, height);
            // the window's own size anew (after maximized, on another scale or a turned display) is no choice of the user's
            boolean same = f != null && near(size, f[0], f[1]), held = f != null && near(size, f[2], f[3]);
            free(id, same || held || !user && f != null ? f : size, to);
            boolean chosen = user && (same ? lastSize.containsKey(id) && to.width() >= width && to.height() >= height : !held);
            float density = me.configuration.densityDpi / (float) android.util.DisplayMetrics.DENSITY_DEFAULT;
            int[] hs = own.containsKey(id) ? WindowBar.heights(id) : new int[2];
            if (chosen && !keepsPlace(pkgOf.getOrDefault(id, ""))) lastSize.put(id, Math.round(to.width() / density) + "x" + Math.round((to.height() - hs[0] - hs[1]) / density));
        }
        // the bounds as WMShell's caption drag sets them: resizeTask's change transition screenshot lay over the window for a frame, showing its content twice
        android.window.WindowContainerTransaction wct = new android.window.WindowContainerTransaction();
        wct.setBounds(me.token, to);
        keyboard(wct, me, b, to, max, byDesktop);
        synchronized (WindowBar.FIT) {
            if (own.containsKey(id)) WindowBar.fit(wct, id, me.token, to);
            try { atm.getWindowOrganizerController().applyTransaction(wct); }
            catch (android.os.RemoteException e) { throw e.rethrowAsRuntimeException(); }
        }
        OverlayArea.follow(id);
        // the bridge may tell the desktop's next size while the app draws this one: the task follows each frame of a drag
        if (answer) send("applied " + id);
    }

    /** The display has another size: a window the desktop sizes gets the size asked for (the display before may have cut it), any other has its own, within the display */
    static void displayChanged() {
        RESIZE.execute(() -> {
            for (ActivityManager.RunningTaskInfo i : served.getTasks(Integer.MAX_VALUE)) {
                if (!freeform(i) || !told.getOrDefault(i.taskId, "").startsWith("app ")) continue;
                String st = states.getOrDefault(i.taskId, "");
                Rect b = i.configuration.windowConfiguration.getBounds();
                int[] a = null, f = free.get(i.taskId);
                if (st.contains("maximized") || st.contains("fullscreen") || st.contains("tiled")) a = asked.get(i.taskId);
                else if (turnedByDesktop.contains(i.taskId)) continue;   // the desktop fitted it itself (KWin)
                else if (f != null && !near(logical(b.width(), b.height()), f[0], f[1])) {
                    a = new int[] {Math.round(f[0] * DesktopDensity.scale()), Math.round(f[1] * DesktopDensity.scale())};
                    D.log("desktop tasks: task " + i.taskId + " has its own size again where the display holds it: " + a[0] + "x" + a[1]);
                }
                try { resize(served, i.taskId, a != null ? a[0] : b.width(), a != null ? a[1] : b.height(), false, false); }
                catch (RuntimeException e) { D.warn("desktop tasks: task " + i.taskId + " on the turned display: " + e); }
            }
        });
        TASKS.execute(() -> {
            for (int id : pinned) {
                ActivityManager.RunningTaskInfo me = info(served, id);
                if (me != null && me.configuration.windowConfiguration.getWindowingMode() == WindowConfiguration.WINDOWING_MODE_PINNED) placePip(served, me);
            }
        });
    }

    /** "APPID TITLE" of the windows of the system's dialogs of no task (crash or ANR): the package android shows them */
    private static String system(android.content.Context ctx) {
        CharSequence label = "android";
        try {
            label = ctx.getPackageManager().getApplicationLabel(ctx.getPackageManager().getApplicationInfo("android", 0));
        } catch (android.content.pm.PackageManager.NameNotFoundException e) { }
        systemLabel = label.toString().replace('\n', ' ');
        return "android "  + systemLabel;
    }

    private static String app(android.content.Context ctx, ActivityManager.RunningTaskInfo i) {
        ComponentName base = i.baseActivity != null ? i.baseActivity : i.topActivity;
        if (base == null) return null;
        String pkg = base.getPackageName();
        CharSequence label = i.taskDescription != null ? i.taskDescription.getLabel() : null;
        if (label == null) {
            label = pkg;
            try {
                label = ctx.getPackageManager().getApplicationLabel(ctx.getPackageManager().getApplicationInfo(pkg, 0));
            } catch (android.content.pm.PackageManager.NameNotFoundException e) { }
        }
        return pkg + " " + title(label);   // the windows' app id is the package: its entry's StartupWMClass, by which the desktop has the icon
    }

    /** An app's text as a window's title: one line, of a length a title bar can show (an app may give any) */
    private static String title(CharSequence label) {
        return android.text.TextUtils.trimToSize(label, 1000).toString().replace('\n', ' ');
    }
}

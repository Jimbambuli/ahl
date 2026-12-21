package ahl;

import android.app.ActivityManager;
import android.app.ActivityTaskManager;
import android.app.WindowConfiguration;
import android.content.ComponentName;
import android.graphics.Rect;
import android.net.LocalServerSocket;
import android.net.LocalSocket;
import android.net.LocalSocketAddress;
import android.os.Binder;
import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;

/**
 * The desktop's side of the tasks' windows (AHL draft 7.2 §8, §9). The Wayland bridge (composer3 with its Wayland frame
 * composer, a HAL process) shows every task SurfaceFlinger names in its layers (the task id WMS sets on a task's surface,
 * frameworks-native-0022) as an xdg_toplevel and tells this class what the desktop does with the window; this is the part
 * of WMShell's window decoration on a device with a caption: closing the window removes the task
 * (ActivityTaskManagerService.removeTask, as the caption's close button), activating it focuses the task (setFocusedTask),
 * resizing it resizes the task (the bounds of a window container transaction, as the caption's drag); and of WMShell's desktop mode: a new freeform task goes
 * to a free place of the display (as large as the desktop's output, the bridge's display), because the bridge shows each
 * window's part of one composed display;
 * the desktop is right (§9): a task Android brought to the front whose activation the desktop refused gives the focus back
 * to the active one. It tells the bridge what a task is as soon as Android knows it (ITaskStackListener, as WMShell
 * learns of tasks; on the bridge's connection once for every task there is), and the bridge makes a task's window only then:
 * a task of an app is a window named as the app, with the desktop's app id (the package, in a Flatpak with the launcher's
 * prefix, as the desktop entries name it: DesktopEntries) and the title (its task description's label, else the app's);
 * the home task is no window of the desktop (draft 7.2 §8).
 * Activation (draft §9, xdg-activation-v1): a window of the desktop takes the focus only when the user wants it; what shows
 * that is the desktop launcher's token (ahl's XDG_ACTIVATION_TOKEN, given to the start through AppConfig) or a start
 * by the app the user works in: the caller of the start (as ActivityInterceptorCallback.onActivityLaunched has it, the
 * product's place among the start interceptors) is the app of the task the desktop has active, or the system starts a
 * dialog that app asked for (BiometricPrompt's, systemStartFor). The bridge turns that into
 * an activation the compositor decides on; Android's own choice (the started task is in front) is not the desktop's.
 * Resizing (as WMShell's drag of a caption's edge, DragPositioningCallback: the task takes the bounds of the drag's latest
 * position): the bridge tells one size at a time, the next (the desktop's latest) once this class applied it ("applied") or
 * kept it ("kept") or the window shows it, so the task follows the drag with the latest size while the app draws the one
 * before; a size that a newer one replaced before it was applied is not applied any more.
 * The display's density is the desktop's scale (the bridge's "scale", 1/120): 160 dpi per logical pixel of the desktop, so a
 * dp is a logical pixel of the desktop, through WindowManager's forced density (the user's display size, as Settings sets it).
 * The desktop's focus is Android's (owner's decision 17.12.2026, G8a): while the desktop has no window of the world active (the
 * user activated another program's, the bridge's "outside"), no window of the display has Android's focus either
 * (WindowManagerInternal.setDisplayFocusedOutside, frameworks-base-0033): the app's window loses it as on a device when the
 * focus goes elsewhere (onWindowFocusChanged(false)); "inside" (a window of the world active again) gives it back.
 * HOME (the home key, the intent HOME: the home screen's activity started) minimizes every window of the world's apps, as
 * the desktop's "show the desktop" (owner's decision 17.12.2026, G8c): the home screen is no window, the apps' activities
 * stop behind it as on a device.
 * Lines on /dev/socket/desktop/tasks (the bridge's connection): in "close ID" (of a system dialog's window, ID < 0: Back to
 * it, closeDialog), "focus ID", "blur ID", "outside", "inside",
 * "refused ID ACTIVE", "owner UID" (an app's window of no task that is no popup of a window of its app: the bridge makes it a
 * toplevel of its own, named as the app of UID: answered "owner UID APPID TITLE"),
 * "clip offer N TYPES" (the desktop's selection, DesktopClipboard), "dialog ID W H [UID]" (a window of a system's
 * dialog of no task, ID < 0: made, or its new size in display pixels; "gone ID" when it went: the dialog's caption, WindowBar;
 * with UID an app's window of no task that is a toplevel of its own: the same caption, named as the app),
 * "resize ID W H" (display pixels), "scale S", "decoration ID client|server" (what the compositor does with the window) and
 * "state ID [maximized] [fullscreen] [tiled]" (both for the world's bars, WindowBar; others are only reported: "gone",
 * "shown", "hidden": Android hides the task, its window stays with its last frame until the task is shown again; the
 * desktop's activation of it, "focus", brings the task to the front); out "kept ID" (a resize
 * left the task's size as it was: the bridge answers the desktop's configure with the window as it is), "applied ID" (a
 * resize applied to the task: the bridge may tell the next size), "aspect ID RATIO BARS" (a non-resizable app's
 * aspect ratio: its floating window keeps it, tellAspect), "ratio ID LO HI ORIENT BARS" (another app's limits of it), "pointer ID touch|mouse"
 * (after "app": the pointer over its window is a finger, the app's setting "mouse", or the mouse), "gestures ID on|off" (after
 * "app" and when the starter changes it: Ctrl + wheel over its window are two fingers' touch gestures, the app's setting
 * "gestures", off: the wheel), "keymap ID on TOP BOTTOM [BINDINGS]|off" (the world's bars' heights in the window; after "app", when the starter changes the app's key mapping
 * and when its editor opens or closes: KeyMapping, tellKeymap), "app ID APPID TITLE" (again when
 * the title changes), "minsize ID W H" (after "app" and when it changes: the task's minimal size in display pixels, which
 * the desktop's window keeps), "decoration ID client|server" (before "app" and when the starter changes it: the decoration of the
 * window the user's window bar asks for, AppConfig.bar: "back" is drawn by the world, client side; "system" and "nav" are the
 * desktop's, server side, where the compositor has them), "icon ID SIZE" (before "app": the icon of the task's app,
 * its pixels in a memfd with the line, tellIcon), "home ID", "removed ID", "frames ID on|off"
 * (AHL Settings watches the window's frames: in "frames ID ...", Performance), "activate ID TOKEN"
 * (started from the launcher with TOKEN), "launched ID BY" (started by the app of task BY, the desktop's active one),
 * "system APPID TITLE" (at the connection: the windows of the system's dialogs of no task, which the bridge shows without a
 * word on each but "dialog", AHL draft 7.3 §8); and what a window's bar asks of the desktop (request): "move ID" (also of a
 * system dialog's window), "edge ID EDGES",
 * "menu ID X Y", "minimize ID", "maximize ID on|off" (and "close": the task removed as the bridge's "close"); in "keymap ID
 * edit" (F12 on a window whose app's key mapping is on: its editor opens or closes, keymapEdit); "clip receive N
 * TYPE" and "clip set T H" with a descriptor (the clipboard, DesktopClipboard); "drag ..." both ways (drag and drop,
 * DesktopDrag); "ime ..." both ways (the desktop's text input and the world's input method, DesktopInput).
 * The world's bars of the windows (caption, navigation bar) are WindowBar's; it hears the bar, the decoration, the state, the
 * title and the desktop's active window from here.
 * The shell's "cmd ahl.desktop_tasks request ID move|edge|menu|minimize|maximize|close [ARGS]" asks the same (tests,
 * debugging: the window bar of the world is the caller in the product).
 */
final class DesktopTasks {
    private DesktopTasks() {}

    static final String SOCKET = "/dev/socket/desktop/tasks";   // device-world.sh makes the directory; box.sh hal gives it the composer

    private static LocalSocket listening;   // kept: its descriptor is the server socket's (a collected LocalSocket closes it)

    // the tasks' lines are made on this thread: ATMS calls a local listener under its lock (TaskChangeNotificationController
    // forAllLocalListeners), where getTasks and resizeTask must not run
    private static final java.util.concurrent.ExecutorService TASKS = java.util.concurrent.Executors.newSingleThreadExecutor(
            r -> { Thread t = new Thread(r, "desktop-tasks-told"); t.setDaemon(true); return t; });
    private static OutputStream bridge;   // the bridge's connection (TASKS and the connection's thread write, under DesktopTasks)
    private static LocalSocket bridgeSocket;   // its socket: descriptors go with a line ("icon")
    private static final java.util.Set<Integer> untold = new java.util.HashSet<>();   // created, its kind (home or app) not yet known
    private static final java.util.Map<Integer, String> told = new java.util.HashMap<>();   // the line told for a task
    private static final java.util.Map<Integer, String> keymaps = new java.util.HashMap<>();   // the "keymap" line told (TASKS)
    private static final java.util.Set<Integer> dialogs = java.util.concurrent.ConcurrentHashMap.newKeySet();   // the bridge's system dialogs' windows
    private static volatile String systemLabel = "android";   // the system's name: the title of its dialogs' windows
    // the desktop launcher's activation token of the start of a package that is under way (the shell's, AppConfig)
    private static final java.util.Map<String, String> launcherTokens = new java.util.concurrent.ConcurrentHashMap<>();
    private static volatile int active;   // the task whose window the desktop has active ("focus"), 0 for none
    // the task a start the user wanted is bringing up ("activate", "launched"), until the desktop activates or refuses a window
    private static volatile int wanted;
    // resizes of the desktop: the latest size of a task not yet applied (W, H), applied on RESIZE in the order they came
    private static final java.util.Map<Integer, int[]> sizes = new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.concurrent.ExecutorService RESIZE = java.util.concurrent.Executors.newSingleThreadExecutor(
            r -> { Thread t = new Thread(r, "desktop-tasks-resize"); t.setDaemon(true); return t; });

    // the system's start of a dialog for an app that is under way: its package, the app's uid (DesktopStatusBar:
    // BiometricPrompt's dialog, which the app asked for)
    private static final java.util.Map<String, Integer> startsFor = new java.util.concurrent.ConcurrentHashMap<>();

    /**
     * the system's next start of pkg is a dialog for the app of uid (DesktopStatusBar: BiometricPrompt's, which that app
     * asked for): as the app's own start, its window is activated if that app's is the desktop's active one ("launched")
     */
    static void systemStartFor(String pkg, int uid) { if (uid < 0) startsFor.remove(pkg); else startsFor.put(pkg, uid); }

    /** the launcher's activation token of the shell's next start of pkg (null: none any more) */
    static void launcherToken(String pkg, String token) {
        if (token == null || token.isEmpty()) launcherTokens.remove(pkg); else launcherTokens.put(pkg, token);
    }

    private static com.android.server.wm.ActivityTaskManagerService served;   // serve's, for retell
    private static android.content.Context servedCtx;

    /** the windows of pkg's tasks get their app id again (its desktop entry came) */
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
        LocalSocket l = listening = new LocalSocket(LocalSocket.SOCKET_STREAM);
        l.bind(new LocalSocketAddress(SOCKET, LocalSocketAddress.Namespace.FILESYSTEM));
        LocalServerSocket srv = new LocalServerSocket(l.getFileDescriptor());
        Broker.SERVICES.put(COMMANDS, new Commands());   // apps do not find it (Broker.Sm.canFind: "ahl.")
        WindowBar.start(ctx);
        DesktopBack.start(ctx);
        atm.registerTaskStackListener(new android.app.TaskStackListener() {
            @Override public void onTaskCreated(int id, ComponentName c) {
                final long at = android.os.SystemClock.uptimeMillis();
                TASKS.execute(() -> {
                    D.log("desktop tasks: onTaskCreated " + id + " " + (c != null ? c.flattenToShortString() : "") + " at uptime " + at + " ms");
                    if (c != null) Splash.appStep(c.getPackageName(), 1, "task");
                    if (told.containsKey(id)) return;   // told twice: a root task reused as the leaf task (Task.reuseAsLeafTask)
                    untold.add(id);
                    tellUntold(atm, ctx);
                });
            }
            // a new task's activity type is known once its activity is in it: after it is created, by the next change
            @Override public void onTaskStackChanged() { TASKS.execute(() -> { tellUntold(atm, ctx); tellMinSizes(atm); tellKeymaps(atm); }); }
            @Override public void onTaskMovedToFront(ActivityManager.RunningTaskInfo i) { TASKS.execute(() -> tellUntold(atm, ctx)); }
            @Override public void onTaskDescriptionChanged(ActivityManager.RunningTaskInfo i) {
                TASKS.execute(() -> { if (told.containsKey(i.taskId)) tell(atm, ctx, i, false); else tellUntold(atm, ctx); });
            }
            // a task moved to the back (Activity.moveTaskToBack, the back key at a task's root activity): hidden by Android, it
            // is minimized on the desktop, as AOSP's desktop mode minimizes a task the back key leaves; a task that another
            // one covers keeps its window (the bridge's "hidden": its last frame) and is no minimized one
            @Override public void onTaskMovedToBack(ActivityManager.RunningTaskInfo i) {
                TASKS.execute(() -> {
                    if (!told.getOrDefault(i.taskId, "").startsWith("app ")) return;
                    D.log("desktop tasks: task " + i.taskId + " moved to the back: its window minimized");
                    send("minimize " + i.taskId);
                });
            }
            // picture-in-picture (Activity.enterPictureInPictureMode: the task is pinned): WMShell's part, PiP
            @Override public void onActivityPinned(String pkg, int userId, int id, int rootTaskId) {
                TASKS.execute(() -> pip(atm, id, true));
            }
            @Override public void onActivityUnpinned() { TASKS.execute(() -> unpinned(atm)); }
            @Override public void onTaskRemoved(int id) {
                TASKS.execute(() -> {
                    remember(id);
                    own.remove(id);
                    grown.remove(id);
                    placed.remove(id);
                    shownTasks.remove(id);
                    shapeForgotten.remove(id);
                    synchronized (DesktopTasks.class) { aspects.remove(id); aspectBars.remove(id); }
                    pkgOf.remove(id);
                    fixed.remove(id);
                    states.remove(id);
                    pinned.remove(id);
                    windowed.remove(id);
                    untold.remove(id);
                    bars.remove(id);
                    minSizes.remove(id);
                    icons.remove(id);
                    keymaps.remove(id);
                    WindowBar.removed(id);
                    if (wanted == id) wanted = 0;
                    if (told.remove(id) != null) send("removed " + id);
                });
            }
        });
        // the start of an activity, with its caller: the product's start interceptor (ActivityStarter.postStartActivityProcessing
        // calls it for a started activity and for a task brought to the front)
        com.android.server.LocalServices.getService(com.android.server.wm.ActivityTaskManagerInternal.class).registerActivityStartInterceptor(
                com.android.server.wm.ActivityInterceptorCallback.PRODUCT_ORDERED_ID, new com.android.server.wm.ActivityInterceptorCallback() {
            @Override public ActivityInterceptResult onInterceptActivityLaunch(ActivityInterceptorInfo info) { return null; }
            @Override public void onActivityLaunched(android.app.TaskInfo task, android.content.pm.ActivityInfo a, ActivityInterceptorInfo info) {
                final int id = task.taskId, caller = info.getRealCallingUid(), by = active;
                final String pkg = a.packageName;
                final boolean home = task.configuration.windowConfiguration.getActivityType() == WindowConfiguration.ACTIVITY_TYPE_HOME;
                if (!home) placeFirst(atm, id);
                TASKS.execute(() -> { if (home) home(id); else launched(atm, ctx, id, pkg, caller, by); });
            }
        });
        Thread t = new Thread(() -> {
            for (;;) try {
                LocalSocket c = srv.accept();
                D.log("desktop tasks: the Wayland bridge connected");
                synchronized (DesktopTasks.class) { bridge = c.getOutputStream(); bridgeSocket = c; }
                focusedOutside(false);   // the new bridge tells it when the desktop has none of the world's windows active
                for (int d : dialogs) WindowBar.removed(d);   // a new bridge tells its dialogs' windows anew
                dialogs.clear();
                TASKS.execute(() -> send("system " + system(ctx)));   // the windows of the system's dialogs (no task)
                TASKS.execute(() -> { bars.clear(); minSizes.clear(); icons.clear(); keymaps.clear(); DesktopBack.settings(); });   // every window's decoration, minimal size and icon are told again (tell)
                TASKS.execute(() -> {   // every task there is, once: the bridge may have layers of tasks it waits for
                    for (ActivityManager.RunningTaskInfo i : atm.getTasks(Integer.MAX_VALUE)) {
                        untold.remove(i.taskId);
                        if (kind(i) != WindowConfiguration.ACTIVITY_TYPE_UNDEFINED) tell(atm, ctx, i, true); else untold.add(i.taskId);
                    }
                });
                connection(c, atm, ctx);
                synchronized (DesktopTasks.class) { bridge = null; bridgeSocket = null; }
            } catch (java.io.IOException e) { D.warn("desktop tasks: " + e); return; }
        }, "desktop-tasks");
        t.setDaemon(true);
        t.start();
    }

    private static void connection(LocalSocket c, com.android.server.wm.ActivityTaskManagerService atm, android.content.Context ctx) {
        try (c; BufferedReader in = new BufferedReader(new InputStreamReader(c.getInputStream(), StandardCharsets.UTF_8))) {
            for (String line; (line = in.readLine()) != null; ) {
                if (line.startsWith("frames ")) {   // many a second while AHL Settings watches the window: not logged
                    try { Performance.frames(line); } catch (RuntimeException e) { D.warn("desktop tasks: frames: " + e); }
                    continue;
                }
                String[] w = line.split(" ");
                int id;
                try { id = w.length > 1 ? Integer.parseInt(w[1]) : -1; } catch (NumberFormatException e) { id = -1; }
                D.log("desktop tasks: " + (w[0].equals("ime") ? DesktopInput.logged(w) : line));   // (no text of the user's)
                long token = Binder.clearCallingIdentity();
                try {
                    if (w[0].equals("shown") && id > 0) {
                        Splash.tell("done");   // the first window of an app
                        shownTasks.add(id);
                        final int shownId = id;
                        TASKS.execute(() -> grow(atm, shownId));
                    } else if (w[0].equals("close") && id < 0) {
                        closeDialog(id);
                    } else if (w[0].equals("close")) {
                        close(atm, id);
                    } else if (w[0].equals("dialog") && w.length > 3 && id < 0) {   // a system dialog's window: its caption
                        dialogs.add(id);   // (an app's window of no task, a toplevel of its own: the same, the app's name)
                        WindowBar.dialog(id, Integer.parseInt(w[2]), w.length > 4 ? label(ctx, Integer.parseInt(w[4])) : systemLabel);
                    } else if (w[0].equals("gone") && id < 0) {
                        dialogs.remove(id);
                        WindowBar.removed(id);
                    } else if (w[0].equals("decoration") && w.length > 2) {
                        WindowBar.decoration(id, w[2].equals("client"));
                    } else if (w[0].equals("state")) {
                        java.util.List<String> st = java.util.Arrays.asList(w);
                        WindowBar.state(id, st.contains("maximized"), st.contains("fullscreen"));
                        states.put(id, line);
                        String pkg = pkgOf.get(id);
                        if (pkg != null && remembers(pkg)) AppConfig.put(pkg, "fullscreen", st.contains("fullscreen") ? "1" : null);
                        if (pkg != null && st.contains("fullscreen")) forgetShape(id, pkg);
                    } else if (w[0].equals("session") && w.length > 2 && !w[1].matches("-?[0-9]+")) {
                        // the desktop's new session of an app's windows (its app id): kept for its next windows
                        String pkg = w[1].startsWith(DesktopEntries.PREFIX) ? w[1].substring(DesktopEntries.PREFIX.length()) : w[1];
                        if (keepsPlace(pkg) && w[2].matches("[!-~]{1,200}")) AppConfig.put(pkg, "session", w[2]);
                    } else if (w[0].equals("resize") && w.length > 3) {
                        final int task = id;
                        if (sizes.put(task, new int[] {Integer.parseInt(w[2]), Integer.parseInt(w[3])}) == null)
                            RESIZE.execute(() -> {   // the size the desktop asked for last when this runs; later ones queue again
                                int[] size = sizes.remove(task);
                                long t2 = Binder.clearCallingIdentity();
                                try { if (size != null) resize(atm, task, size[0], size[1]); }
                                catch (RuntimeException e) {   // the size stays: the bridge's resize is answered
                                    D.warn("desktop tasks: resize " + task + ": " + e);
                                    send("kept " + task);
                                }
                                finally { Binder.restoreCallingIdentity(t2); }
                            });
                    } else if (w[0].equals("scale") && w.length > 1) {
                        density(id);
                        TASKS.execute(() -> tellMinSizes(atm));   // in display pixels: other ones at the new density
                    } else if (w[0].equals("focus")) {
                        active = id;
                        wanted = 0;
                        WindowBar.focus(id, true);
                        atm.setFocusedTask(id);
                    } else if (w[0].equals("owner") && id >= 0) {
                        final int uid = id;
                        TASKS.execute(() -> owner(ctx, uid));
                    } else if (w[0].equals("clip")) {
                        DesktopClipboard.line(w);
                    } else if (w[0].equals("drag")) {
                        DesktopDrag.line(w);
                    } else if (w[0].equals("keymap") && w.length > 2 && w[2].equals("edit")) {
                        final int task = id;
                        TASKS.execute(() -> keymapEdit(atm, ctx, task));
                    } else if (w[0].equals("ime") && w.length > 1) {
                        DesktopInput.line(w);
                    } else if (w[0].equals("outside") || w[0].equals("inside")) {
                        focusedOutside(w[0].equals("outside"));
                    } else if (w[0].equals("blur")) {
                        if (active == id) active = 0;
                        WindowBar.focus(id, false);
                    } else if (w[0].equals("refused") && w.length > 2 && w[2].matches("[1-9][0-9]*")) {
                        // the desktop did not activate the task Android brought to the front: the active window keeps the focus
                        wanted = 0;
                        atm.setFocusedTask(Integer.parseInt(w[2]));
                    }
                } catch (RuntimeException e) {   // NumberFormatException among them
                    D.warn("desktop tasks: " + line + ": " + e);
                } finally {
                    Binder.restoreCallingIdentity(token);
                }
            }
        } catch (java.io.IOException e) {
            D.warn("desktop tasks: the Wayland bridge's connection: " + e);
        }
    }

    /** the name of the app of uid (its first package's label, a shared user id's), the package without one; the system's name
     *  without a package */
    private static String label(android.content.Context ctx, int uid) {
        android.content.pm.PackageManager pm = ctx.getPackageManager();
        String[] pkgs = pm.getPackagesForUid(uid);
        if (pkgs == null || pkgs.length == 0) return systemLabel;
        try { return pm.getApplicationLabel(pm.getApplicationInfo(pkgs[0], 0)).toString().replace('\n', ' '); }
        catch (android.content.pm.PackageManager.NameNotFoundException e) { return pkgs[0]; }
    }

    /** "owner UID APPID TITLE": the app of uid, whose window of no task (an overlay of an app without a window shown) the bridge
     *  makes a toplevel of its own named as the app (owner's decision 18.12.2026, G3); a uid of several packages (a shared user
     *  id) by its first (TASKS) */
    private static void owner(android.content.Context ctx, int uid) {
        String[] pkgs = ctx.getPackageManager().getPackagesForUid(uid);
        if (pkgs == null || pkgs.length == 0) {
            D.log("desktop tasks: owner " + uid + ": no package of the uid, its window has no name: none");
            return;
        }
        send("owner " + uid + " " + appId(pkgs[0]) + " " + label(ctx, uid));
    }

    /** tells the tasks whose kind became known (TASKS) */
    private static void tellUntold(com.android.server.wm.ActivityTaskManagerService atm, android.content.Context ctx) {
        if (untold.isEmpty()) return;
        for (ActivityManager.RunningTaskInfo i : atm.getTasks(Integer.MAX_VALUE))
            if (untold.contains(i.taskId) && kind(i) != WindowConfiguration.ACTIVITY_TYPE_UNDEFINED) {
                untold.remove(i.taskId);
                tell(atm, ctx, i, true);
            }
    }

    /** "home ID" or "app ID APPID TITLE" of a task (TASKS); a new one goes to a free place first, a told one again on a new title */
    private static void tell(com.android.server.wm.ActivityTaskManagerService atm, android.content.Context ctx,
                             ActivityManager.RunningTaskInfo i, boolean fresh) {
        String line, title = null;
        if (kind(i) == WindowConfiguration.ACTIVITY_TYPE_HOME) {
            // the home task (the starter app's) is Android's, not the desktop's: no window (draft 7.2 §8)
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
        if (line.startsWith("app ") && base != null) tellBar(i.taskId, base.getPackageName());   // its decoration with its window
        if (line.startsWith("app ")) tellMinSize(i);
        if (line.startsWith("app ") && base != null && icons.add(i.taskId)) tellIcon(ctx, i.taskId, base);   // before "app": its toplevel has it from the start
        if (line.startsWith("app ") && base != null && fresh && !pkgOf.containsKey(i.taskId)) tellWindow(i.taskId, base.getPackageName());
        D.log("desktop tasks: told " + line + " at uptime " + android.os.SystemClock.uptimeMillis() + " ms");
        send(line);
        if (line.startsWith("app ") && base != null)   // the starter's setting "mouse as touch": the left button is a finger
            send("pointer " + i.taskId + ("1".equals(AppConfig.get(base.getPackageName(), "mouse")) ? " touch" : " mouse"));
        if (line.startsWith("app ") && base != null) tellGestures(i.taskId, base.getPackageName());
        if (line.startsWith("app ")) tellKeymap(i);
    }

    /** "gestures ID on|off": the app's setting "mouse shortcuts as touch gestures" (AppConfig gestures, on unless "0") */
    private static void tellGestures(int id, String pkg) {
        send("gestures " + id + ("0".equals(AppConfig.get(pkg, "gestures")) ? " off" : " on"));
    }

    private static final java.util.Map<Integer, String> bars = new java.util.HashMap<>();   // the window bar told for a task (TASKS)
    // per task (TASKS): its app (told as one), its fixed size in a phone or tablet mode (display pixels), the desktop's states of
    // its window ("state" as told), its last size of its own (dp, "WxH": remembered when it goes), pinned (picture-in-picture)
    private static final java.util.Map<Integer, String> pkgOf = new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.Map<Integer, int[]> fixed = new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.Map<Integer, String> states = new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.Map<Integer, String> lastSize = new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.Set<Integer> pinned = java.util.concurrent.ConcurrentHashMap.newKeySet();
    private static final java.util.Map<Integer, Rect> windowed = new java.util.concurrent.ConcurrentHashMap<>();   // its last bounds as a window

    // a non-resizable app's own size (px): its task's when place is done, before its first frame, as WindowManager keeps it
    // (size compatibility)
    private static final java.util.Map<Integer, int[]> own = new java.util.concurrent.ConcurrentHashMap<>();
    // per task (TASKS): its window grew by the world's bars (grow), its first window was shown, it was fullscreen (its remembered
    // shape is gone: the next window starts at the screen's ratio)
    private static final java.util.Set<Integer> grown = java.util.concurrent.ConcurrentHashMap.newKeySet();
    private static final java.util.Set<Integer> placed = java.util.concurrent.ConcurrentHashMap.newKeySet();   // its window made (placeFirst, tell)
    private static final java.util.Set<Integer> shownTasks = java.util.concurrent.ConcurrentHashMap.newKeySet();
    private static final java.util.Set<Integer> shapeForgotten = java.util.concurrent.ConcurrentHashMap.newKeySet();
    /** the app bounds of a non-resizable app's task at bounds b with the world's caption and navigation bar of bars px
     *  (WindowBar.fit): the task's own (empty) at the app's own size or without bars, else the task's between them; null: no such app */
    static Rect appBounds(int id, Rect b, int[] bars) {
        int[] a = own.get(id);
        if (a == null) return null;
        return bars[0] + bars[1] == 0 || !grown.contains(id) && b.width() == a[0] && b.height() == a[1] ? new Rect() : new Rect(b.left, b.top + bars[0], b.right, b.bottom - bars[1]);
    }

    /** the app's windows are remembered (size, fullscreen): AppConfig remember, on unless "off" */
    static boolean remembers(String pkg) { return !"off".equals(AppConfig.get(pkg, "remember")); }

    // under KDE (XDG_CURRENT_DESKTOP, the desktop's name as an app reads it): Mutter gave a window of the session the state of
    // the window before as well (minimized: a new window came minimized, R52), KWin its place
    private static final boolean KDE = java.util.Arrays.asList(String.valueOf(System.getenv("XDG_CURRENT_DESKTOP")).split(":")).contains("KDE");
    /** the place of the app's window is remembered (xdg-session-management): under KDE only (owner's decision 20.12.2026),
     *  AppConfig place, on unless "off" */
    static boolean keepsPlace(String pkg) { return KDE && !"off".equals(AppConfig.get(pkg, "place")); }

    /** a phone's or a tablet's screen (dp, width x height) of the app's mode (AppConfig window), null: a window of the desktop.
     *  The sizes of ChromeOS' modes of Android apps (phone, tablet), upright or across */
    static int[] profile(String pkg) {
        String m = AppConfig.get(pkg, "window");
        if (m == null) return null;
        switch (m) {
            case "phone": return new int[] {412, 732};
            case "phone-land": return new int[] {732, 412};
            case "tablet": return new int[] {1280, 800};
            case "tablet-port": return new int[] {800, 1280};
            default: return null;
        }
    }

    /** before "app" of a new task's window (TASKS): its app's session of the desktop, fullscreen if it was, its fixed size */
    private static void tellWindow(int id, String pkg) {
        pkgOf.put(id, pkg);
        if (keepsPlace(pkg)) {   // the desktop's session of the app's windows: the place of its window before
            String session = AppConfig.get(pkg, "session");
            send("session " + id + " " + (session != null ? session : "-"));
        }
        if (remembers(pkg) && "1".equals(AppConfig.get(pkg, "fullscreen")) && !fixed.containsKey(id)) send("fullscreen " + id);
        int[] f = fixed.get(id);
        if (f != null) send("maxsize " + id + " " + f[0] + " " + f[1]);
    }

    /** the size the app's window had (dp), kept for its next window: when its task goes (TASKS) */
    private static void remember(int id) {
        String pkg = pkgOf.get(id), size = lastSize.remove(id);
        if (pkg == null || size == null || !remembers(pkg) || shapeForgotten.contains(id)) return;
        D.log("desktop tasks: task " + id + " (" + pkg + ") goes: its window's size " + size + " dp remembered");
        AppConfig.put(pkg, "size", size);
    }
    private static final java.util.Map<Integer, String> minSizes = new java.util.HashMap<>();   // the minimal size told for a task (TASKS)
    private static final java.util.Set<Integer> icons = new java.util.HashSet<>();   // the tasks whose icon was told (TASKS)
    static final int ICON = 256;   // px: as the icon of a desktop entry (DesktopEntries)

    /** "icon ID SIZE" with a memfd of SIZE x SIZE pixels (premultiplied ARGB8888 as wl_shm has it: B, G, R, A in memory): the
     *  icon of the task's base activity, as the window bar (WindowBar) and WMShell's caption show it; the bridge gives it to each
     *  toplevel of the task (xdg-toplevel-icon-v1), so the desktop's task bar and window switcher show the app's own icon also
     *  where no desktop entry names its app id (TASKS) */
    private static void tellIcon(android.content.Context ctx, int id, ComponentName base) {
        android.graphics.drawable.Drawable d;
        try { d = ctx.getPackageManager().getActivityInfo(base, 0).loadIcon(ctx.getPackageManager()); }
        catch (android.content.pm.PackageManager.NameNotFoundException e) { return; }
        android.graphics.Bitmap b = android.graphics.Bitmap.createBitmap(ICON, ICON, android.graphics.Bitmap.Config.ARGB_8888);
        d.setBounds(0, 0, ICON, ICON);
        d.draw(new android.graphics.Canvas(b));
        java.nio.ByteBuffer px = java.nio.ByteBuffer.allocate(ICON * ICON * 4);
        b.copyPixelsToBuffer(px);   // premultiplied R, G, B, A
        b.recycle();
        byte[] a = px.array();
        for (int o = 0; o < a.length; o += 4) { byte r = a[o]; a[o] = a[o + 2]; a[o + 2] = r; }
        java.io.FileDescriptor fd = null;
        try {
            fd = android.system.Os.memfd_create("ahl-icon", 1);   // MFD_CLOEXEC
            for (int o = 0; o < a.length; ) o += android.system.Os.write(fd, a, o, a.length - o);
            D.log("desktop tasks: task " + id + " icon of " + base.flattenToShortString() + " " + ICON + " px");
            send("icon " + id + " " + ICON, fd);
        } catch (android.system.ErrnoException | java.io.InterruptedIOException e) {
            D.warn("desktop tasks: task " + id + " icon: " + e);
        } finally {
            if (fd != null) try { android.system.Os.close(fd); } catch (android.system.ErrnoException e) { }
        }
    }

    /** the task's minimal size (display pixels), as WindowManager keeps it when it resizes the task (Task
     *  .adjustForMinimalTaskDimensions): its root activity's (ActivityInfo.WindowLayout minWidth, minHeight), else the display's
     *  default minimal size of a resizeable task */
    private static int[] minSize(ActivityManager.RunningTaskInfo i) {
        int fallback = (int) (i.defaultMinSize * (float) i.configuration.densityDpi / android.util.DisplayMetrics.DENSITY_DEFAULT);
        return new int[] {i.minWidth >= 0 ? i.minWidth : fallback, i.minHeight >= 0 ? i.minHeight : fallback};
    }

    /** "minsize ID W H" (display pixels): the desktop does not make the task's window smaller (xdg_toplevel.set_min_size), as
     *  WMShell's resize of a caption's edge stops there (DragPositioningCallbackUtility); told with "app" and when it changes (TASKS) */
    private static void tellMinSize(ActivityManager.RunningTaskInfo i) {
        int[] m = fixed.getOrDefault(i.taskId, minSize(i));
        String line = "minsize " + i.taskId + " " + m[0] + " " + m[1];
        if (line.equals(minSizes.put(i.taskId, line))) return;
        D.log("desktop tasks: task " + i.taskId + " minimal size " + m[0] + "x" + m[1]);
        send(line);
    }

    /** the minimal sizes of the tasks told as apps, where one changed (its activities, the density) (TASKS) */
    private static void tellMinSizes(com.android.server.wm.ActivityTaskManagerService atm) {
        for (ActivityManager.RunningTaskInfo i : atm.getTasks(Integer.MAX_VALUE)) {
            String line = told.get(i.taskId);
            if (line != null && line.startsWith("app ")) { tellMinSize(i); tellAspect(i); }
        }
    }

    private static final java.util.Map<Integer, String> aspects = new java.util.HashMap<>();   // the aspect told for a task
    private static final java.util.Map<Integer, Integer> aspectBars = new java.util.HashMap<>();   // WindowBar's, not fullscreen
    /** the world's bars of the task's window (px, above and below) while it is not fullscreen (WindowBar), its aspect anew */
    static synchronized void aspectBars(ActivityManager.RunningTaskInfo i, int bars) {
        aspectBars.put(i.taskId, bars);
        tellAspect(i);
        final int id = i.taskId;
        if (served != null) TASKS.execute(() -> grow(served, id));
    }
    /** "aspect ID RATIO BARS": a non-resizable app's aspect ratio (its window's at the start, across or upright as the app's
     *  bounds, within its manifest's limits), the world's bars above and below it (px): the bridge's window keeps the ratio
     *  while the desktop leaves its size to it (owner's decisions 20.12. and 21.12.2026). "ratio ID LO HI ORIENT BARS": any
     *  other app's limits of its window's ratio (width / height; 0: none; ORIENT 1 upright, 2 across): its manifest's aspect
     *  ratios and its fixed orientation (the shape stays upright or across, the ratio between is free). Not for a phone's or
     *  tablet's screen (TASKS, the bars' thread) */
    static synchronized void tellAspect(ActivityManager.RunningTaskInfo i) {
        if (fixed.containsKey(i.taskId)) return;
        int[] a = own.get(i.taskId);
        int bars = aspectBars.getOrDefault(i.taskId, 0);
        float[] lim = limits(i);
        int o = orientation(i);
        String line;
        if (a != null) {
            float r = i.appCompatTaskInfo.topNonResizableActivityAspectRatio;
            Rect ab = i.appCompatTaskInfo.topActivityAppBounds;
            if (r < 1 || ab.isEmpty()) return;
            float rl = Math.max(lim[0], Math.min(lim[1] > 0 ? lim[1] : Float.MAX_VALUE, r));   // (long side to short: the manifest's)
            r = ab.width() < ab.height() ? 1 / rl : rl;
            line = String.format(java.util.Locale.ROOT, "aspect %d %.6f %d", i.taskId, r, bars);
        } else {
            double mn = lim[0], mx = lim[1], lo = 0, hi = 0;   // the window's width / height
            if (o == 1) { lo = mx > 0 ? 1 / mx : 0; hi = mn > 1 ? 1 / mn : 0; }
            else if (o == 2) { lo = mn > 1 ? mn : 0; hi = mx > 0 ? mx : 0; }
            else if (mx > 0) { lo = 1 / mx; hi = mx; }   // (no orientation: the long side's limit, either way)
            if (lo == 0 && hi == 0 && o == 0) {   // (nothing it asks of its shape)
                if (aspects.remove(i.taskId) != null) send("aspect " + i.taskId + " -");
                return;
            }
            line = String.format(java.util.Locale.ROOT, "ratio %d %.6f %.6f %d %d", i.taskId, lo, hi, o, bars);
        }
        if (line.equals(aspects.put(i.taskId, line))) return;
        D.log("desktop tasks: task " + i.taskId + " " + line);
        send(line);
    }

    /** the fixed orientation of the task's top activity (its manifest's screenOrientation): 1 upright, 2 across, 0 none */
    private static int orientation(ActivityManager.RunningTaskInfo i) {
        if (i.topActivityInfo == null) return 0;
        switch (i.topActivityInfo.screenOrientation) {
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

    /** the manifest's minAspectRatio and maxAspectRatio of the task's top activity (long side to short, 0: none) */
    private static float[] limits(ActivityManager.RunningTaskInfo i) {
        android.content.pm.ActivityInfo a = i.topActivityInfo;
        return a == null ? new float[2] : new float[] {a.getMinAspectRatio(), a.getMaxAspectRatio()};
    }

    /** the fullscreen window ends what the app's window kept of its shape: its remembered size is gone, the next window starts
     *  at the screen's ratio (owner's decision 21.12.2026) */
    private static void forgetShape(int id, String pkg) {
        shapeForgotten.add(id);
        lastSize.remove(id);
        if (remembers(pkg) && AppConfig.get(pkg, "size") != null) {
            D.log("desktop tasks: task " + id + " (" + pkg + ") fullscreen: its remembered size is gone (the next window: the screen's ratio)");
            AppConfig.put(pkg, "size", null);
        }
    }

    /** the window of a non-resizable app grows by the world's bars once its first window shows: the app keeps the size it was
     *  made at (its own), the bars lie outside it, so between its own size and a larger or smaller window it is scaled by the
     *  same rule and the window has no step (owner's decision 21.12.2026) */
    private static void grow(com.android.server.wm.ActivityTaskManagerService atm, int id) {
        int[] a = own.get(id);
        int[] h = WindowBar.heights(id);
        if (a == null || h[0] + h[1] == 0 || !shownTasks.contains(id) || grown.contains(id)) return;
        long token = Binder.clearCallingIdentity();
        try {
            ActivityManager.RunningTaskInfo me = info(atm, id);
            String st = states.getOrDefault(id, "");
            if (!freeform(me) || fixed.containsKey(id) || st.contains("maximized") || st.contains("fullscreen") || st.contains("tiled")) return;
            Rect b = me.configuration.windowConfiguration.getBounds(), max = me.configuration.windowConfiguration.getMaxBounds();
            if (b.width() != a[0] || b.height() != a[1]) return;   // (a size of the desktop's already: scaled as it is)
            Rect to = new Rect(b.left, b.top, b.right, b.bottom + h[0] + h[1]);
            to.offset(0, Math.min(0, max.bottom - to.bottom));
            if (to.top < max.top) to.top = max.top;
            grown.add(id);
            windowed.put(id, new Rect(to));
            D.log("desktop tasks: task " + id + " " + b.toShortString() + " grows by the bars (" + h[0] + " + " + h[1] + " px): " + to.toShortString());
            android.window.WindowContainerTransaction wct = new android.window.WindowContainerTransaction();
            wct.setBounds(me.token, to);
            synchronized (WindowBar.FIT) {
                WindowBar.fit(wct, id, me.token, to);
                try { atm.getWindowOrganizerController().applyTransaction(wct); }
                catch (android.os.RemoteException e) { throw e.rethrowAsRuntimeException(); }
            }
        } catch (RuntimeException e) {
            D.warn("desktop tasks: task " + id + " grow: " + e);
        } finally { Binder.restoreCallingIdentity(token); }
    }

    static final String KEYMAP_EDITOR = AppConfig.STARTER + ".KeymapActivity";

    /** "keymap ID on TOP BOTTOM BINDINGS|off": the app's key mapping (AppConfig keymap, keys: KeyMapping) on the app's part of
     *  the window (below the world's caption, above its navigation bar: their heights, WindowBar), without bindings while its
     *  editor is the task's top activity (the keys are the editor's then; F12 still closes it). TASKS */
    private static void tellKeymap(ActivityManager.RunningTaskInfo i) {
        ComponentName base = i.baseActivity != null ? i.baseActivity : i.topActivity;
        if (base == null || !told.getOrDefault(i.taskId, "").startsWith("app ")) return;
        String pkg = base.getPackageName(), line;
        if (!"1".equals(AppConfig.get(pkg, "keymap"))) {
            line = "keymap " + i.taskId + " off";
        } else {
            boolean editing = i.topActivity != null && i.topActivity.getClassName().equals(KEYMAP_EDITOR);
            String n = "";
            try { if (!editing) n = KeyMapping.numbers(AppConfig.get(pkg, "keys")); }
            catch (IllegalArgumentException e) { D.warn("desktop tasks: " + pkg + ": " + e.getMessage()); }
            int[] bars = WindowBar.heights(i.taskId);
            line = ("keymap " + i.taskId + " on " + bars[0] + " " + bars[1] + " " + n).trim();
        }
        String before = keymaps.put(i.taskId, line);
        if (line.equals(before) || (before == null && line.endsWith(" off"))) return;   // (off: the bridge's start)
        send(line);
    }

    /** the world's bars of task id changed (WindowBar): its key mapping anew, if it has one on */
    static void barsChanged(int id) {
        TASKS.execute(() -> {
            if (!keymaps.containsKey(id) || keymaps.get(id).endsWith(" off")) return;
            ActivityManager.RunningTaskInfo i = task(id);
            if (i != null) tellKeymap(i);
        });
    }

    /** the tasks whose app's key mapping is on, anew: its editor came or went (TASKS) */
    private static void tellKeymaps(com.android.server.wm.ActivityTaskManagerService atm) {
        if (!keymaps.values().stream().anyMatch(l -> !l.endsWith(" off"))) return;
        for (ActivityManager.RunningTaskInfo i : atm.getTasks(Integer.MAX_VALUE)) if (keymaps.containsKey(i.taskId)) tellKeymap(i);
    }

    /** F12 on the window of task id: the key mapping's editor (AHL Settings') over the app in its task, or, when it is open
     *  there, closed (its own new intent: it keeps what is set) (TASKS) */
    private static void keymapEdit(com.android.server.wm.ActivityTaskManagerService atm, android.content.Context ctx, int id) {
        for (ActivityManager.RunningTaskInfo i : atm.getTasks(Integer.MAX_VALUE)) {
            ComponentName base = i.baseActivity != null ? i.baseActivity : i.topActivity;
            if (i.taskId != id || base == null) continue;
            if (!"1".equals(AppConfig.get(base.getPackageName(), "keymap"))) return;
            android.content.Intent e = new android.content.Intent().setClassName(AppConfig.STARTER, KEYMAP_EDITOR)
                    .putExtra("package", base.getPackageName())
                    .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK | android.content.Intent.FLAG_ACTIVITY_SINGLE_TOP);   // (into task id)
            android.app.ActivityOptions o = android.app.ActivityOptions.makeBasic();
            o.setLaunchTaskId(id);
            boolean open = i.topActivity != null && i.topActivity.getClassName().equals(KEYMAP_EDITOR);
            D.log("desktop tasks: task " + id + " (" + base.getPackageName() + "): F12, the key mapping's editor " + (open ? "closes" : "opens"));
            long token = Binder.clearCallingIdentity();
            try { ctx.startActivityAsUser(e, o.toBundle(), android.os.UserHandle.CURRENT); }
            catch (RuntimeException x) { D.warn("desktop tasks: the key mapping's editor: " + x); }   // (no AHL Settings)
            finally { Binder.restoreCallingIdentity(token); }
            return;
        }
    }

    /** "decoration ID client|server": the decoration of the task's window for the window bar the user chose for its app
     *  (AppConfig.bar): the world's bar (back) is client side, the desktop's (system, nav) server side; WindowBar hears it */
    private static void tellBar(int id, String pkg) {
        String bar = AppConfig.bar(pkg);
        if (bar.equals(bars.put(id, bar))) return;
        WindowBar.bar(id, bar);
        String decoration = bar.equals("back") ? "client" : "server";
        D.log("desktop tasks: task " + id + " (" + pkg + ") window bar " + bar + ": decoration " + decoration);
        send("decoration " + id + " " + decoration);
    }

    /** the starter changed the window bar of pkg (null: the default of all apps): the bridge hears it for the windows there are */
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
                tellKeymap(i);
            }
        });
    }

    /**
     * an activity of pkg started into task id by uid caller while the desktop had task by active (TASKS): from the launcher
     * (the shell's start with its token) "activate ID TOKEN"; by the app of the active task "launched ID BY" (also the
     * system's dialog for that app, systemStartFor); else nothing (no activation of its window)
     */
    private static void launched(com.android.server.wm.ActivityTaskManagerService atm, android.content.Context ctx, int id, String pkg, int caller, int by) {
        // the keyguard's prompt (AhlDesktopFiles, started by it) takes the token of the shell's start it holds up (Shell.unlocked)
        String token = caller == android.os.Process.SHELL_UID || pkg.equals(AppConfig.DESKTOP_FILES) && caller == uid(ctx, pkg) ? launcherTokens.remove(pkg) : null;
        Integer forApp = caller == android.os.Process.SYSTEM_UID ? startsFor.remove(pkg) : null;
        if (forApp != null) caller = forApp;   // the system's dialog for that app: as its start
        if (token != null) {
            D.log("desktop tasks: task " + id + " started from the launcher (its activation token)");
            send("activate " + id + " " + token);
            wanted = id;
            return;
        }
        if (by == 0 || by == id) return;   // no window of the desktop active, or a start within the task
        // the app that start brought up goes on to its next activity in the task before its window is active (PackageInstaller's
        // InstallStart to its question): still the start the user wanted
        if (id == wanted && caller == uid(ctx, pkg)) return;
        ActivityManager.RunningTaskInfo b = info(atm, by);
        ComponentName c = b != null ? b.topActivity : null;
        int uid = c != null ? uid(ctx, c.getPackageName()) : -1;
        D.log("desktop tasks: task " + id + " (" + pkg + ") started by uid " + caller + ", the active task " + by + " is uid " + uid);
        // the shell's start the keyguard's prompt held up, from the prompt's window: the user confirmed the credential there
        boolean prompt = caller == android.os.Process.SHELL_UID && b != null && b.baseActivity != null
                && b.baseActivity.flattenToString().equals(AppConfig.DESKTOP_FILES + "/" + AppConfig.DESKTOP_FILES + ".DesktopKeyguardPrompt");
        if (uid == caller || prompt) { send("launched " + id + " " + by); wanted = id; return; }
        // nothing shows that the user wants it: Android's focus, which the start moved to the new task, stays with the
        // desktop's active window until the desktop activates the new one ("focus"); keys go where the user types
        D.log("desktop tasks: task " + id + " started without the user: the focus stays with task " + by);
        atm.setFocusedTask(by);
    }

    /**
     * The home screen's activity was started (the home key: PhoneWindowManager; the intent HOME of an app or the shell) into
     * task id (TASKS): it is no window of the desktop (draft 7.2 §8), so HOME on the desktop is "show the desktop": every
     * window of the world's apps is minimized, and the active window's task is not brought back in front of the home screen
     * (behind it the apps' activities stop, as on a device). The desktop's activation of a window brings its task back ("focus")
     */
    private static void home(int id) {
        int n = 0;
        for (java.util.Map.Entry<Integer, String> e : told.entrySet())
            if (e.getValue().startsWith("app ")) { send("minimize " + e.getKey()); n++; }
        D.log("desktop tasks: task " + id + " (the home screen) started: " + n + " windows of the apps minimized");
    }

    private static volatile boolean outside;

    /** whether the desktop's focus is with a window that is not the world's ("outside"): then no window of the display has
     *  Android's focus (frameworks-base-0033) */
    private static void focusedOutside(boolean out) {
        if (out == outside) return;
        outside = out;
        D.log("desktop tasks: the desktop's focus " + (out ? "is outside the world's windows: no window of Android has it" : "is with a window of the world again"));
        com.android.server.LocalServices.getService(com.android.server.wm.WindowManagerInternal.class)
                .setDisplayFocusedOutside(android.view.Display.DEFAULT_DISPLAY, out);
    }

    private static int uid(android.content.Context ctx, String pkg) {
        try { return ctx.getPackageManager().getApplicationInfo(pkg, 0).uid; }
        catch (android.content.pm.PackageManager.NameNotFoundException e) { return -1; }
    }

    /**
     * What the window bar of task id asks of the desktop, as WMShell's caption asks the shell (DragPositioningCallback, the
     * window's menu): "move" and "edge EDGES" (xdg_toplevel resize_edge bits) from the user's press on the window, "menu X Y"
     * (the desktop's window menu at task pixels X, Y), "minimize", "maximize on|off". The bridge does it with the serial of the
     * last press on the window; the desktop decides. False: no window of the desktop is that task's, or not such a request.
     */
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
        } catch (RuntimeException e) { return false; }   // missing or malformed arguments
        try {
            return TASKS.submit(() -> {
                // an app's task's window, or a system dialog's (its caption moves it)
                if (!told.getOrDefault(id, "").startsWith("app ") && !(what.equals("move") && dialogs.contains(id))) return false;
                D.log("desktop tasks: task " + id + " asks the desktop: " + line);
                if (what.equals("close")) {   // the window's close button: Android removes the task (the bridge's "close")
                    long token = Binder.clearCallingIdentity();
                    try { close(served, id); } finally { Binder.restoreCallingIdentity(token); }
                } else send(line);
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

    /** The shell's commands of the desktop's tasks (Binder.shellCommand, as AOSP's services have theirs), for tests and
     *  debugging: "request ID WHAT [ARGS]" (request). Only the shell and root. */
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

    /** the task removed (the desktop closed its window, or its bar's close button), as the caption's close button does */
    private static void close(com.android.server.wm.ActivityTaskManagerService atm, int id) {
        boolean removed = atm.removeTask(id);
        D.log("desktop tasks: task " + id + " removed: " + removed);
        // its window goes now: after the last task's layers SurfaceFlinger may compose no further frame
        if (removed) send("removed " + id);
    }

    /**
     * The desktop closed a system dialog's window (the bridge tells it while the dialog is the top one of the world's windows
     * and the desktop's active one): Back to it, the focused window, as its Escape key (Dialog.cancel: the crash dialog
     * closes the app, as its button does; one that cannot be cancelled stays).
     */
    private static void closeDialog(int id) {
        if (!dialogs.contains(id)) return;
        D.log("desktop tasks: dialog " + id + " closed on the desktop: Back to it");
        long now = android.os.SystemClock.uptimeMillis();
        DesktopBack.inject(android.view.Display.DEFAULT_DISPLAY, now, android.view.KeyEvent.ACTION_DOWN, 0);
        DesktopBack.inject(android.view.Display.DEFAULT_DISPLAY, now, android.view.KeyEvent.ACTION_UP, 0);
    }

    static com.android.server.wm.ActivityTaskManagerService served() { return served; }

    /** the task id's info, null: no such task (any thread but under ATMS's lock) */
    static ActivityManager.RunningTaskInfo task(int id) { return served == null ? null : info(served, id); }

    private static synchronized void send(String line) { send(line, null); }

    /** "frames ID on|off": the bridge tells (or no more) when the desktop shows each frame of the task's window (Performance) */
    static void frames(int id, boolean on) { send("frames " + id + (on ? " on" : " off")); }

    /** a line of the clipboard to the bridge, with its descriptor (DesktopClipboard) */
    static void clip(String line, java.io.FileDescriptor fd) { send(line, fd); }

    /** a line of drag and drop to the bridge, with its descriptor or null (DesktopDrag) */
    static void dragLine(String line, java.io.FileDescriptor fd) { send(line, fd); }

    /** a line of the desktop's text input to the bridge (DesktopInput) */
    static void imeLine(String line) { send(line, null); }

    /** the line, with the descriptor fd (null: none) in the same write (SCM_RIGHTS on its first byte) */
    private static synchronized void send(String line, java.io.FileDescriptor fd) {
        if (bridge == null) return;
        try {
            if (fd != null) bridgeSocket.setFileDescriptorsForSend(new java.io.FileDescriptor[] {fd});
            bridge.write((line + "\n").getBytes(StandardCharsets.UTF_8));
        } catch (java.io.IOException e) {
            D.warn("desktop tasks: " + (line.startsWith("ime ") ? line.split(" ")[1] : line) + ": " + e);   // (no text of the user's)
        } finally {
            if (fd != null) bridgeSocket.setFileDescriptorsForSend(null);   // the socket would send them with every write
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

    /** a new task gets its window while its start is under way: on the starting thread, which holds WindowManager's lock, so before
     *  the activity before it has paused and the new one is visible. A non-resizable app's own size is the task's size then
     *  (ActivityRecord.updateAppCompatDisplayInsets); placed from TASKS it raced with that (R68) */
    private static void placeFirst(com.android.server.wm.ActivityTaskManagerService atm, int id) {
        if (told.containsKey(id) || !placed.add(id)) return;
        long token = Binder.clearCallingIdentity();
        try {
            ActivityManager.RunningTaskInfo me = info(atm, id);
            ComponentName c = me != null ? (me.baseActivity != null ? me.baseActivity : me.topActivity) : null;
            if (c == null || kind(me) == WindowConfiguration.ACTIVITY_TYPE_HOME || kind(me) == WindowConfiguration.ACTIVITY_TYPE_UNDEFINED) {
                placed.remove(id);   // (tell places it, once its kind is known)
                return;
            }
            place(atm, id);
        } catch (RuntimeException e) {
            placed.remove(id);
            D.warn("desktop tasks: task " + id + " not placed by its start: " + e);
        } finally { Binder.restoreCallingIdentity(token); }
    }

    /**
     * a new freeform task goes to the first free place of the display (top to bottom, left to right, at the edges of the other
     * visible freeform tasks), so the tasks lie side by side; where none is free it stays where WMS put it (and covers another)
     */
    private static void place(com.android.server.wm.ActivityTaskManagerService atm, int id) {
        ActivityManager.RunningTaskInfo me = info(atm, id);
        if (me != null && !me.isResizeable && kind(me) == WindowConfiguration.ACTIVITY_TYPE_STANDARD
                && me.configuration.windowConfiguration.getWindowingMode() == WindowConfiguration.WINDOWING_MODE_FULLSCREEN) {
            // an app that is not resizable in the orientation of the display: AOSP's freeform launch maximizes it
            // (TaskLaunchParamsModifier "unresizable-forced-maximize"); AOSP 16's desktop windowing puts it into a window
            // instead (DesktopTasksController.moveTaskToDesktop: freeform, bounds of DesktopModeBoundsCalculator, 75 % of
            // the display), where WindowManager keeps the app's size and scales it into the window (size compatibility)
            // The size its window had last (AppConfig size) is its own from the start, not scaled (owner's decision 20.12.2026):
            // the task has it before the app's first frame, when WindowManager fixes the app's size (size compatibility)
            Rect max = me.configuration.windowConfiguration.getMaxBounds();
            Rect b = new Rect(0, 0, max.width() * 3 / 4, max.height() * 3 / 4);
            b.offset(max.left + (max.width() - b.width()) / 2, max.top + (max.height() - b.height()) / 2);
            b = sized(me, b, max);
            android.window.WindowContainerTransaction wct = new android.window.WindowContainerTransaction();
            wct.setWindowingMode(me.token, WindowConfiguration.WINDOWING_MODE_FREEFORM);
            wct.setBounds(me.token, b);
            try { atm.getWindowOrganizerController().applyTransaction(wct); }
            catch (android.os.RemoteException e) { throw e.rethrowAsRuntimeException(); }
            D.log("desktop tasks: task " + id + " not resizable, launched maximized: a window of the desktop " + b.toShortString());
            me = info(atm, id);
        }
        if (!freeform(me)) return;
        Rect now = me.configuration.windowConfiguration.getBounds(), max = me.configuration.windowConfiguration.getMaxBounds();
        Rect b = sized(me, now, max);
        ComponentName c = me.baseActivity != null ? me.baseActivity : me.topActivity;
        int[] dp = c != null ? profile(c.getPackageName()) : null;
        if (dp != null) {   // a phone's or a tablet's screen: that size in dp, smaller with a smaller density where the display has no room
            float density = me.configuration.densityDpi / (float) android.util.DisplayMetrics.DENSITY_DEFAULT;
            float f = Math.min(1f, Math.min(max.width() * 0.9f / (dp[0] * density), max.height() * 0.9f / (dp[1] * density)));
            int w = Math.round(dp[0] * density * f), h = Math.round(dp[1] * density * f);
            int dpi = Math.round(me.configuration.densityDpi * f);
            b = new Rect(now.left, now.top, now.left + w, now.top + h);
            b.offset(Math.min(0, max.right - b.right), Math.min(0, max.bottom - b.bottom));
            fixed.put(id, new int[] {w, h});
            android.window.WindowContainerTransaction wct = new android.window.WindowContainerTransaction();
            wct.setBounds(me.token, b);
            if (dpi != me.configuration.densityDpi) wct.setDensityDpi(me.token, dpi);
            try { atm.getWindowOrganizerController().applyTransaction(wct); }
            catch (android.os.RemoteException e) { throw e.rethrowAsRuntimeException(); }
            D.log("desktop tasks: task " + id + " (" + c.getPackageName() + ") as a screen of " + dp[0] + "x" + dp[1] + " dp: "
                    + b.toShortString() + " at " + dpi + " dpi, a fixed size");
            now = b;
        }
        if (!me.isResizeable) own.put(id, new int[] {b.width(), b.height()});   // (the size the task has when WindowManager fixes the app's)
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
            atm.resizeTask(id, to, ActivityTaskManager.RESIZE_MODE_SYSTEM);
            return;
        }
        D.log("desktop tasks: task " + id + " " + b.toShortString() + ": no free place on the display " + max.toShortString());
        if (!b.equals(now)) atm.resizeTask(id, b, ActivityTaskManager.RESIZE_MODE_SYSTEM);   // its size where it is
    }

    /** the bounds of a new task: those WMS gave it, or with the size the command line gave its app (ahl --size, AppConfig
     *  size, in dp), within the display. An app of a fixed size or a fixed orientation has the shape the owner decided
     *  (21.12.2026): the manifest's aspect ratios always hold; the first window of such an app (and the first after a
     *  fullscreen one) has the screen's ratio, in the app's orientation, within its limits (3/4 of the display at most); a
     *  size remembered in the other orientation is turned (an old one), one outside the limits is brought into them */
    private static Rect sized(ActivityManager.RunningTaskInfo me, Rect b, Rect max) {
        android.content.ComponentName c = me.baseActivity != null ? me.baseActivity : me.topActivity;
        String size = c == null ? null : AppConfig.get(c.getPackageName(), "size");
        int o = orientation(me);
        boolean shaped = !me.isResizeable || o != 0;
        float dp = me.configuration.densityDpi / (float) android.util.DisplayMetrics.DENSITY_DEFAULT;
        int[] min = minSize(me);
        int w, h;
        if (size != null && size.matches("\\d+x\\d+")) {
            String[] wh = size.split("x");
            w = Math.round(Integer.parseInt(wh[0]) * dp);
            h = Math.round(Integer.parseInt(wh[1]) * dp);
            if (o == 1 && w > h || o == 2 && h > w) { int t = w; w = h; h = t; }   // (a size of the other orientation)
            if (shaped) {
                float[] lim = limits(me);
                float rl = Math.max(w, h) / (float) Math.max(1, Math.min(w, h));
                if (lim[1] > 0 && rl > lim[1]) { if (w >= h) w = Math.round(h * lim[1]); else h = Math.round(w * lim[1]); }
                else if (lim[0] > 0 && rl < lim[0]) { if (w >= h) h = Math.round(w / lim[0]); else w = Math.round(h / lim[0]); }
            }
        } else if (shaped) {
            float[] lim = limits(me);
            float sr = max.width() / (float) max.height();   // the screen's ratio, turned to the app's orientation
            float r = o == 1 ? Math.min(sr, 1 / sr) : o == 2 ? Math.max(sr, 1 / sr) : sr;
            float rl = Math.max(r, 1 / r);
            if (lim[1] > 0) rl = Math.min(rl, lim[1]);
            if (lim[0] > 0) rl = Math.max(rl, lim[0]);
            r = r >= 1 ? rl : 1 / rl;
            float bw = max.width() * 0.75f, bh = max.height() * 0.75f;
            w = Math.round(Math.min(bw, bh * r));
            h = Math.round(w / r);
        } else return b;
        w = Math.max(min[0], Math.min(max.width(), w));
        h = Math.max(min[1], Math.min(max.height(), h));
        Rect r = new Rect(b.left, b.top, b.left + w, b.top + h);
        r.offset(Math.min(0, max.right - r.right), Math.min(0, max.bottom - r.bottom));
        return r;
    }

    /**
     * Picture-in-picture, as WMShell's PiP places a pinned task (TASKS): a small window at the display's bottom right
     * (config_defaultPictureInPictureGravity, 16 dp from the edges), its shorter edge 23 % of the display's shorter one and at
     * least 108 dp (config_pictureInPictureDefaultSizePercent, PiP's minimal edge), at the app's aspect ratio
     * (PictureInPictureParams, within Android's limits 1:2.39 to 2.39:1; none: 16:9). The bridge shows it above the other windows
     * ("pip ID on"), WindowBar draws Android's controls on it (its actions, close, back to the full window)
     */
    private static void pip(com.android.server.wm.ActivityTaskManagerService atm, int id, boolean on) {
        ActivityManager.RunningTaskInfo me = info(atm, id);
        // (the pinned task is told before its transition put it there: a moment later)
        for (int i = 0; i < 20 && (me == null || me.configuration.windowConfiguration.getWindowingMode() != WindowConfiguration.WINDOWING_MODE_PINNED); i++) {
            android.os.SystemClock.sleep(50);
            me = info(atm, id);
        }
        if (me == null || me.configuration.windowConfiguration.getWindowingMode() != WindowConfiguration.WINDOWING_MODE_PINNED) {
            D.log("desktop tasks: task " + id + " pinned, but not in the pinned mode: " + (me == null ? "gone" : me.configuration.windowConfiguration));
            return;
        }
        Rect max = me.configuration.windowConfiguration.getMaxBounds();
        float density = me.configuration.densityDpi / (float) android.util.DisplayMetrics.DENSITY_DEFAULT;
        float ar = 16f / 9f;
        android.app.PictureInPictureParams params = me.pictureInPictureParams;
        if (params != null && params.hasSetAspectRatio()) ar = Math.max(1f / 2.39f, Math.min(2.39f, params.getAspectRatioFloat()));
        float edge = Math.max(108 * density, Math.min(max.width(), max.height()) * 0.23f);
        int w = Math.round(ar >= 1 ? edge * ar : edge), h = Math.round(ar >= 1 ? edge : edge / ar);
        int inset = Math.round(16 * density);
        Rect b = new Rect(max.right - inset - w, max.bottom - inset - h, max.right - inset, max.bottom - inset);
        android.window.WindowContainerTransaction wct = new android.window.WindowContainerTransaction();
        wct.setBounds(me.token, b);
        try { atm.getWindowOrganizerController().applyTransaction(wct); }
        catch (android.os.RemoteException e) { throw e.rethrowAsRuntimeException(); }
        pinned.add(id);
        D.log("desktop tasks: task " + id + " in picture-in-picture: " + b.toShortString() + " (aspect ratio " + ar + ")");
        send("pip " + id + " on");
        WindowBar.pip(id, true, params);
    }

    /** a pinned task is no more (its activity left picture-in-picture, or it went): its window is a window again (TASKS) */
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

    /** Android's controls of a window in picture-in-picture (WindowBar), as WMShell's PiP menu: back to the full window
     *  (expand: the task leaves the pinned mode for the display's, freeform, as PipTaskOrganizer's exit), or closed (its task
     *  removed, as PiP's dismiss) */
    static void pipControl(int id, boolean expand) {
        if (served == null) return;
        TASKS.execute(() -> {
            long token = Binder.clearCallingIdentity();
            try {
                ActivityManager.RunningTaskInfo me = info(served, id);
                if (me == null || !pinned.contains(id)) return;
                if (!expand) { D.log("desktop tasks: task " + id + ": picture-in-picture closed"); close(served, id); return; }
                D.log("desktop tasks: task " + id + ": picture-in-picture back to the full window");
                android.window.WindowContainerTransaction wct = new android.window.WindowContainerTransaction();
                wct.setActivityWindowingMode(me.token, WindowConfiguration.WINDOWING_MODE_UNDEFINED);
                wct.setWindowingMode(me.token, WindowConfiguration.WINDOWING_MODE_UNDEFINED);   // the display's: freeform
                Rect max = me.configuration.windowConfiguration.getMaxBounds();
                Rect b = windowed.get(id);
                if (b == null) b = new Rect(max.width() / 5, max.height() / 5, max.width() * 4 / 5, max.height() * 4 / 5);
                wct.setBounds(me.token, b);
                served.getWindowOrganizerController().applyTransaction(wct);
                served.setFocusedTask(id);
            } catch (android.os.RemoteException | RuntimeException e) {
                D.warn("desktop tasks: task " + id + " picture-in-picture: " + e);
            } finally { Binder.restoreCallingIdentity(token); }
        });
    }

    /** the desktop's size of the window (W x H) is the task's, at its place on the display, within the display */
    private static void resize(com.android.server.wm.ActivityTaskManagerService atm, int id, int width, int height) {
        ActivityManager.RunningTaskInfo me = info(atm, id);
        if (!freeform(me) || fixed.containsKey(id)) { send("kept " + id); return; }   // (a phone's or tablet's screen: its size)
        Rect b = me.configuration.windowConfiguration.getBounds(), max = me.configuration.windowConfiguration.getMaxBounds();
        int[] min = minSize(me);   // WindowManager keeps it (the desktop may ask for less, if it does not take set_min_size)
        Rect to = new Rect(b.left, b.top, b.left + Math.max(min[0], Math.min(width, max.width())),
                b.top + Math.max(min[1], Math.min(height, max.height())));
        to.offset(Math.min(0, max.right - to.right), Math.min(0, max.bottom - to.bottom));
        if (to.equals(b)) { send("kept " + id); return; }   // the window's answer to the desktop is its size as it is
        D.log("desktop tasks: task " + id + " " + b.toShortString() + " resized: " + to.toShortString());
        windowed.put(id, new Rect(to));
        String st = states.getOrDefault(id, "");
        if (!st.contains("maximized") && !st.contains("fullscreen") && !st.contains("tiled")) {   // a size of its own: remembered
            float density = me.configuration.densityDpi / (float) android.util.DisplayMetrics.DENSITY_DEFAULT;
            int[] hs = own.containsKey(id) ? WindowBar.heights(id) : new int[2];   // (a fixed size: the app's area between the bars)
            lastSize.put(id, Math.round(to.width() / density) + "x" + Math.round((to.height() - hs[0] - hs[1]) / density));
        }
        // the task's bounds as WMShell's drag of a caption's edge sets them (FluidResizeTaskPositioner: a transaction of
        // setBounds applied without a transition); ActivityTaskManagerService.resizeTask makes a change transition of each
        // size, whose screenshot of the task (Transition.ScreenshotFreezer) lies over the window for a frame: the window showed
        // its content twice then, seen where the desktop draws it translucent while it is resized (pendency 3al)
        android.window.WindowContainerTransaction wct = new android.window.WindowContainerTransaction();
        wct.setBounds(me.token, to);
        synchronized (WindowBar.FIT) {
            if (own.containsKey(id)) WindowBar.fit(wct, id, me.token, to);   // (a non-resizable app between the world's bars)
            try { atm.getWindowOrganizerController().applyTransaction(wct); }
            catch (android.os.RemoteException e) { throw e.rethrowAsRuntimeException(); }
        }
        // the task has the size: the bridge may tell the desktop's next one while the app draws this one, so the task follows
        // a drag with each of the desktop's frames, not every second one (pendency R4 2: the app's frame came two of the
        // desktop's frames after its size, the next size only then)
        send("applied " + id);
    }

    /** the display's density from the desktop's scale (scale120: 1/120): 160 dpi per logical pixel, a dp is one of the desktop's */
    private static void density(int scale120) {
        if (scale120 <= 0) return;
        int dpi = Math.round(android.util.DisplayMetrics.DENSITY_DEFAULT * scale120 / 120f);
        try {
            android.view.IWindowManager wm = android.view.WindowManagerGlobal.getWindowManagerService();
            int now = wm.getBaseDisplayDensity(android.view.Display.DEFAULT_DISPLAY);
            D.log("desktop tasks: the desktop's scale " + scale120 / 120f + ": density " + dpi + " dpi (was " + now + ")");
            if (now != dpi) wm.setForcedDisplayDensityForUser(android.view.Display.DEFAULT_DISPLAY, dpi, android.os.UserHandle.USER_SYSTEM);
        } catch (android.os.RemoteException e) { D.warn("desktop tasks: density: " + e); }
    }

    /** "APPID TITLE" of the task's app (its base activity): the title is its task description's label, else the app's */
    /** "APPID TITLE" of the windows of the system's dialogs of no task (a crash or ANR dialog): those of the package android,
     *  which shows them; in a Flatpak with the Flatpak's entry (android has none) */
    private static String system(android.content.Context ctx) {
        CharSequence label = "android";
        try {
            label = ctx.getPackageManager().getApplicationLabel(ctx.getPackageManager().getApplicationInfo("android", 0));
        } catch (android.content.pm.PackageManager.NameNotFoundException e) { }
        systemLabel = label.toString().replace('\n', ' ');
        return (DesktopEntries.PORTAL ? DesktopEntries.PRODUCT : "android") + " " + systemLabel;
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
        return appId(pkg) + " " + label.toString().replace('\n', ' ');
    }

    /** The xdg_toplevel app id of pkg's windows: the id of the desktop entry that starts it, so the desktop shows its icon and
     *  groups its windows (KWin and GNOME Shell find the entry by the app id). In a Flatpak: the app's entry (the portal's,
     *  PREFIX + package, also while it has none: the starter's id would show the starter's icon on an app's window); the
     *  starter app's is the Flatpak's own. Natively the package, the StartupWMClass of its entry. */
    static String appId(String pkg) {
        if (!DesktopEntries.PORTAL) return pkg;
        return pkg.equals(AppConfig.STARTER) ? DesktopEntries.PRODUCT : DesktopEntries.PREFIX + pkg;
    }
}

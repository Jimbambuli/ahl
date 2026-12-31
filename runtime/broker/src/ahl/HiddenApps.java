package ahl;

import android.app.ActivityManager;
import android.app.WindowConfiguration;
import android.window.WindowContainerTransaction;
import com.android.server.wm.ActivityTaskManagerService;
import java.util.HashMap;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;
import java.util.function.IntFunction;

/**
 * "Pause hidden apps" of AHL Settings: a task whose window the desktop shows nowhere (xdg_toplevel's state "suspended": minimized, on another workspace) goes behind
 * Android's home screen, where AOSP stops its activities as those of an app left on a device; its window on the desktop stays as it is, with its last frame. Shown
 * again, the task comes back, below the one Android has in front. All but moved(), pausing() and paused() on the thread of DesktopTasks.
 */
final class HiddenApps {
    private static final long AFTER_MS = 1000;   // the user may only be passing
    private static final long AGAIN_MS = 5000;   // what keeps it running may be over

    private final ActivityTaskManagerService atm;
    private final ScheduledExecutorService tasks;
    private final IntFunction<String> keeps;   // why a task is not to be paused now, else null
    private final Map<Integer, ScheduledFuture<?>> unseen = new HashMap<>();   // what the desktop does not show, with the next look at it
    private final Set<Integer> paused = ConcurrentHashMap.newKeySet();
    private volatile int pausing;

    HiddenApps(ActivityTaskManagerService atm, ScheduledExecutorService tasks, IntFunction<String> keeps) {
        this.atm = atm;
        this.tasks = tasks;
        this.keeps = keeps;
    }

    /** The user's choice; without one, by the device. */
    static boolean on() {
        String v = AppConfig.get(AppConfig.STARTER, "pausehidden");
        return v != null ? v.equals("on") : Handheld.is();
    }

    /** the desktop shows the window of task id, or nothing of it */
    void shown(int id, boolean now) {
        if (now) {
            ScheduledFuture<?> look = unseen.remove(id);
            if (look != null) look.cancel(false);
            resume(id);
        } else if (!unseen.containsKey(id)) look(id, AFTER_MS);
    }

    void removed(int id) {
        ScheduledFuture<?> look = unseen.remove(id);
        if (look != null) look.cancel(false);
        paused.remove(id);
    }

    /** the desktop's connection is new: it tells anew what it does not show */
    void forget() { for (int id : unseen.keySet().toArray(new Integer[0])) shown(id, true); }

    void settings() {
        for (int id : unseen.keySet().toArray(new Integer[0])) if (on()) look(id, 0); else resume(id);
    }

    /** Whether task id moves to the back because it is paused now (any thread) */
    boolean pausing(int id) { return pausing == id; }

    /** (any thread) */
    boolean paused(int id) { return paused.contains(id); }

    /** Android brought a task to its front (any thread): a paused one runs again, for as long as it is needed or its window is not shown */
    void moved(int id) {
        if (paused.remove(id)) tasks.execute(() -> { if (unseen.containsKey(id)) look(id, AFTER_MS); });
    }

    private void look(int id, long ms) {
        ScheduledFuture<?> before = unseen.put(id, tasks.schedule(() -> {
            try { pause(id); } catch (RuntimeException e) { D.warn("desktop tasks: task " + id + " hidden, not paused: " + e); }
        }, ms, TimeUnit.MILLISECONDS));
        if (before != null) before.cancel(false);
    }

    private void pause(int id) {
        ActivityManager.RunningTaskInfo i = DesktopTasks.task(id);
        if (!on() || paused.contains(id) || i == null) return;
        if (!i.isVisible && SystemServices.ctx.getSystemService(android.os.PowerManager.class).isInteractive()) return;   // Android has stopped it already
        String why = keeps.apply(id);
        if (why != null) {
            D.log("desktop tasks: task " + id + " hidden, not paused: " + why);
            look(id, AGAIN_MS);
            return;
        }
        D.log("desktop tasks: task " + id + " hidden: paused");
        paused.add(id);
        pausing = id;
        try { apply(new WindowContainerTransaction().reorder(i.token, false)); }
        finally { pausing = 0; }
    }

    private void resume(int id) {
        if (!paused.remove(id)) return;
        ActivityManager.RunningTaskInfo i = DesktopTasks.task(id);
        if (i == null) return;
        D.log("desktop tasks: task " + id + " runs again");
        WindowContainerTransaction t = new WindowContainerTransaction().reorder(i.token, true);
        synchronized (atm.getGlobalLock()) {   // the desktop's word that it is the active one comes before or after all of this (DesktopFocus)
            android.app.ActivityTaskManager.RootTaskInfo front;
            try { front = atm.getFocusedRootTaskInfo(); } catch (android.os.RemoteException e) { throw e.rethrowAsRuntimeException(); }
            // (in one step: the front task keeps the focus)
            if (front != null && front.taskId != id && DesktopTasks.active() != id
                    && front.configuration.windowConfiguration.getActivityType() != WindowConfiguration.ACTIVITY_TYPE_HOME) t.reorder(front.token, true);
            apply(t);
        }
    }

    private void apply(WindowContainerTransaction t) {
        try { atm.getWindowOrganizerController().applyTransaction(t); }
        catch (android.os.RemoteException e) { throw e.rethrowAsRuntimeException(); }
    }
}

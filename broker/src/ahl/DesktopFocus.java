package ahl;

import android.app.WindowConfiguration;
import android.os.SystemClock;
import com.android.server.wm.ActivityTaskManagerService;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;
import java.util.function.IntPredicate;

/**
 * The desktop's active window as Android's focused task. The desktop's word may be late: an app's window is told active when the app
 * has started the next one already. While that newer task has no window yet, or the desktop has not answered for it, the word is held, so the task before does not come over it
 * for a moment, and made up for as soon as the desktop has answered for the new window, that task is gone, or MOST ms have passed.
 */
final class DesktopFocus {
    private static final long MOST = 1000;   // ms from the first word held on, whatever comes meanwhile
    private static final long ANSWER = 200;   // ms the desktop has to activate the new window once it is shown

    private final ActivityTaskManagerService atm;
    private final ScheduledExecutorService later;
    private final IntPredicate shown;   // whether a task's window has shown a frame
    private int active;   // the desktop's last word (under ActivityTaskManager's lock, as what follows)
    // the task to focus (0: none held), the newer one it waits for, until when at most
    private int held, newer;
    private long until;
    private int fresh;   // the task whose window was shown last, not yet answered for until freshUntil
    private long freshUntil;
    private ScheduledFuture<?> due;

    DesktopFocus(ActivityTaskManagerService atm, ScheduledExecutorService later, IntPredicate shown) {
        this.atm = atm;
        this.later = later;
        this.shown = shown;
    }

    /** the desktop shows the window of task id active */
    void active(int id) {
        int by;
        synchronized (atm.getGlobalLock()) {
            active = id;
            by = starting();
            if (by != 0 && by != id) hold(id, by);
            else { drop(); atm.setFocusedTask(id); by = 0; }
        }
        if (by != 0) D.log("desktop tasks: the focus of task " + id + " held: task " + by + " is starting");
    }

    /** the desktop shows the new window of task id active, which its app started behind task before: that one is asked for again, its word comes or this one holds */
    void behind(int id, int before) {
        synchronized (atm.getGlobalLock()) {
            active = id;
            held = id;
            newer = before;
            plan(until = SystemClock.uptimeMillis() + ANSWER);
        }
    }

    /** a task was started without the user while task before was active: that one keeps the focus, unless the desktop has shown another one active since */
    boolean keep(int before) {
        synchronized (atm.getGlobalLock()) {
            if (active != before) return false;
            atm.setFocusedTask(before);
            return true;
        }
    }

    /** the desktop has not activated the new window of task id at its first frame, task before is active: that one gets the focus if no other word comes */
    void refused(int id, int before) {
        synchronized (atm.getGlobalLock()) {
            if (active == id) return;
            if (starting() == id) hold(before, id); else atm.setFocusedTask(before);
        }
    }

    /** task id has its window: the desktop's word for it comes now or not at all */
    void shown(int id) {
        synchronized (atm.getGlobalLock()) {
            fresh = id;
            freshUntil = SystemClock.uptimeMillis() + ANSWER;
            if (held != 0 && newer == id) plan(until = Math.min(until, freshUntil));
        }
    }

    void removed(int id) {
        synchronized (atm.getGlobalLock()) {
            if (held == id) drop();
            if (held == 0 || newer != id) return;
            int by = starting();
            if (by != 0 && by != held) { newer = by; return; }
        }
        release("task " + id + " is gone");
    }

    /** the user's HOME, or the desktop's connection is new: nothing to make up for */
    void forget() {
        synchronized (atm.getGlobalLock()) { drop(); }
    }

    private void hold(int id, int by) {
        long most = by == fresh ? freshUntil : SystemClock.uptimeMillis() + MOST;
        if (held == 0 || most < until) plan(until = most);
        held = id;
        newer = by;
    }

    private void plan(long at) {
        if (due != null) due.cancel(false);
        due = later.schedule(() -> release("no other word of the desktop"), Math.max(0, at - SystemClock.uptimeMillis()), TimeUnit.MILLISECONDS);
    }

    private void drop() {
        held = newer = 0;
        if (due != null) due.cancel(false);
        due = null;
    }

    private void release(String why) {
        int id;
        synchronized (atm.getGlobalLock()) {
            id = held;
            if (id == 0) return;
            drop();
            atm.setFocusedTask(id);
        }
        D.log("desktop tasks: the focus of task " + id + " made up for: " + why);
    }

    /** the task in front of Android's whose window has shown nothing yet, or just now; 0: none */
    private int starting() {
        android.app.ActivityTaskManager.RootTaskInfo top;
        try { top = atm.getFocusedRootTaskInfo(); } catch (android.os.RemoteException e) { throw e.rethrowAsRuntimeException(); }
        if (top == null) return 0;
        // a task with tasks in it (a task organizer's): the upper one of these has the window
        int id = top.childTaskIds != null && top.childTaskIds.length > 0 ? top.childTaskIds[top.childTaskIds.length - 1] : top.taskId;
        if (shown.test(id) && (id != fresh || SystemClock.uptimeMillis() >= freshUntil)) return 0;
        int type = top.configuration.windowConfiguration.getActivityType();
        return type == WindowConfiguration.ACTIVITY_TYPE_STANDARD || type == WindowConfiguration.ACTIVITY_TYPE_UNDEFINED ? id : 0;
    }
}

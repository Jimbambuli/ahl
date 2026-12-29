package com.android.server.wm;

import static android.window.TaskConstants.TASK_CHILD_SHELL_LAYER_LETTERBOX_BACKGROUND;

import android.graphics.Color;
import android.graphics.Rect;
import android.view.SurfaceControl;

import java.util.HashMap;
import java.util.Map;

/** The display area above all tasks, which also does to their surfaces what WindowManager leaves to WMShell, which does not run here. */
final class TaskSurfacesArea extends DisplayArea.Dimmable {
    private final Map<Task, SurfaceControl> mLetterboxes = new HashMap<>();
    private boolean mWaited = true;

    TaskSurfacesArea(WindowManagerService wms, Type type, String name, int featureId) {
        super(wms, type, name, featureId);
    }

    @Override
    void prepareSurfaces() {
        super.prepareSurfaces();
        final boolean waits = mTransitionController.mIsWaitingForDisplayEnabled;
        if (waits || mWaited) forAllLeafTasks(t -> crop(t, waits), true /* traverseTopToBottom */);
        mWaited = waits;
        mLetterboxes.entrySet().removeIf(e -> {
            if (e.getKey().getSurfaceControl() != null) return false;
            e.getValue().release();   // it went with the task's
            return true;
        });
        forAllLeafTasks(this::letterbox, true /* traverseTopToBottom */);
    }

    /** Until the display is enabled WindowManager does not cut a task's surface to the task: an app the world starts with got a window of the display's size. */
    private void crop(Task task, boolean waits) {
        final SurfaceControl s = task.getSurfaceControl();
        if (s == null) return;
        if (!waits) task.updateSurfaceSize(getPendingTransaction());
        else if (task.isRootTask() || !task.matchParentBounds()) getPendingTransaction().setWindowCrop(s, task.getBounds().width(), task.getBounds().height());
    }

    /**
     * What lies beside a letterboxed app: one color layer below the task's activities, as WMShell's SingleSurfaceLetterboxController has it. It needs no
     * size: the task's surface cuts it.
     */
    private void letterbox(Task task) {
        final ActivityRecord top = task.getTopVisibleActivity();
        if (top == null || task.getSurfaceControl() == null) return;   // (a task that hides keeps what it shows)
        final boolean shown = !top.mAppCompatController.getLetterboxPolicy().getLetterboxInsets().equals(new Rect());
        SurfaceControl s = mLetterboxes.get(task);
        if (s == null) {
            if (!shown) return;
            s = mWmService.makeSurfaceBuilder().setColorLayer().setHidden(true).setParent(task.getSurfaceControl())
                    .setName("Letterbox of Task=" + task.mTaskId).setCallsite("TaskSurfacesArea").build();
            mLetterboxes.put(task, s);
        }
        final Color c = top.mAppCompatController.getLetterboxOverrides().getLetterboxBackgroundColor();
        getPendingTransaction().setLayer(s, TASK_CHILD_SHELL_LAYER_LETTERBOX_BACKGROUND).setColorSpaceAgnostic(s, true)
                .setColor(s, new float[] {c.red(), c.green(), c.blue()}).setVisibility(s, shown);
    }
}

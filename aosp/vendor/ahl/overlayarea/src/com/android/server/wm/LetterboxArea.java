package com.android.server.wm;

import static android.window.TaskConstants.TASK_CHILD_SHELL_LAYER_LETTERBOX_BACKGROUND;

import android.graphics.Color;
import android.graphics.Rect;
import android.view.SurfaceControl;

import java.util.HashMap;
import java.util.Map;

/**
 * The display area above all tasks, which also draws what lies beside a letterboxed app. WindowManager places the app and leaves
 * that to WMShell, which does not run here: one color layer below the activities of the task, as WMShell's SingleSurfaceLetterboxController
 * has it. It needs no size: the task's surface cuts it.
 */
final class LetterboxArea extends DisplayArea.Dimmable {
    private final Map<Task, SurfaceControl> mLetterboxes = new HashMap<>();

    LetterboxArea(WindowManagerService wms, Type type, String name, int featureId) {
        super(wms, type, name, featureId);
    }

    @Override
    void prepareSurfaces() {
        super.prepareSurfaces();
        mLetterboxes.entrySet().removeIf(e -> {
            if (e.getKey().getSurfaceControl() != null) return false;
            e.getValue().release();   // it went with the task's
            return true;
        });
        forAllLeafTasks(this::letterbox, true /* traverseTopToBottom */);
    }

    private void letterbox(Task task) {
        final ActivityRecord top = task.getTopVisibleActivity();
        if (top == null || task.getSurfaceControl() == null) return;   // (a task that hides keeps what it shows)
        final boolean shown = !top.mAppCompatController.getLetterboxPolicy().getLetterboxInsets().equals(new Rect());
        SurfaceControl s = mLetterboxes.get(task);
        if (s == null) {
            if (!shown) return;
            s = mWmService.makeSurfaceBuilder().setColorLayer().setHidden(true).setParent(task.getSurfaceControl())
                    .setName("Letterbox of Task=" + task.mTaskId).setCallsite("LetterboxArea").build();
            mLetterboxes.put(task, s);
        }
        final Color c = top.mAppCompatController.getLetterboxOverrides().getLetterboxBackgroundColor();
        getPendingTransaction().setLayer(s, TASK_CHILD_SHELL_LAYER_LETTERBOX_BACKGROUND).setColorSpaceAgnostic(s, true)
                .setColor(s, new float[] {c.red(), c.green(), c.blue()}).setVisibility(s, shown);
    }
}

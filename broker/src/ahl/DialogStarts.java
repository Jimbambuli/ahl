package ahl;

import android.app.ActivityManager;
import android.app.ActivityOptions;
import android.content.Intent;
import android.content.pm.ActivityInfo;
import com.android.server.wm.ActivityInterceptorCallback.ActivityInterceptResult;
import com.android.server.wm.ActivityInterceptorCallback.ActivityInterceptorInfo;

/**
 * An activity with a dialog theme that an app starts in a task of its own (the package installer's, for a session of an app store) comes into the
 * task of the app: over its content, dimmed, as on a device, where the two tasks lie over each other. In a window of its own it would lie on another place
 * of the desktop, with the dimming around it.
 */
final class DialogStarts {
    private DialogStarts() {}

    /** the app wants the task for itself (another one each time, a document), or an existing one replaced */
    private static final int OWN = Intent.FLAG_ACTIVITY_MULTIPLE_TASK | Intent.FLAG_ACTIVITY_NEW_DOCUMENT | Intent.FLAG_ACTIVITY_CLEAR_TASK | Intent.FLAG_ACTIVITY_CLEAR_TOP;
    private static final int GRANTS = Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_WRITE_URI_PERMISSION;

    /** runs on the starting thread under WindowManager's lock; null: the start goes on as it is */
    static ActivityInterceptResult into(ActivityInterceptorInfo start) {
        Intent i = start.getIntent();
        ActivityInfo a = start.getActivityInfo();
        ActivityOptions o = start.getCheckedOptions();
        int flags = i.getFlags();
        // (an intercepted start loses the grants of its intent: ActivityStarter)
        if (a == null || (flags & Intent.FLAG_ACTIVITY_NEW_TASK) == 0 || (flags & (OWN | GRANTS)) != 0
                || a.launchMode != ActivityInfo.LAUNCH_MULTIPLE && a.launchMode != ActivityInfo.LAUNCH_SINGLE_TOP
                || a.documentLaunchMode != ActivityInfo.DOCUMENT_LAUNCH_NONE || o != null && o.getLaunchTaskId() != -1 || !floating(a, start.getUserId())) return null;
        ActivityManager.RunningTaskInfo of = DesktopTasks.shownTask(start.getRealCallingUid());
        if (of == null) return null;
        D.log("dialog starts: " + a.getComponentName().flattenToShortString() + " into task " + of.taskId + " of the app that asks (uid " + start.getRealCallingUid() + ")");
        if (o == null) o = ActivityOptions.makeBasic();
        o.setLaunchTaskId(of.taskId);
        return new ActivityInterceptResult(i, o, true);
    }

    /** as ActivityRecord reads an activity's theme */
    private static boolean floating(ActivityInfo a, int user) {
        var e = com.android.internal.policy.AttributeCache.instance().get(a.packageName, a.getThemeResource(), com.android.internal.R.styleable.Window, user);
        return e != null && e.array.getBoolean(com.android.internal.R.styleable.Window_windowIsFloating, false);
    }
}

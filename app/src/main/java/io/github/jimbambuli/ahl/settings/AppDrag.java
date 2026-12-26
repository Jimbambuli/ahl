package io.github.jimbambuli.ahl.settings;

import android.annotation.SuppressLint;
import android.app.PendingIntent;
import android.content.ClipData;
import android.content.ClipDescription;
import android.content.Intent;
import android.os.Process;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewConfiguration;
import android.widget.ImageView;

/** Drags an app to the desktop, which gets a link to its menu entry from the system: with a mouse by moving it pressed, with a finger after a long press. */
final class AppDrag implements View.OnTouchListener, View.OnLongClickListener {
    private final MainActivity a;
    private final Apps.App app;
    private final ImageView icon;
    private boolean armed;
    private float x, y;

    private AppDrag(MainActivity activity, Apps.App app, ImageView icon) {
        a = activity;
        this.app = app;
        this.icon = icon;
    }

    static void from(View v, MainActivity a, Apps.App app, ImageView icon) {
        AppDrag d = new AppDrag(a, app, icon);
        v.setOnTouchListener(d);
        v.setOnLongClickListener(d);
    }

    @SuppressLint("ClickableViewAccessibility")  // only watches: the view handles the click
    @Override
    public boolean onTouch(View v, MotionEvent e) {
        switch (e.getActionMasked()) {
            case MotionEvent.ACTION_DOWN:
                armed = e.getToolType(0) == MotionEvent.TOOL_TYPE_MOUSE && e.getButtonState() == MotionEvent.BUTTON_PRIMARY;
                x = e.getX();
                y = e.getY();
                // the list would scroll with it (a mouse has its wheel for that)
                if (armed) v.getParent().requestDisallowInterceptTouchEvent(true);
                break;
            case MotionEvent.ACTION_MOVE:
                if (armed && Math.hypot(e.getX() - x, e.getY() - y) > ViewConfiguration.get(a).getScaledTouchSlop()) start(v);
                break;
            case MotionEvent.ACTION_UP:
            case MotionEvent.ACTION_CANCEL:
                armed = false;
                break;
            default:
                break;
        }
        return false;
    }

    @Override
    public boolean onLongClick(View v) {
        return start(v);
    }

    /** As AOSP's launchers drag an app (MIMETYPE_APPLICATION_ACTIVITY, hidden): Android gives it to no app's window. */
    private boolean start(View v) {
        armed = false;
        Intent launch = a.getPackageManager().getLaunchIntentForPackage(app.pkg());
        if (launch == null) {
            a.message(a.getString(R.string.cannot_start, app.label()));
            return true;
        }
        Intent item = new Intent()
                .putExtra("android.intent.extra.PENDING_INTENT", PendingIntent.getActivity(a, 0, launch, PendingIntent.FLAG_IMMUTABLE))
                .putExtra(Intent.EXTRA_USER, Process.myUserHandle());
        ClipData clip = new ClipData(new ClipDescription(app.label(), new String[] {"application/vnd.android.activity"}), new ClipData.Item(item));
        if (!v.startDragAndDrop(clip, new View.DragShadowBuilder(icon), null, View.DRAG_FLAG_GLOBAL | View.DRAG_FLAG_OPAQUE)) return false;
        MainActivity.config.execute(() -> {
            AppSettings s = a.settings.get(app.pkg());
            if (s != null && Boolean.TRUE.equals(s.menuEntry()) || !Apps.has(a, app.pkg(), Apps.Part.MENU_ENTRY)) return;
            a.ui.post(() -> {
                v.cancelDragAndDrop();
                if (!a.isDestroyed()) noEntry();
            });
        });
        return true;
    }

    private void noEntry() {
        a.message(a.getString(R.string.drag_no_entry, app.label()), R.string.menu_add, () -> MainActivity.config.execute(() -> {
            Boolean now = a.settings.menu(app.pkg(), true);
            if (now == null) a.ui.post(() -> a.message(a.getString(R.string.menu_failed, app.label())));
        }));
    }
}

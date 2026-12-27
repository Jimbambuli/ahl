package io.github.jimbambuli.ahl.hello;

import android.app.ActivityManager;
import android.content.BroadcastReceiver;
import android.content.ClipData;
import android.content.ClipDescription;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.graphics.Canvas;
import android.graphics.Point;
import android.os.PersistableBundle;
import android.view.MotionEvent;
import android.view.View;

/** What an app may ask for beyond any use (limits.sh): a very long title, service names, a huge drag shadow, a program that outlives it; a sensitive clip and its clearing. */
class Limits extends BroadcastReceiver {
    private final Main main;
    Limits(Main m) { main = m; }

    @Override public void onReceive(Context c, Intent i) {
        String step = i.getStringExtra("step");
        ClipboardManager cm = main.getSystemService(ClipboardManager.class);
        switch (step) {
            case "title":   // 3 bytes a character, not at a multiple of 3
                main.setTaskDescription(new ActivityManager.TaskDescription.Builder().setLabel("x" + "\u20ac".repeat(20000)).build());
                break;
            case "names":
                new Thread(() -> {
                    try {
                        java.lang.reflect.Method m = Class.forName("android.os.ServiceManager").getMethod("checkService", String.class);
                        for (int n = 0; n < 50; n++) m.invoke(null, "long" + n + "x".repeat(50000));
                        for (int n = 0; n < 6000; n++) m.invoke(null, "limits.name" + n);
                        Main.log("limits names done");
                    } catch (ReflectiveOperationException e) { Main.log("limits names " + e); }
                }).start();
                return;
            case "secret":
                ClipData d = ClipData.newPlainText("", "secret-word");
                PersistableBundle x = new PersistableBundle();
                x.putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true);
                d.getDescription().setExtras(x);
                cm.setPrimaryClip(d);
                break;
            case "clear": cm.clearPrimaryClip(); break;
            case "huge": huge(); break;
            case "orphan":
                try { Runtime.getRuntime().exec(new String[] {"/system/bin/sleep", "9871"}); } catch (java.io.IOException e) { Main.log("limits orphan " + e); return; }
                break;
            default: return;
        }
        Main.log("limits " + step);
    }

    /** a press moved on this view starts a drag with a shadow of 6000 x 6000 px */
    private void huge() {
        View v = new View(main);
        v.setBackgroundColor(0xff13a7e5);
        boolean[] on = {false};
        v.setOnTouchListener((w, e) -> {
            if (e.getActionMasked() == MotionEvent.ACTION_MOVE && !on[0]) {
                on[0] = true;
                Main.log("limits drag " + w.startDragAndDrop(ClipData.newPlainText("", "huge"), new View.DragShadowBuilder(w) {
                    @Override public void onProvideShadowMetrics(Point size, Point touch) { size.set(6000, 6000); touch.set(3000, 1500); }
                    @Override public void onDrawShadow(Canvas c) { c.drawColor(0xffcc3366); }
                }, null, View.DRAG_FLAG_GLOBAL));
            }
            return true;
        });
        main.addContentView(v, new android.view.ViewGroup.LayoutParams(-1, -1));
    }
}

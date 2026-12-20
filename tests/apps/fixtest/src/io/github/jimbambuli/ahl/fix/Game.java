package io.github.jimbambuli.ahl.fix;

import android.app.Activity;
import android.content.res.Configuration;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.os.Bundle;
import android.util.Log;
import android.view.MotionEvent;
import android.view.View;
import android.view.WindowInsets;
import android.view.WindowInsetsController;

/** The game: its whole view one colour (#d4652f) with a white cross through its middle; a press logs where it is in the view */
public class Game extends Activity {
    static final String TAG = "FIX";

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        View v = new View(this) {
            final Paint p = new Paint();
            @Override protected void onDraw(Canvas c) {
                c.drawColor(0xffd4652f);
                p.setColor(Color.WHITE);
                p.setStrokeWidth(4);
                c.drawLine(getWidth() / 2f, 0, getWidth() / 2f, getHeight(), p);
                c.drawLine(0, getHeight() / 2f, getWidth(), getHeight() / 2f, p);
            }
            @Override protected void onSizeChanged(int w, int h, int ow, int oh) {
                Log.i(TAG, "game view " + w + "x" + h + " task " + getTaskId());
            }
            @Override public boolean onTouchEvent(MotionEvent e) {
                if (e.getActionMasked() == MotionEvent.ACTION_DOWN)
                    Log.i(TAG, "game touch " + Math.round(e.getX()) + " " + Math.round(e.getY()) + " in " + getWidth() + "x" + getHeight());
                return true;
            }
        };
        setContentView(v);
        // as Unity: the system bars hidden, shown again for a moment by a swipe
        WindowInsetsController ic = getWindow().getInsetsController();
        ic.hide(WindowInsets.Type.systemBars());
        ic.setSystemBarsBehavior(WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
        Log.i(TAG, "game create task " + getTaskId() + " " + config(getResources().getConfiguration()));
    }

    static String config(Configuration c) {
        return "config " + c.screenWidthDp + "x" + c.screenHeightDp + " dp sw " + c.smallestScreenWidthDp + " dpi " + c.densityDpi
                + " orientation " + (c.orientation == Configuration.ORIENTATION_LANDSCAPE ? "landscape" : "portrait");
    }

    @Override public void onConfigurationChanged(Configuration c) {
        super.onConfigurationChanged(c);
        Log.i(TAG, "game " + config(c));
    }

    @Override protected void onResume() { super.onResume(); Log.i(TAG, "game resume"); }

    // UnityPlayer.destroy: the player ends its process
    @Override protected void onDestroy() {
        super.onDestroy();
        Log.i(TAG, "game destroy");
        android.os.Process.killProcess(android.os.Process.myPid());
    }
}

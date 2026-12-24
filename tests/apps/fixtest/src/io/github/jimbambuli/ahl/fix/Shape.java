package io.github.jimbambuli.ahl.fix;

import android.app.Activity;
import android.content.Intent;
import android.content.pm.ActivityInfo;
import android.graphics.Rect;
import android.os.Bundle;
import android.util.Log;

/** Activities of a shape of their own in the manifest that handle no configuration change: how often each is made at a start (windowstart.sh). */
public class Shape extends Activity {
    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        Rect r = getWindowManager().getCurrentWindowMetrics().getBounds();
        Log.i(Game.TAG, "shape create " + getClass().getSimpleName() + " " + r.width() + "x" + r.height() + " task " + getTaskId() + " again " + (b != null));
        String next = getIntent().getStringExtra("next");
        if (next != null && b == null) getWindow().getDecorView().postDelayed(() -> startActivity(new Intent().setClassName(this, Shape.class.getName() + "$" + next)), 1000);
    }

    public static class Plain extends Shape { }
    public static class Portrait extends Shape { }
    public static class Landscape extends Shape { }
    public static class Sensor extends Shape { }
    public static class PortraitFixed extends Shape { }
    public static class LandscapeFixed extends Shape { }
    public static class PortraitMax extends Shape { }
    public static class Least extends Shape { }
    /** asks for its orientation itself, as on a device made again where that changes its size */
    public static class Asks extends Shape {
        @Override protected void onCreate(Bundle b) { setRequestedOrientation(ActivityInfo.SCREEN_ORIENTATION_PORTRAIT); super.onCreate(b); }
    }
}

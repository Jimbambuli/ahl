package io.github.jimbambuli.ahl.win;
import android.content.Intent;
/** Starts Newer in a task of its own from its onCreate and takes "ms" to draw at another size: of a window the desktop opens at the size it had, its first frame comes later than Newer's (focuslate.sh). */
public class Older extends android.app.Activity {
    @Override protected void onCreate(android.os.Bundle b) {
        super.onCreate(b);
        Main.log("older created task " + getTaskId());
        android.view.View v = new android.view.View(this);
        v.setBackgroundColor(0xff336699);
        setContentView(v);
        if (getIntent().hasExtra("ms")) startActivity(new Intent(this, Newer.class).setFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_MULTIPLE_TASK));
    }
    @Override public void onConfigurationChanged(android.content.res.Configuration c) {
        super.onConfigurationChanged(c);
        android.os.SystemClock.sleep(getIntent().getIntExtra("ms", 0));
    }
}

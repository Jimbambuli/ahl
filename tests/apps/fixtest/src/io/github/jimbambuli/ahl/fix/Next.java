package io.github.jimbambuli.ahl.fix;

import android.app.Activity;
import android.os.Bundle;
import android.util.Log;
import android.view.View;

/** What Opener goes on to in its own task (windowstart.sh). */
public class Next extends Activity {
    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        View v = new View(this);
        v.setBackgroundColor(0xff3f9fbf);
        setContentView(v);
        Log.i(Game.TAG, "next create task " + getTaskId());
    }
}

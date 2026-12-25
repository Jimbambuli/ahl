package io.github.jimbambuli.ahl.fix;

import android.app.Activity;
import android.os.Bundle;
import android.util.Log;
import android.view.View;

/** Takes 2 s to its first frame: the user goes on before (windowstart.sh). */
public class Slow extends Activity {
    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        Log.i(Game.TAG, "slow create task " + getTaskId());
        android.os.SystemClock.sleep(2000);
        View v = new View(this);
        v.setBackgroundColor(0xff7f6f2f);
        setContentView(v);
    }
}

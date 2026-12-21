package io.github.jimbambuli.ahl.evtest;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;

/** Test app of the smoke test "events": its service Watch registers receivers for system broadcasts, schedules jobs and alarms (Work) and logs what arrives ("EV ...") with the state an app reads then. Public SDK; headless the activity only starts it. */
public class Main extends Activity {
    static void log(String s) { System.err.println("EV " + s); }

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        startForegroundService(new Intent(this, Watch.class));
        if (getIntent().getBooleanExtra("io.github.jimbambuli.ahl.headless", false)) finish();
    }
}

package io.github.jimbambuli.ahl.win;
import android.content.Intent;
/** A click starts Newer in a task behind this one (focuslate.sh). */
public class Front extends android.app.Activity {
    @Override protected void onCreate(android.os.Bundle b) {
        super.onCreate(b);
        Main.log("front created task " + getTaskId());
        android.view.View v = new android.view.View(this);
        v.setBackgroundColor(0xff663399);
        v.setOnClickListener(w -> startActivity(new Intent(this, Newer.class).setFlags(Intent.FLAG_ACTIVITY_NEW_DOCUMENT | Intent.FLAG_ACTIVITY_MULTIPLE_TASK),
                android.app.ActivityOptions.makeTaskLaunchBehind().toBundle()));
        setContentView(v);
    }
}

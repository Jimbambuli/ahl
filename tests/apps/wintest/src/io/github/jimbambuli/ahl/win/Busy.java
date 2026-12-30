package io.github.jimbambuli.ahl.win;
/** Goes on to Slow in the same task 3 s after its creation, before a window of its own (focuslate.sh holds the broker meanwhile). */
public class Busy extends android.app.Activity {
    @Override protected void onCreate(android.os.Bundle b) {
        super.onCreate(b);
        Main.log("busy created task " + getTaskId());
        android.os.SystemClock.sleep(3000);
        startActivity(new android.content.Intent(this, Slow.class));
    }
}

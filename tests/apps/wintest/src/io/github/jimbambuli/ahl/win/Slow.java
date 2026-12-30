package io.github.jimbambuli.ahl.win;
/** Takes "ms" before its first frame; with "end" it ends then without a window. In a process of its own, so that the window before is shown meanwhile. */
public class Slow extends android.app.Activity {
    @Override protected void onCreate(android.os.Bundle b) {
        super.onCreate(b);
        Main.log("slow created task " + getTaskId());
        android.os.SystemClock.sleep(getIntent().getIntExtra("ms", 0));
        if (getIntent().getBooleanExtra("end", false)) { finish(); return; }
        android.view.View v = new android.view.View(this);
        v.setBackgroundColor(0xff993366);
        setContentView(v);
    }
}

package io.github.jimbambuli.ahl.win;
/** The window of Older's start, in a process of its own: Older holds its main thread. */
public class Newer extends android.app.Activity {
    @Override protected void onCreate(android.os.Bundle b) {
        super.onCreate(b);
        Main.log("newer created task " + getTaskId());
        android.view.View v = new android.view.View(this);
        v.setBackgroundColor(0xff993366);
        setContentView(v);
    }
}

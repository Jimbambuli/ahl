package io.github.jimbambuli.ahl.win;
import android.content.Intent;
/** Starts Slow in a task of its own once its own first frame is committed: the desktop's word that this window is active comes after that start (focuslate.sh). Extra "after": ms later; "ms", "end" for Slow. */
public class First extends android.app.Activity {
    private boolean gone;
    @Override protected void onCreate(android.os.Bundle b) {
        super.onCreate(b);
        android.view.View v = new android.view.View(this);
        v.setBackgroundColor(0xff336699);
        setContentView(v);
        v.getViewTreeObserver().registerFrameCommitCallback(() -> v.postDelayed(() -> {
            if (gone) return;
            gone = true;
            startActivity(new Intent(this, Slow.class).putExtras(getIntent()).setFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_MULTIPLE_TASK));
        }, getIntent().getIntExtra("after", 0)));
    }
}

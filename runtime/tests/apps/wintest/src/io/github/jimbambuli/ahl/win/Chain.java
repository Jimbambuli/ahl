package io.github.jimbambuli.ahl.win;
import android.content.Intent;
/** Opens the next one in a task of its own and ends, "left" times, 0 to 39 ms after it resumed: some starts meet the desktop's focus for the last window. */
public class Chain extends android.app.Activity {
    private boolean gone;
    @Override protected void onCreate(android.os.Bundle b) {
        super.onCreate(b);
        android.widget.TextView v = new android.widget.TextView(this);
        v.setText("chain");
        setContentView(v);
    }
    @Override protected void onResume() {
        super.onResume();
        if (gone) return;
        gone = true;
        int left = getIntent().getIntExtra("left", 0);
        if (left % 50 == 0) Main.log("chain left " + left);
        if (left == 0) return;
        Intent next = new Intent(this, Chain.class).putExtra("left", left - 1).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_MULTIPLE_TASK);
        new android.os.Handler(getMainLooper()).postDelayed(() -> {
            if (left % 2 == 0) finish();
            startActivity(next);
            finish();
        }, left % 100 == 0 ? 1600 : left * 7 % 40);   // the pause: ActivityTaskManager ends an app that starts 200 without one (WindowProcessController)
    }
}

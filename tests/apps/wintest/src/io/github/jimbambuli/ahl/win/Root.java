package io.github.jimbambuli.ahl.win;
import android.content.Intent;
import android.os.Handler;
/** The root of a task of its own: first Back (the activity client controller asks the root to finish), then again with RootB over it, which ends both with finishAffinity. */
public class Root extends Main {
    @Override void content() { setContentView(column(0xffeeeeee, block(0xff444444, "root", () -> { }))); }
    @Override protected void onResume() {
        super.onResume();
        if (Up.phase == 4) { Up.phase = 5; new Handler(getMainLooper()).postDelayed(() -> { log("client back Root"); onBackPressed(); }, 1000); }
        else if (Up.phase == 6) { Up.phase = 7; startActivity(new Intent(this, RootB.class)); }
    }
    @Override protected void onDestroy() {
        super.onDestroy();
        if (Up.phase == 5) { Up.phase = 6; getApplicationContext().startActivity(new Intent(this, Root.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_MULTIPLE_TASK)); }
    }
}

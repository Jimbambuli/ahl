package io.github.jimbambuli.ahl.fix;

import android.app.Activity;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Intent;
import android.os.Bundle;
import android.util.Log;
import android.view.MotionEvent;
import android.view.View;

/** A window whose click opens another one, in the ways apps do it (windowstart.sh); "how" from the last Cmd "open". */
public class Opener extends Activity {
    static String how = "";
    static Opener now;

    static Intent gamepad() {
        return new Intent(Intent.ACTION_MAIN).setClassName("io.github.jimbambuli.ahl.gamepad", "io.github.jimbambuli.ahl.gamepad.Main")
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
    }

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        View v = new View(this);
        v.setBackgroundColor(0xffbf3f8f);
        v.setOnTouchListener((w, e) -> {
            if (e.getActionMasked() == MotionEvent.ACTION_UP) open();
            return true;
        });
        setContentView(v);
        now = this;
        Log.i(Game.TAG, "opener create task " + getTaskId());
    }

    void open() {
        Log.i(Game.TAG, "opener click " + how + " task " + getTaskId());
        switch (how) {
            case "other": startActivity(gamepad()); break;
            case "own": startActivity(new Intent(this, Opener.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_MULTIPLE_TASK)); break;
            case "document": startActivity(new Intent(this, Opener.class).setData(android.net.Uri.parse("document:1")).addFlags(Intent.FLAG_ACTIVITY_NEW_DOCUMENT)); break;
            case "late": later(1000); break;
            case "background": later(8000); break;
            case "finish": startActivity(gamepad()); finish(); break;
            case "finished": finish(); startActivity(gamepad()); break;
            case "next-finish": next(); finish(); break;
            case "finish-next": finish(); next(); break;
            case "affinity-next": finishAffinity(); next(); break;
            case "finish-100-next": finish(); nextIn(100); break;
            case "finish-500-next": finish(); nextIn(500); break;
            case "recreate": recreate(); break;
            case "link": startActivity(new Intent(Intent.ACTION_VIEW, android.net.Uri.parse("https://example.org/opened"))); break;
            case "share": startActivity(Intent.createChooser(new Intent(Intent.ACTION_SEND).setType("image/png"), null)); break;
        }
    }

    private void next() { startActivity(new Intent(this, Next.class)); }
    private void nextIn(long ms) { new android.os.Handler(getMainLooper()).postDelayed(this::next, ms); }

    private void later(long ms) {
        getWindow().getDecorView().postDelayed(() -> { Log.i(Game.TAG, "opener starts after " + ms + " ms"); startActivity(gamepad()); }, ms);
    }

    static void post(android.content.Context c) {
        NotificationManager nm = c.getSystemService(NotificationManager.class);
        nm.createNotificationChannel(new NotificationChannel("open", "Open", NotificationManager.IMPORTANCE_DEFAULT));
        nm.notify(1, new Notification.Builder(c, "open").setSmallIcon(android.R.drawable.ic_dialog_info).setContentTitle("Open gamepad")
                .setContentIntent(PendingIntent.getActivity(c, 0, gamepad(), PendingIntent.FLAG_IMMUTABLE)).setAutoCancel(true).build());
    }
}

package io.github.jimbambuli.ahl.fix;

import android.app.Activity;
import android.app.ActivityOptions;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Intent;
import android.os.Bundle;
import android.os.Handler;
import android.util.Log;
import android.view.View;

/** Starts activities by itself at the times of its extra "plan" ("MS:KIND,...", since it was made); "back" MS: it moves its task to the back then, 0 in onCreate (windowstart.sh). */
public class Later extends Activity {
    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        View v = new View(this);
        v.setBackgroundColor(0xff5f3fbf);
        setContentView(v);
        Log.i(Game.TAG, "later create task " + getTaskId());
        Handler h = new Handler(getMainLooper());
        int back = getIntent().getIntExtra("back", -1);
        if (back == 0) back(); else if (back > 0) h.postDelayed(this::back, back);
        for (String s : getIntent().getStringExtra("plan").split(",")) {
            String[] p = s.split(":");
            h.postDelayed(() -> start(p[1], p[0]), Long.parseLong(p[0]));
        }
    }

    private void back() { Log.i(Game.TAG, "later goes to the back: " + moveTaskToBack(true)); }

    private void start(String kind, String at) {
        Log.i(Game.TAG, "later starts " + kind + " at " + at);
        Intent i = Opener.gamepad().addFlags(Intent.FLAG_ACTIVITY_MULTIPLE_TASK);
        switch (kind) {
            case "activity": startActivity(i); break;
            case "context": getApplicationContext().startActivity(i); break;
            case "own": startActivity(new Intent(this, Next.class)); break;   // in its own task
            case "dialog": startActivity(new Intent(Intent.ACTION_DELETE, android.net.Uri.parse("package:io.github.jimbambuli.ahl.gamepad"))); break;   // the package installer's, in its own task too
            case "pending": try {   // with all an app can opt in to
                pending(i).send(this, 0, null, null, null, null, ActivityOptions.makeBasic()
                        .setPendingIntentBackgroundActivityStartMode(ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED).toBundle());
            } catch (PendingIntent.CanceledException e) { Log.i(Game.TAG, "later: " + e); } break;
            case "fullscreen":
                NotificationManager nm = getSystemService(NotificationManager.class);
                nm.createNotificationChannel(new NotificationChannel("later", "Later", NotificationManager.IMPORTANCE_HIGH));
                nm.notify(2, new Notification.Builder(this, "later").setSmallIcon(android.R.drawable.ic_dialog_info).setContentTitle("Later")
                        .setFullScreenIntent(pending(i), true).build());
                break;
        }
    }

    private PendingIntent pending(Intent i) {
        return PendingIntent.getActivity(this, 0, i, PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT, ActivityOptions.makeBasic()
                .setPendingIntentCreatorBackgroundActivityStartMode(ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED).toBundle());
    }
}

package io.github.jimbambuli.ahl.fix;

import android.app.Activity;
import android.app.PendingIntent;
import android.app.PictureInPictureParams;
import android.app.RemoteAction;
import android.content.Intent;
import android.content.res.Configuration;
import android.graphics.drawable.Icon;
import android.os.Bundle;
import android.util.Log;
import android.util.Rational;
import android.view.View;

/** A video player's activity: one colour (#3a8fc0, or the extra "color"); "pip" (Cmd) puts it into picture-in-picture at 16:9 with an action, which changes both */
public class Video extends Activity {
    static Video now;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        View v = new View(this);
        v.setBackgroundColor(getIntent().getIntExtra("color", 0xff3a8fc0));
        setContentView(v);
        now = this;
        Log.i(Game.TAG, "video create task " + getTaskId() + " " + Game.config(getResources().getConfiguration()));
        pipAsked = getIntent().getBooleanExtra("pip", false);
    }

    private boolean pipAsked;  // Android takes it from a resumed activity only

    @Override protected void onResume() {
        super.onResume();
        if (pipAsked) { pipAsked = false; pip(); }
    }

    @Override protected void onNewIntent(Intent i) {
        super.onNewIntent(i);
        if (i.getBooleanExtra("pip", false)) pip();
    }

    PictureInPictureParams params(int w, int h, String action) {
        PendingIntent pi = PendingIntent.getBroadcast(this, 1, new Intent(this, Cmd.class).putExtra("cmd", "action"), PendingIntent.FLAG_IMMUTABLE);
        RemoteAction a = new RemoteAction(Icon.createWithResource(this, android.R.drawable.ic_media_pause), action, action, pi);
        return new PictureInPictureParams.Builder().setAspectRatio(new Rational(w, h)).setActions(java.util.List.of(a)).build();
    }

    void pip() {
        boolean r = enterPictureInPictureMode(params(16, 9, "Pause"));
        Log.i(Game.TAG, "video pip asked " + r);
    }

    @Override public void onPictureInPictureModeChanged(boolean in, Configuration c) {
        super.onPictureInPictureModeChanged(in, c);
        Log.i(Game.TAG, "video pip " + in + " " + Game.config(c) + " task " + getTaskId());
    }

    @Override protected void onDestroy() { super.onDestroy(); now = null; Log.i(Game.TAG, "video destroy"); }
}

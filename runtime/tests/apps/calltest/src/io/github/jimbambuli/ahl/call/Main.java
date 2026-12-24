package io.github.jimbambuli.ahl.call;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;

/** The call's window: opened by the full-screen intent or by the notification's Answer. */
public class Main extends Activity {
    static Main shown;
    @Override protected void onDestroy() { super.onDestroy(); if (shown == this) shown = null; }
    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        shown = this;
        android.widget.TextView t = new android.widget.TextView(this);
        t.setText("Call");
        setContentView(t);
        onNewIntent(getIntent());
    }
    @Override protected void onNewIntent(Intent i) {
        super.onNewIntent(i);
        String what = i.getStringExtra("do");
        Phone.log("window " + (what == null ? "opened" : what));
        if (what != null) Phone.of(this).run(what);
    }
}

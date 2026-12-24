package io.github.jimbambuli.ahl.call;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

public class Cmd extends BroadcastReceiver {
    @Override public void onReceive(Context c, Intent i) { Phone.of(c).run(i.getStringExtra("do")); }
}

package io.github.jimbambuli.ahl.hello;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

/** Manifest receiver of io.github.jimbambuli.ahl.prov: logs what it gets; in an ordered broadcast it sets the result data.
 *  ACTIVE: the notifications NotificationManager shows it (the part notify: another app's are not among them). */
public class Rcv extends BroadcastReceiver {
    @Override public void onReceive(Context c, Intent in) {
        System.err.println("RCV " + c.getPackageName() + " got " + in.getAction() + " ordered " + isOrderedBroadcast());
        if ("io.github.jimbambuli.ahl.ACTIVE".equals(in.getAction())) {
            StringBuilder b = new StringBuilder();
            for (android.service.notification.StatusBarNotification n : c.getSystemService(android.app.NotificationManager.class).getActiveNotifications())
                b.append(' ').append(n.getPackageName()).append(':').append(n.getId());
            System.err.println("RCV " + c.getPackageName() + " active notifications" + (b.length() == 0 ? " none" : b));
        }
        if (isOrderedBroadcast()) setResultData("from " + c.getPackageName());
    }
}

package io.github.jimbambuli.ahl.crash;

import android.app.ActivityManager;
import android.app.ApplicationExitInfo;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;

/** The last end of the app's processes as the app is told it, with its tombstone (a protobuf). */
public class Report extends BroadcastReceiver {
    @Override public void onReceive(Context c, Intent i) {
        String m = i.getStringExtra("mode");
        for (ApplicationExitInfo e : c.getSystemService(ActivityManager.class).getHistoricalProcessExitReasons(null, 0, 0)) {
            if (e.getProcessName().endsWith(":report")) continue;
            String t = "none";
            try (InputStream s = e.getTraceInputStream()) {
                if (s != null) {
                    String x = new String(s.readAllBytes(), StandardCharsets.ISO_8859_1);
                    t = x.length() + " bytes, the function " + x.contains("Main_fault");
                }
            } catch (java.io.IOException x) { t = x.toString(); }
            System.err.println("CR exit " + m + " reason " + e.getReason() + " status " + e.getStatus() + " pid " + e.getPid() + " " + e.getProcessName() + " trace " + t);
            break;
        }
        System.err.println("CR report done " + m);
    }
}

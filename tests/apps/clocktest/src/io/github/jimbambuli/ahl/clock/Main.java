package io.github.jimbambuli.ahl.clock;

import android.app.Activity;
import android.app.AlarmManager;
import android.content.ComponentName;
import android.content.Intent;
import android.os.Bundle;
import android.provider.AlarmClock;
import android.util.Log;

/** Test app of the part clock: android.provider.AlarmClock's calls as another app makes them. The extra "do": ACTION[,NAME=VALUE...] (numbers as int, true as boolean), "find" which activity answers each, "next" the next alarm clock, "finish". */
public final class Main extends Activity {
    private static final String[] ACTIONS = {AlarmClock.ACTION_SET_ALARM, AlarmClock.ACTION_SET_TIMER, AlarmClock.ACTION_SHOW_ALARMS, AlarmClock.ACTION_SHOW_TIMERS,
            AlarmClock.ACTION_DISMISS_ALARM, AlarmClock.ACTION_DISMISS_TIMER, AlarmClock.ACTION_SNOOZE_ALARM};

    private static void log(String s) { Log.i("CLOCK", "CLOCK " + s); }

    @Override protected void onCreate(Bundle b) { super.onCreate(b); onNewIntent(getIntent()); }

    @Override protected void onNewIntent(Intent i) {
        String c = i.getStringExtra("do");
        if (c == null) return;
        try { run(c.split(",")); } catch (RuntimeException e) { log("FAILED " + c + " " + e); }
        log("done " + c);
    }

    private void run(String[] c) {
        switch (c[0]) {
            case "find":
                for (String a : ACTIONS) {
                    ComponentName n = new Intent(a).resolveActivity(getPackageManager());
                    log("find " + a + " " + (n == null ? "none" : n.flattenToString()));
                }
                return;
            case "next": {
                AlarmManager.AlarmClockInfo n = getSystemService(AlarmManager.class).getNextAlarmClock();
                log("next " + (n == null ? "none" : n.getTriggerTime() / 1000));
                return;
            }
            case "finish": finishAndRemoveTask(); return;
        }
        Intent i = new Intent("android.intent.action." + c[0]);
        for (int k = 1; k < c.length; k++) {
            String[] v = c[k].split("=", 2);
            if (v[1].equals("true")) i.putExtra(v[0], true);
            else if (v[1].matches("\\d+")) i.putExtra(v[0], Integer.parseInt(v[1]));
            else i.putExtra(v[0], v[1]);
        }
        startActivity(i);
    }
}

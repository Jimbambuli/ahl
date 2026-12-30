package ahl;

import android.app.AlarmManager;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.os.Handler;
import android.os.SystemClock;
import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;

/** The computer wakes for the next alarm clock (AlarmManager.setAlarmClock), for no other alarm. ahl outside the world sets a timer of the user's systemd for it (rust/host/src/alarm.rs) and has AHL_ALARM only where that may wake the computer;
 *  the timer stays when this world ends, and starts AHL a minute before the alarm. */
final class DesktopAlarm {
    private static final String DIR = System.getenv("AHL_ALARM");
    private static final long SETTLED_MS = 20_000, ANSWER_MS = 1_000;
    private static Handler handler;
    private static AlarmManager alarms;
    private static boolean settled;   // an alarm was there, or the apps had the time to set theirs again after BOOT_COMPLETED: before, none says nothing
    private static boolean bag;
    private static Boolean lid;
    private static long told = -1;

    static boolean there() { return DIR != null; }

    /** Without a choice of the user's: not on a computer with a lid, which may wake in a bag (its lid was closed, or it left the mains, only after it went to sleep) */
    static boolean on() {
        String v = AppConfig.get(AppConfig.STARTER, "wake");
        return v == null ? !lid() : v.equals("on");
    }

    static void start(Context ctx) {
        if (!there()) return;
        handler = com.android.internal.os.BackgroundThread.getHandler();
        alarms = ctx.getSystemService(AlarmManager.class);
        BroadcastReceiver r = new BroadcastReceiver() {
            @Override public void onReceive(Context c, Intent i) {
                if (Intent.ACTION_BOOT_COMPLETED.equals(i.getAction())) handler.postDelayed(() -> { synchronized (DesktopAlarm.class) { settled = true; } update(); }, SETTLED_MS);
                else update();
            }
        };
        IntentFilter f = new IntentFilter(AlarmManager.ACTION_NEXT_ALARM_CLOCK_CHANGED);
        f.addAction(Intent.ACTION_BOOT_COMPLETED);
        ctx.registerReceiver(r, f, null, handler);
    }

    /** ... the setting changed */
    static void later() { if (there()) handler.post(DesktopAlarm::update); }

    private static synchronized void update() {
        AlarmManager.AlarmClockInfo next = alarms.getNextAlarmClock();
        settled |= next != null;
        long at = next == null || !on() || bag ? 0 : next.getTriggerTime();
        if (next == null && !settled || at == told) return;
        try {
            Path file = Path.of(DIR, "at");
            if (at == 0) Files.deleteIfExists(file);
            else {
                Path anew = Path.of(DIR, "at.new");
                Files.writeString(anew, at + "\n");
                Files.move(anew, file, StandardCopyOption.ATOMIC_MOVE);
            }
            told = at;
            D.log("broker: the computer wakes " + (at == 0 ? "for no alarm" : "for the alarm at " + new java.util.Date(at)) + (bag ? " (its lid is closed, on battery)" : ""));
        } catch (IOException e) { D.warn("broker: the computer's wake-up for an alarm: " + e); }
    }

    /** The machine's sleep, on the system bus' thread, while logind waits: with the lid closed and on battery the computer is in a bag, or may be, and no alarm wakes it. */
    static void sleep(Dbus bus, boolean before) {
        if (!there()) return;
        boolean closed = false;
        if (before) try {
            closed = Boolean.TRUE.equals(bus.get(DesktopIdle.LOGIN, DesktopIdle.LOGIN_PATH, DesktopIdle.LOGIN + ".Manager", "LidClosed"))
                    && Boolean.FALSE.equals(bus.get(DesktopIdle.LOGIN, DesktopIdle.LOGIN_PATH, DesktopIdle.LOGIN + ".Manager", "OnExternalPower"));
        } catch (Dbus.Error e) { D.warn("broker: lid and mains before the machine's sleep: " + e.getMessage()); }
        synchronized (DesktopAlarm.class) { bag = closed; }
        update();
        if (!closed) return;
        File set = new File(DIR, "set");
        for (long end = SystemClock.uptimeMillis() + ANSWER_MS; !gone(set); SystemClock.sleep(10))
            if (SystemClock.uptimeMillis() > end) { D.warn("broker: the timer of the alarm is still there after " + ANSWER_MS + " ms"); return; }
    }
    private static boolean gone(File set) {
        try { return !set.exists() || new String(Files.readAllBytes(set.toPath()), StandardCharsets.UTF_8).equals("none"); }
        catch (IOException e) { return false; }
    }

    /** Has the computer a lid? No answer: as if it had one. */
    private static synchronized boolean lid() {
        if (lid == null) try {
            Dbus bus = Dbus.system();
            try { lid = !Boolean.FALSE.equals(bus.get("org.freedesktop.UPower", "/org/freedesktop/UPower", "org.freedesktop.UPower", "LidIsPresent")); }
            finally { bus.close(); }
        } catch (Dbus.Error e) { D.log("broker: no word on a lid: " + e.getMessage()); return true; }
        return lid;
    }
}

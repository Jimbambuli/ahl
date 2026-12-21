package ahl;

import android.app.ActivityManager;
import android.app.UiModeManager;
import android.app.AlarmManager;
import android.content.Context;
import android.content.res.Configuration;
import android.os.Environment;
import android.os.LocaleList;
import android.os.SystemProperties;
import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.Locale;

/**
 * The desktop's settings that a device's user sets in Android's Settings (AHL 8.3 §4, §8 Desktop): the desktop is the user
 * here, and the broker sets them through the same AOSP interfaces as the Settings app, so the system services do and send
 * what they do on a device:
 * <ul>
 * <li>Time zone: systemd-timedated's Timezone (org.freedesktop.timedate1, system bus), at the start and on each change, as
 *     the device's zone (AlarmManager.setTimeZone: AlarmManagerService sets persist.sys.timezone, sends
 *     ACTION_TIMEZONE_CHANGED, and every process takes the new zone). The device world has no automatic time zone detection
 *     (no telephony, no geolocation provider). The world starts in the desktop's zone already (device-world.sh).</li>
 * <li>Dark theme: the Settings portal's org.freedesktop.appearance color-scheme (1: dark), at the start and on each change,
 *     as UiModeManager.setNightMode (as Settings' dark theme switch): UiModeManagerService changes the configuration, apps
 *     get CONFIGURATION_CHANGED and their configuration's night mode.</li>
 * <li>What the user sets in Android's own Settings for them (Dark theme, Display size) works and stays, also after a restart: the
 *     desktop's value is applied when it differs from the last one this world took from the desktop (at the start or on its
 *     change), so the later change of the two wins; the desktop's value of the last start is kept (ahl_desktop_display). Text
 *     size is the user's alone.</li>
 * <li>Language and region formats: the desktop's (DesktopFormats: language, region, hour cycle, first day of the week,
 *     temperature unit). The desktop changes them for a new session; a world started with those of its last run
 *     (/data/system/ahl_locale, device-world.sh) changes them to the desktop's as Settings' language picker does
 *     (updatePersistentConfiguration): ActivityManagerService sends ACTION_LOCALE_CHANGED. The session's environment is
 *     fixed at its start, so a change shows at the next start of AHL.</li>
 * </ul>
 */
final class DesktopState {
    static final String TIMEDATE = "org.freedesktop.timedate1", TIMEDATE_PATH = "/org/freedesktop/timedate1",
            APPEARANCE = "org.freedesktop.appearance";
    private final Context ctx;

    private DesktopState(Context ctx) { this.ctx = ctx; }

    static void start(Context ctx) {
        DesktopState s = new DesktopState(ctx);
        s.language();
        Thread t = new Thread(() -> { s.timeZone(); s.darkTheme(); }, "desktop-state");   // the desktop bridge may take its time
        t.setDaemon(true);
        t.start();
    }

    private void language() {
        Locale desk = DesktopFormats.locale();
        if (desk == null) return;   // C/POSIX: the device build's language stays
        File f = new File(Environment.getDataSystemDirectory(), "ahl_locale");
        try {
            LocaleList now = ctx.getResources().getConfiguration().getLocales();
            if (now.isEmpty() || !now.get(0).toLanguageTag().equals(desk.toLanguageTag())) {
                Configuration c = new Configuration();
                c.setLocales(new LocaleList(desk));
                ActivityManager.getService().updatePersistentConfigurationWithAttribution(c, ctx.getOpPackageName(), ctx.getAttributionTag());
                D.log("broker: desktop state: language " + now.toLanguageTags() + " -> " + desk.toLanguageTag());
            }
            Files.write(f.toPath(), (desk.toLanguageTag() + "\n").getBytes(StandardCharsets.UTF_8));
        } catch (Exception e) { D.warn("broker: desktop state: language: " + e); }
    }

    private void timeZone() {
        Dbus bus;
        try { bus = Dbus.system(); } catch (Dbus.Error e) { D.warn("broker: desktop state: no system bus, no time zone of the desktop: " + e.getMessage()); return; }
        // subscribed before the first read: a change in between is not lost
        bus.subscribe(TIMEDATE, TIMEDATE_PATH, Dbus.PROPS, "PropertiesChanged", (p, i, m, a) -> {
            if (!TIMEDATE.equals(a[0])) return;
            Object z = ((java.util.Map<?, ?>) a[1]).get("Timezone");
            if (z instanceof String) zone((String) z);
            else if (a.length > 2 && a[2] instanceof Object[] && java.util.Arrays.asList((Object[]) a[2]).contains("Timezone")) readZone(bus);
        });
        readZone(bus);
    }

    private void readZone(Dbus bus) {
        try { zone((String) bus.get(TIMEDATE, TIMEDATE_PATH, TIMEDATE, "Timezone")); }
        catch (Dbus.Error | RuntimeException e) { D.warn("broker: desktop state: no time zone from timedated: " + e.getMessage()); }
    }

    /** Through AlarmManager.setTimeZone (SET_TIME_ZONE), which sets the device's zone as TimeZoneDetectorService does
     *  (AlarmManagerService.setTimeZoneImpl, confidence high). TimeManager checks its caller's permission as an IPC's
     *  (enforceCallingPermission), which a call of the system server's own process is not, and R8 left
     *  TimeZoneDetectorInternal.setManualTimeZoneForDpm out of the device build's services.jar (NoSuchMethodError, measured). */
    private synchronized void zone(String id) {
        if (id == null || id.isEmpty()) return;
        String now = SystemProperties.get("persist.sys.timezone");
        if (id.equals(now)) return;
        try {
            ctx.getSystemService(AlarmManager.class).setTimeZone(id);
            D.log("broker: desktop state: time zone " + now + " -> " + id);
        } catch (RuntimeException e) { D.warn("broker: desktop state: time zone " + id + ": " + e); }
    }

    private static final File LAST = new File(Environment.getDataSystemDirectory(), "ahl_desktop_display");

    /** the desktop's last value of KEY this world took (dark: 1 or 0; scale: 1/120), null: none */
    static synchronized String last(String key) {
        try {
            for (String l : Files.readAllLines(LAST.toPath())) if (l.startsWith(key + "=")) return l.substring(key.length() + 1);
        } catch (java.io.IOException e) { /* none yet */ }
        return null;
    }

    /** the desktop's value of KEY is taken: kept for the next start */
    static synchronized void taken(String key, String value) {
        java.util.Map<String, String> m = new java.util.TreeMap<>();
        try { for (String l : Files.readAllLines(LAST.toPath())) { int i = l.indexOf('='); if (i > 0) m.put(l.substring(0, i), l.substring(i + 1)); } }
        catch (java.io.IOException e) { /* none yet */ }
        m.put(key, value);
        StringBuilder b = new StringBuilder();
        for (java.util.Map.Entry<String, String> e : m.entrySet()) b.append(e.getKey()).append('=').append(e.getValue()).append('\n');
        try { Files.write(LAST.toPath(), b.toString().getBytes(StandardCharsets.UTF_8)); }
        catch (java.io.IOException e) { D.warn("broker: desktop state: " + LAST + ": " + e); }
    }

    /** AHL Settings' page Display: the desktop's last values (dark "1"/"0", scale in 1/120; empty: none yet) */
    static android.os.Bundle display() {
        android.os.Bundle r = new android.os.Bundle();
        String d = last("dark"), s = last("scale");
        r.putString("dark", d == null ? "" : d);
        r.putString("scale", s == null ? "" : s);
        return r;
    }

    private void darkTheme() {
        Dbus bus;
        try { bus = Dbus.session(); } catch (Dbus.Error e) { D.warn("broker: desktop state: no session bus, no dark theme of the desktop: " + e.getMessage()); return; }
        bus.subscribe(Portal.NAME, Portal.PATH, DesktopLook.SETTINGS, "SettingChanged", (p, i, m, a) -> {
            if (APPEARANCE.equals(a[0]) && "color-scheme".equals(a[1])) night(a[2]);
        });
        try { night(bus.call(Portal.NAME, Portal.PATH, DesktopLook.SETTINGS, "ReadOne", "ss", APPEARANCE, "color-scheme")[0]); }
        catch (Dbus.Error | RuntimeException e) { D.warn("broker: desktop state: no color scheme from the Settings portal: " + e.getMessage()); }
    }

    private synchronized void night(Object scheme) {
        if (scheme instanceof Dbus.Var) scheme = ((Dbus.Var) scheme).value;
        if (!(scheme instanceof Number)) return;
        int mode = ((Number) scheme).intValue() == 1 ? UiModeManager.MODE_NIGHT_YES : UiModeManager.MODE_NIGHT_NO;   // 0 no preference, 2 light
        String desk = mode == UiModeManager.MODE_NIGHT_YES ? "1" : "0";
        if (desk.equals(last("dark"))) {   // the desktop did not change: what the user set in Android's Settings stays
            D.log("broker: desktop state: the desktop's dark theme (" + desk + ") is the last one taken: the theme stays");
            return;
        }
        UiModeManager ui = ctx.getSystemService(UiModeManager.class);
        if (ui.getNightMode() != mode) {
            ui.setNightMode(mode);
            D.log("broker: desktop state: dark theme " + (mode == UiModeManager.MODE_NIGHT_YES));
        }
        taken("dark", desk);
    }
}

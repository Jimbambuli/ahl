package ahl;

import android.app.ActivityManager;
import android.app.UiModeManager;
import android.app.timezonedetector.ManualTimeZoneSuggestion;
import android.content.Context;
import android.content.res.Configuration;
import android.os.Environment;
import android.os.LocaleList;
import android.os.SystemProperties;
import com.android.server.LocalServices;
import com.android.server.timezonedetector.TimeZoneDetectorInternal;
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
 *     the manual time zone of TimeZoneDetectorService (as Settings' time zone picker sets it through TimeManager): it sets
 *     persist.sys.timezone through AlarmManagerService, which sends ACTION_TIMEZONE_CHANGED and every process takes the new
 *     zone. The device world has no automatic time zone detection (no telephony, no geolocation provider), so the manual
 *     zone is the device's. The world starts in the desktop's zone already (device-world.sh).</li>
 * <li>Dark theme: the Settings portal's org.freedesktop.appearance color-scheme (1: dark), at the start and on each change,
 *     as UiModeManager.setNightMode (as Settings' dark theme switch): UiModeManagerService changes the configuration, apps
 *     get CONFIGURATION_CHANGED and their configuration's night mode.</li>
 * <li>Language: the desktop's (DesktopEntries.desktopLocale, the rule of device-world.sh). The desktop changes its language
 *     for a new session; a world started in the language of its last run (/data/system/ahl_locale, device-world.sh) changes
 *     it to the desktop's as Settings' language picker does (updatePersistentConfiguration): ActivityManagerService sends
 *     ACTION_LOCALE_CHANGED.</li>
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
        Locale desk = DesktopEntries.desktopLocale();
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
        } catch (Exception e) { D.log("broker: desktop state: language: " + e); }
    }

    private void timeZone() {
        Dbus bus;
        try { bus = Dbus.system(); } catch (Dbus.Error e) { D.log("broker: desktop state: no system bus, no time zone of the desktop: " + e.getMessage()); return; }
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
        catch (Dbus.Error | RuntimeException e) { D.log("broker: desktop state: no time zone from timedated: " + e.getMessage()); }
    }

    /** As the manual zone of TimeZoneDetectorService through its internal interface: TimeManager checks its caller's
     *  permission as an IPC's (Context.enforceCallingPermission), which a call of the system server's own process is not.
     *  The machine's zone is its administrator's (timedated, polkit), as a device policy's (setManualTimeZoneForDpm). */
    private synchronized void zone(String id) {
        if (id == null || id.isEmpty()) return;
        String now = SystemProperties.get("persist.sys.timezone");
        if (id.equals(now)) return;
        boolean ok = LocalServices.getService(TimeZoneDetectorInternal.class).setManualTimeZoneForDpm(new ManualTimeZoneSuggestion(id));
        D.log("broker: desktop state: time zone " + now + " -> " + id + (ok ? "" : ": refused by TimeZoneDetectorService"));
    }

    private void darkTheme() {
        Dbus bus;
        try { bus = Dbus.session(); } catch (Dbus.Error e) { D.log("broker: desktop state: no session bus, no dark theme of the desktop: " + e.getMessage()); return; }
        bus.subscribe(Portal.NAME, Portal.PATH, DesktopLook.SETTINGS, "SettingChanged", (p, i, m, a) -> {
            if (APPEARANCE.equals(a[0]) && "color-scheme".equals(a[1])) night(a[2]);
        });
        try { night(bus.call(Portal.NAME, Portal.PATH, DesktopLook.SETTINGS, "ReadOne", "ss", APPEARANCE, "color-scheme")[0]); }
        catch (Dbus.Error | RuntimeException e) { D.log("broker: desktop state: no color scheme from the Settings portal: " + e.getMessage()); }
    }

    private synchronized void night(Object scheme) {
        if (scheme instanceof Dbus.Var) scheme = ((Dbus.Var) scheme).value;
        if (!(scheme instanceof Number)) return;
        int mode = ((Number) scheme).intValue() == 1 ? UiModeManager.MODE_NIGHT_YES : UiModeManager.MODE_NIGHT_NO;   // 0 no preference, 2 light
        UiModeManager ui = ctx.getSystemService(UiModeManager.class);
        if (ui.getNightMode() == mode) return;
        ui.setNightMode(mode);
        D.log("broker: desktop state: dark theme " + (mode == UiModeManager.MODE_NIGHT_YES));
    }
}

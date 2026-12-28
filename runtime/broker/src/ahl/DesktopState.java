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

/** The desktop's settings that a device's user sets in Android's Settings: the broker sets them through the same AOSP interfaces as the Settings app, so the system services do and send what they do on a device. */
final class DesktopState {
    static final String TIMEDATE = "org.freedesktop.timedate1", TIMEDATE_PATH = "/org/freedesktop/timedate1",
            APPEARANCE = "org.freedesktop.appearance";
    private final Context ctx;

    private DesktopState(Context ctx) { this.ctx = ctx; }

    static void start(Context ctx) {
        DesktopState s = new DesktopState(ctx);
        s.language();
        Thread t = new Thread(() -> { s.timeZone(); s.darkTheme(); }, "desktop-state");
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

    /** Through AlarmManager.setTimeZone, which sets the zone as TimeZoneDetectorService does (confidence high); TimeManager checks its caller's permission as an IPC's, which a direct call would fail. */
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

    static synchronized String last(String key) {
        try {
            String s = Stored.read(LAST);
            if (s != null) for (String l : s.split("\n")) if (l.startsWith(key + "=")) return l.substring(key.length() + 1);
        } catch (java.io.IOException e) { D.warn("broker: desktop state: " + LAST + ": " + e); }
        return null;
    }

    static synchronized void taken(String key, String value) {
        java.util.Map<String, String> m = new java.util.TreeMap<>();
        try {
            String s = Stored.read(LAST);
            if (s != null) for (String l : s.split("\n")) { int i = l.indexOf('='); if (i > 0) m.put(l.substring(0, i), l.substring(i + 1)); }
        } catch (java.io.IOException e) { D.warn("broker: desktop state: " + LAST + " not written: " + e); return; }
        m.put(key, value);
        StringBuilder b = new StringBuilder();
        for (java.util.Map.Entry<String, String> e : m.entrySet()) b.append(e.getKey()).append('=').append(e.getValue()).append('\n');
        try { Stored.write(LAST, b.toString()); }
        catch (java.io.IOException e) { D.warn("broker: desktop state: " + LAST + ": " + e); }
    }

    static android.os.Bundle display() {
        android.os.Bundle r = new android.os.Bundle();
        String d = last("dark"), s = last("scale"), n = last("density");
        r.putString("dark", d == null ? "" : d);
        r.putString("scale", s == null ? "" : s);
        r.putString("density", n == null ? "" : n);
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
        int mode = ((Number) scheme).intValue() == 1 ? UiModeManager.MODE_NIGHT_YES : UiModeManager.MODE_NIGHT_NO;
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

package ahl;

import android.content.ContentResolver;
import android.content.Context;
import android.content.pm.UserInfo;
import android.content.res.Resources;
import android.os.Environment;
import android.os.SystemProperties;
import android.os.UserManager;
import android.provider.Settings;
import java.io.File;

/** The product's upgrade steps of Android's settings: a world set up with an earlier version keeps its settings, and SettingsProvider applies a changed overlay default only to a new setting, so changed defaults are written here if the old one is still set. */
final class SettingsUpgrade {
    static final String PROVIDER = "com.android.providers.settings";
    static final int VERSION = 3;

    static void run(Context ctx) throws Throwable {
        Resources res = ctx.getPackageManager().getResourcesForApplication(PROVIDER);
        for (UserInfo u : ctx.getSystemService(UserManager.class).getAliveUsers()) upgrade(ctx.getContentResolver(), res, u.id);
    }

    private static void upgrade(ContentResolver cr, Resources res, int user) throws Throwable {
        File f = new File(Environment.getUserSystemDirectory(user), "ahl_settings_version");
        String s = Stored.read(f);
        int version = 0;
        if (s != null) try { version = Integer.parseInt(s.trim()); }
        catch (NumberFormatException e) { D.warn("broker: " + f + ": no version: every step again"); }   // each only changes a setting that still has the old default
        if (version >= VERSION) return;
        if (version < 1) {
            // 1: the product's screen-off timeout (the desktop decides when the user is away, ahl.DesktopIdle) instead of AOSP's default before it
            update(cr, res, user, Settings.System.SCREEN_OFF_TIMEOUT, "60000", "def_screen_off_timeout");
        }
        if (version < 2) {
            // 2: the product's media volume (ro.config.media_vol_default) instead of AOSP's earlier default of 5 of 15; also for a new world, as SettingsProvider writes volume_music when it makes its database
            String now = Integer.toString(SystemProperties.getInt("ro.config.media_vol_default", 5));
            for (String name : new String[] { Settings.System.VOLUME_MUSIC, Settings.System.VOLUME_MUSIC + "_speaker" }) {
                update(cr, user, name, "5", now, "ro.config.media_vol_default");
            }
        }
        if (version < 3) {
            // 3: the list of certificate logs (Certificate Transparency) is downloaded, as AOSP has it; earlier versions had it off, for Android read only a format Google no longer updated
            SystemServices.call("android.provider.DeviceConfig", "deleteProperty", new Class<?>[] {String.class, String.class}, "network_security", "CertificateTransparencyLogList__service_enabled");
        }
        Stored.write(f, VERSION + "\n");
        D.log("broker: settings of user " + user + " upgraded from version " + version + " to " + VERSION);
    }

    private static void update(ContentResolver cr, Resources res, int user, String name, String old, String def) {
        update(cr, user, name, old, Integer.toString(res.getInteger(res.getIdentifier(def, "integer", PROVIDER))), def);
    }

    private static void update(ContentResolver cr, int user, String name, String old, String now, String source) {
        String value = Settings.System.getStringForUser(cr, name, user);
        if (!old.equals(value)) { D.log("broker: settings of user " + user + ": " + name + "=" + value + " stays"); return; }
        Settings.System.putStringForUser(cr, name, now, user);
        D.log("broker: settings of user " + user + ": " + name + " " + old + " -> " + now + " (" + source + ")");
    }
}

package ahl;

import android.content.ContentResolver;
import android.content.Context;
import android.content.theming.ThemeStyle;
import android.graphics.Color;
import android.os.Handler;
import android.os.HandlerThread;
import android.provider.Settings;
import com.google.ux.material.libmonet.hct.Hct;
import org.json.JSONException;
import org.json.JSONObject;

/** Android's colors (Material You) from the desktop's accent color: it goes into the setting the theme picker writes, whose overlays ThemeManagerService makes. */
final class DesktopTheme {
    private static final String SETTING = Settings.Secure.THEME_CUSTOMIZATION_OVERLAY_PACKAGES,
            PALETTE = "android.theme.customization.system_palette", ACCENT = "android.theme.customization.accent_color",
            SOURCE = "android.theme.customization.color_source", STYLE = "android.theme.customization.theme_style";
    private static final long PICKED_MS = 400;

    /** Before user 0 starts, for whom ThemeManagerService reads the setting: the first app starts in these colors. Those of the last accent where the desktop did not tell it yet (DesktopLook), the new ones once it does */
    static void start(Context ctx) {
        ContentResolver settings = ctx.getContentResolver();
        HandlerThread t = new HandlerThread("desktop-theme");
        t.start();
        Handler handler = new Handler(t.getLooper());
        Runnable read = () -> readAccent(settings);
        readAccent(settings);
        // once after the last of quick changes: each new palette restarts the open activities (a color picker being dragged)
        DesktopLook.listen(() -> { handler.removeCallbacks(read); handler.postDelayed(read, PICKED_MS); }, 0);
    }

    /** The desktop's accent as the theme picker's preset color; only a changed one, so that what was set in Android stays */
    private static void readAccent(ContentResolver settings) {
        if (DesktopLook.textSize() < 0) { D.log("desktop theme: the Settings portal did not answer yet: the last accent color stays"); return; }
        Object v = DesktopLook.appearance("accent-color");
        Integer c = v instanceof Object[] ? DesktopLook.accent((Object[]) v) : null;
        String now = c == null ? "" : String.format("%06X", c & 0xffffff), last = DesktopState.last("accent");
        if (now.equals(last == null ? "" : last)) return;
        try {
            Settings.Secure.putString(settings, SETTING, now.isEmpty() ? null : preset(now));
            DesktopState.taken("accent", now);
            D.log("desktop theme: the desktop's accent color " + (now.isEmpty() ? "none: Android's own colors" : "#" + now));
        } catch (JSONException e) { D.warn("desktop theme: " + e); }
    }

    private static String preset(String rgb) throws JSONException {
        // monet takes a gray (chroma below 5) for Google's blue: a gray accent is Android's monochromatic style
        boolean gray = Hct.fromInt(Color.parseColor("#" + rgb)).getChroma() < 5;
        return new JSONObject().put(PALETTE, rgb).put(ACCENT, rgb).put(SOURCE, "preset")
                .put(STYLE, ThemeStyle.toString(gray ? ThemeStyle.MONOCHROMATIC : ThemeStyle.TONAL_SPOT)).toString();
    }
}

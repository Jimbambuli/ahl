package ahl;

import android.app.UiModeManager;
import android.content.BroadcastReceiver;
import android.content.ContentResolver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.om.FabricatedOverlay;
import android.content.om.OverlayIdentifier;
import android.content.om.OverlayInfo;
import android.content.om.OverlayManager;
import android.content.om.OverlayManagerTransaction;
import android.content.pm.UserInfo;
import android.content.theming.ThemeStyle;
import android.database.ContentObserver;
import android.graphics.Color;
import android.os.Build;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.UserHandle;
import android.os.UserManager;
import android.provider.Settings;
import android.util.Pair;
import android.util.TypedValue;
import com.android.systemui.monet.ColorScheme;
import com.android.systemui.monet.DynamicColors;
import com.google.ux.material.libmonet.dynamiccolor.DynamicColor;
import com.google.ux.material.libmonet.hct.Hct;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import org.json.JSONException;
import org.json.JSONObject;

/**
 * Android's colors (Material You) from the desktop's accent color. The accent goes into the setting the theme picker writes; what SystemUI's
 * ThemeOverlayController does with that setting is done here with AOSP's own color library (monet): the same three overlays.
 * AOSP's ThemeManagerService (flag enable_theme_service) only tells listeners of the setting, it makes no overlays.
 */
final class DesktopTheme {
    private static final String SETTING = Settings.Secure.THEME_CUSTOMIZATION_OVERLAY_PACKAGES,
            PALETTE = "android.theme.customization.system_palette", ACCENT = "android.theme.customization.accent_color",
            SOURCE = "android.theme.customization.color_source", STYLE = "android.theme.customization.theme_style";
    // on a device com.android.systemui; OverlayManagerService drops overlays whose owner is not installed
    private static final String OWNER = "android";
    private static final String[] OVERLAYS = {"accent", "neutral", "dynamic"};
    // SystemUI's styles for the whole system (fetchThemeStyleFromSetting)
    private static final List<Integer> STYLES = List.of(ThemeStyle.EXPRESSIVE, ThemeStyle.SPRITZ, ThemeStyle.TONAL_SPOT, ThemeStyle.FRUIT_SALAD,
            ThemeStyle.RAINBOW, ThemeStyle.VIBRANT, ThemeStyle.MONOCHROMATIC);
    private static final long PICKED_MS = 400, SETTING_MS = 100, START_MS = 1500;

    private final Context ctx;
    private final ContentResolver settings;
    private final Handler handler;
    private final Runnable accent = this::readAccent, apply = () -> apply(false);
    private Dbus bus;

    private DesktopTheme(Context ctx, Handler handler) { this.ctx = ctx; this.settings = ctx.getContentResolver(); this.handler = handler; }

    /** Before the boot completes, so that the first app starts in its colors; a desktop that does not answer holds the start for START_MS at most */
    static void start(Context ctx) throws InterruptedException {
        HandlerThread t = new HandlerThread("desktop-theme");
        t.start();
        DesktopTheme d = new DesktopTheme(ctx, new Handler(t.getLooper()));
        CountDownLatch done = new CountDownLatch(1);
        d.handler.post(() -> {
            try { d.listen(); d.readAccent(); d.apply(false); }
            finally { done.countDown(); }
        });
        if (!done.await(START_MS, TimeUnit.MILLISECONDS)) D.warn("desktop theme: not ready after " + START_MS + " ms, the start goes on");
    }

    private void listen() {
        settings.registerContentObserver(Settings.Secure.getUriFor(SETTING), false, new ContentObserver(handler) {
            @Override public void onChange(boolean self) { soon(apply, SETTING_MS); }
        }, UserHandle.USER_SYSTEM);
        ctx.getSystemService(UiModeManager.class).addContrastChangeListener(handler::post, c -> soon(apply, SETTING_MS));
        ctx.registerReceiver(new BroadcastReceiver() {
            @Override public void onReceive(Context c, Intent i) { apply(true); }
        }, new IntentFilter(Intent.ACTION_PROFILE_ADDED), null, handler);
        try {
            bus = Dbus.session();
            bus.subscribe(Portal.NAME, Portal.PATH, DesktopLook.SETTINGS, "SettingChanged", (p, i, m, a) -> {
                if (DesktopLook.APPEARANCE.equals(a[0]) && "accent-color".equals(a[1])) soon(accent, PICKED_MS);
            });
        } catch (Dbus.Error e) { D.warn("desktop theme: no session bus, no accent color of the desktop: " + e.getMessage()); }
    }

    /** Once after the last of quick changes: each new palette restarts the open activities (a color picker being dragged) */
    private void soon(Runnable r, long ms) { handler.removeCallbacks(r); handler.postDelayed(r, ms); }

    /** The desktop's accent as the theme picker's preset color; only a changed one, so that what was set in Android stays */
    private void readAccent() {
        if (bus == null) return;
        String now;
        try {
            Map<?, ?> all = (Map<?, ?>) bus.call(Portal.NAME, Portal.PATH, DesktopLook.SETTINGS, "ReadAll", "as", List.of(DesktopLook.APPEARANCE))[0];
            Object v = all.get(DesktopLook.APPEARANCE) instanceof Map ? ((Map<?, ?>) all.get(DesktopLook.APPEARANCE)).get("accent-color") : null;
            if (v instanceof Dbus.Var) v = ((Dbus.Var) v).value;
            Integer c = v instanceof Object[] ? DesktopLook.accent((Object[]) v) : null;
            now = c == null ? "" : String.format("%06X", c & 0xffffff);
        } catch (Dbus.Error | RuntimeException e) { D.warn("desktop theme: no accent color from the Settings portal: " + e.getMessage()); return; }
        String last = DesktopState.last("accent");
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

    /** ThemeOverlayController.updateThemeOverlays for a preset color; without one the overlays go and Android has its own colors */
    private void apply(boolean force) {
        Integer seed = null;
        int style = ThemeStyle.TONAL_SPOT;
        String json = Settings.Secure.getString(settings, SETTING);
        if (json != null && !json.isEmpty()) try {
            JSONObject o = new JSONObject(json);
            String c = o.optString(PALETTE);
            if (!c.isEmpty()) seed = Color.parseColor(c.startsWith("#") ? c : "#" + c);
            style = ThemeStyle.valueOf(o.getString(STYLE));
            if (!STYLES.contains(style)) style = ThemeStyle.TONAL_SPOT;
        } catch (JSONException | IllegalArgumentException e) { D.warn("desktop theme: the setting " + json + ": " + e.getMessage()); }
        float contrast = ctx.getSystemService(UiModeManager.class).getContrast();
        // the overlays outlive the world: made again only for another color, style, contrast or Android build
        String key = seed == null ? "" : String.format("%08x %s %s %d", seed, ThemeStyle.toString(style), contrast, Build.TIME), last = DesktopState.last("theme");
        OverlayManager om = ctx.getSystemService(OverlayManager.class);
        if (!force && key.equals(last == null ? "" : last) && (seed == null || applied(om))) return;
        long t = System.nanoTime();
        try {
            OverlayManagerTransaction.Builder b = new OverlayManagerTransaction.Builder();
            if (seed == null) for (String n : OVERLAYS) b.unregisterFabricatedOverlay(new OverlayIdentifier(OWNER, n));
            else for (FabricatedOverlay o : overlays(seed, style, contrast)) {
                b.registerFabricatedOverlay(o);
                for (UserInfo u : ctx.getSystemService(UserManager.class).getEnabledProfiles(UserHandle.USER_SYSTEM)) b.setEnabled(o.getIdentifier(), true, u.id);
            }
            om.commit(b.build());
            DesktopState.taken("theme", key);
            D.log("desktop theme: " + (seed == null ? "no overlays" : "overlays of " + key) + " in " + (System.nanoTime() - t) / 1000000 + " ms");
        } catch (RuntimeException e) { D.warn("desktop theme: " + key + ": " + android.util.Log.getStackTraceString(e)); }
    }

    private static boolean applied(OverlayManager om) {
        for (String n : OVERLAYS) {
            OverlayInfo i = om.getOverlayInfo(new OverlayIdentifier(OWNER, n), UserHandle.SYSTEM);
            if (i == null || !i.isEnabled()) return false;
        }
        return true;
    }

    /** ThemeOverlayController.createOverlays */
    private static FabricatedOverlay[] overlays(int seed, int style, float contrast) {
        ColorScheme light = new ColorScheme(seed, false, style, contrast), dark = new ColorScheme(seed, true, style, contrast);
        FabricatedOverlay[] o = new FabricatedOverlay[OVERLAYS.length];
        for (int i = 0; i < o.length; i++) o[i] = new FabricatedOverlay.Builder(OWNER, OVERLAYS[i], "android").build();
        assign(o[0], DynamicColors.getAllAccentPalette(), false, light, dark);
        assign(o[1], DynamicColors.getAllNeutralPalette(), false, light, dark);
        assign(o[2], DynamicColors.getAllDynamicColorsMapped(), false, light, dark);
        assign(o[2], DynamicColors.getFixedColorsMapped(), true, light, dark);
        assign(o[2], DynamicColors.getCustomColorsMapped(), false, light, dark);
        return o;
    }

    private static void assign(FabricatedOverlay o, List<Pair<String, DynamicColor>> colors, boolean fixed, ColorScheme light, ColorScheme dark) {
        for (Pair<String, DynamicColor> p : colors) {
            String name = "android:color/system_" + p.first;
            int l = p.second.getArgb(light.getMaterialScheme());
            if (fixed) { o.setResourceValue(name, TypedValue.TYPE_INT_COLOR_ARGB8, l, null); continue; }
            o.setResourceValue(name + "_light", TypedValue.TYPE_INT_COLOR_ARGB8, l, null);
            o.setResourceValue(name + "_dark", TypedValue.TYPE_INT_COLOR_ARGB8, p.second.getArgb(dark.getMaterialScheme()), null);
        }
    }
}

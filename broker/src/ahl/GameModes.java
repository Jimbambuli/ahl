package ahl;

import android.app.GameManager;
import android.os.Bundle;
import android.view.Display;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.ConcurrentHashMap;

/**
 * A game's mode as AHL Settings' page Performance sets it (AppConfig "game"): mode and resolution are GameManagerService's, which tells the game. The frame rate limit
 * is a whole part of the desktop's rate (AppConfig "fps": every n-th frame), worked out for the rate there is now: GameManagerService keeps whole numbers of frames,
 * and SurfaceFlinger passes over a limit that does not divide the rate exactly (30 of 59.95 Hz).
 * Any app may draw as fast as it can (AppConfig "vsync"): the display then has several vsyncs in one of the desktop (the composer's "rate"), and the desktop's
 * rate is the limit of every other app.
 */
final class GameModes {
    private static final int LEAST = 30, CUSTOM = 4;   // FPS; GameManager.GAME_MODE_CUSTOM
    private static final java.util.Map<String, Integer> SHOWN = new ConcurrentHashMap<>();   // the apps that had a window: their uid
    private static final java.util.Map<Integer, Float> LIMITS = new java.util.HashMap<>();   // by uid, as SurfaceFlinger has them
    private static volatile float rate;   // the desktop's, 0: not told yet
    private static volatile int times = 1;   // the display's vsyncs in one of the desktop

    private static float rate(android.content.Context ctx) {
        return rate > 0 ? rate : ctx.getSystemService(android.hardware.display.DisplayManager.class).getDisplay(Display.DEFAULT_DISPLAY).getMode().getRefreshRate();
    }

    /** The composer's "rate PERIOD TIMES" */
    static void rate(android.content.Context ctx, long period, int n) {
        rate = 1e9f / period;
        times = n;
        limits(ctx);
    }

    /** Its frames are not held to the desktop's: the user's choice, where no limit is chosen too. */
    static boolean fast(String pkg) { return "fast".equals(AppConfig.get(pkg, "vsync")) && AppConfig.get(pkg, "fps") == null; }

    /** With GameManagerService: at a user's start and an app's update it goes back to the standard mode where the game itself names no other; the user's choice (AppConfig "gamemode") stands. */
    static void started(android.content.Context ctx) {
        service().addGameModeListener(new android.app.IGameModeListener.Stub() {
            @Override public void onGameModeChanged(String pkg, int from, int to, int user) {
                String chosen = AppConfig.get(pkg, "gamemode");
                if (chosen != null && to != Integer.parseInt(chosen)) service().setGameMode(pkg, Integer.parseInt(chosen), user);
                Integer uid = SHOWN.get(pkg);
                if (uid != null) limit(ctx, pkg, uid);
            }
        });
    }

    /** Every n-th frame, n lowered until LEAST frames a second are left. */
    static int fitting(int n, float hz) {
        while (n > 1 && Math.round(hz / n) < LEAST) n--;
        return Math.max(1, n);
    }

    private static com.android.server.app.GameManagerService service() {
        return (com.android.server.app.GameManagerService) android.os.ServiceManager.getService("game");   // (this process')
    }

    private static int uid(android.content.Context ctx, String pkg) {   // -1: no game, GameManagerService answers for none else
        try {
            android.content.pm.ApplicationInfo a = ctx.getPackageManager().getApplicationInfo(pkg, 0);
            return a.category == android.content.pm.ApplicationInfo.CATEGORY_GAME ? a.uid : -1;
        } catch (android.content.pm.PackageManager.NameNotFoundException e) { return -1; }
    }

    private static int every(String pkg, int mode, float hz) {
        if (mode == GameManager.GAME_MODE_BATTERY) return fitting(2, hz);
        String n = mode == CUSTOM ? AppConfig.get(pkg, "fps") : null;
        return n == null ? 1 : fitting(Integer.parseInt(n), hz);
    }

    /** AppConfig "game": x null: only told; else "mode", and for the user's own "every" and "scale". */
    static Bundle call(android.content.Context ctx, String pkg, Bundle x) {
        Bundle r = new Bundle();
        int uid = uid(ctx, pkg);
        if (uid < 0) return r;
        com.android.server.app.GameManagerService games = service();
        if (x != null) {
            int mode = x.getInt("mode"), n = x.getInt("every", 1);
            float scale = x.getFloat("scale", 1);
            if (mode < GameManager.GAME_MODE_STANDARD || mode > CUSTOM || n < 1 || n > 99 || !(scale >= 0.1f && scale <= 1)) throw new IllegalArgumentException("game: " + mode + " " + n + " " + scale);
            if (mode == CUSTOM) {
                AppConfig.put(pkg, "fps", n == 1 ? null : String.valueOf(n));
                games.updateCustomGameModeConfiguration(pkg, new android.app.GameModeConfiguration.Builder().setScalingFactor(scale).build(), 0);
            }
            AppConfig.put(pkg, "gamemode", mode == GameManager.GAME_MODE_STANDARD ? null : String.valueOf(mode));
            games.setGameMode(pkg, mode, 0);
            limit(ctx, pkg, uid);
        }
        float hz = rate(ctx);
        int mode = games.getGameMode(pkg, 0);
        android.app.GameModeInfo i = games.getGameModeInfo(pkg, 0);
        android.app.GameModeConfiguration own = mode == CUSTOM && i != null ? i.getGameModeConfiguration(CUSTOM) : null;
        List<Integer> parts = new ArrayList<>();
        for (int n = 1; n == 1 || Math.round(hz / n) >= LEAST; n++) parts.add(n);
        r.putInt("mode", mode);
        r.putInt("every", every(pkg, mode, hz));
        r.putFloat("scale", own == null || own.getScalingFactor() <= 0 ? 1 : own.getScalingFactor());
        r.putFloat("rate", hz);
        r.putIntArray("parts", parts.stream().mapToInt(n -> n).toArray());
        return r;
    }

    /** The app shows a window: its limit for the rate now (GameManagerService clears its own at times). */
    static void shown(android.content.Context ctx, String pkg) {
        try { SHOWN.put(pkg, ctx.getPackageManager().getApplicationInfo(pkg, 0).uid); }
        catch (android.content.pm.PackageManager.NameNotFoundException e) { return; }
        limit(ctx, pkg, SHOWN.get(pkg));
    }

    /** Every app's limit anew: another rate, or another choice of the user's */
    static void limits(android.content.Context ctx) {
        SHOWN.forEach((p, u) -> limit(ctx, p, u));
    }

    private static synchronized void limit(android.content.Context ctx, String pkg, int uid) {
        float hz = rate(ctx);
        int n = uid(ctx, pkg) < 0 ? 1 : every(pkg, service().getGameMode(pkg, 0), hz);
        float fps = n > 1 || times > 1 && !fast(pkg) ? hz / n : 0;
        if (fps == 0 && !LIMITS.containsKey(uid)) return;
        try {
            // GameManagerService's own way to SurfaceFlinger; its callers there round to whole frames
            java.lang.reflect.Method m = com.android.server.app.GameManagerService.class.getDeclaredMethod("nativeSetGameModeFrameRateOverride", int.class, float.class);
            m.setAccessible(true);
            m.invoke(null, uid, fps);
        } catch (ReflectiveOperationException e) { D.warn("game modes: no limit for " + pkg + ": " + e); return; }
        if (fps == 0) LIMITS.remove(uid); else LIMITS.put(uid, fps);
        D.log("game modes: " + pkg + ": " + (fps == 0 ? "no limit" : fps + " FPS") + " of " + hz + " Hz" + (times > 1 ? " x " + times : ""));
    }
}

package ahl;

/** The start's progress for ahl's splash screen (native/splash.c): lines into AHL_RUN/splash while ahl shows one; the world's steps (SystemServices), then those of the app ahl starts. */
final class Splash {
    private static final java.io.File FILE = new java.io.File(System.getenv("AHL_RUN"), "splash");
    private static final String APP = System.getenv("AHL_START");
    /** the app's steps: its task, its sandbox, its process; its first window ends the splash ("done") */
    static final int APP_STEPS = 3;
    private static boolean appTold;

    static synchronized void tell(String line) {
        if (!FILE.exists()) return;
        try (java.io.FileWriter w = new java.io.FileWriter(FILE, true)) { w.write(line + "\n"); }
        catch (java.io.IOException e) { D.log("broker: splash: " + e); }
    }

    static synchronized void appStep(String pkg, int i, String name) {
        if (APP == null || !APP.equals(pkg) || !FILE.exists()) return;
        if (!appTold) {
            appTold = true;
            CharSequence label = pkg;
            try {
                android.content.pm.PackageManager pm = SystemServices.ctx.getPackageManager();
                label = pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0));
            } catch (Exception e) { D.log("broker: splash: the label of " + pkg + ": " + e); }
            tell("app " + label.toString().replace('\n', ' '));
        }
        tell("appstep " + i + " " + APP_STEPS + " " + name);
    }
}

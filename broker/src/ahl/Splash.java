package ahl;

/** The start's progress for ahl's splash screen (native/splash.c): lines into AHL_RUN/splash while ahl shows one. The world's
 *  steps (SystemServices: "services I N NAME"), then those of the app it starts ("app LABEL", "appstep I N NAME"). */
final class Splash {
    private static final java.io.File FILE = new java.io.File(System.getenv("AHL_RUN"), "splash");
    /** the app's steps: its activity started, its sandbox, its process; its first window ends the splash ("done") */
    static final int APP_STEPS = 3;
    private static String app;   // the package the splash waits for

    static synchronized void tell(String line) {
        if (!FILE.exists()) return;   // no splash screen (switched off, or not a start by ahl)
        try (java.io.FileWriter w = new java.io.FileWriter(FILE, true)) { w.write(line + "\n"); }
        catch (java.io.IOException e) { D.log("broker: splash: " + e); }
    }

    /** the app pkg (its label) starts */
    static synchronized void app(String pkg, CharSequence label) {
        if (!FILE.exists() || app != null) return;
        app = pkg;
        tell("app " + String.valueOf(label).replace('\n', ' '));
        appStep(pkg, 1, "activity");
    }

    /** step i of the app pkg's start */
    static synchronized void appStep(String pkg, int i, String name) {
        if (pkg.equals(app)) tell("appstep " + i + " " + APP_STEPS + " " + name);
    }
}

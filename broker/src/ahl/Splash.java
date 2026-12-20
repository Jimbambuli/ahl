package ahl;

/** The start's progress for ahl's splash screen (native/splash.c): lines into AHL_RUN/splash while ahl shows one. */
final class Splash {
    private static final java.io.File FILE = new java.io.File(System.getenv("AHL_RUN"), "splash");

    static synchronized void tell(String line) {
        if (!FILE.exists()) return;   // no splash screen (switched off, or not a start by ahl)
        try (java.io.FileWriter w = new java.io.FileWriter(FILE, true)) { w.write(line + "\n"); }
        catch (java.io.IOException e) { D.log("broker: splash: " + e); }
    }
}

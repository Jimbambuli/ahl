package io.github.jimbambuli.ahl.libdir;

/** System.load of a path by a class of the class loader that defines this one (Main: a loader of its own). */
public final class Probe {
    public static String load(String path) {
        try {
            System.load(path);
            return "ok";
        } catch (Throwable t) {
            return "FAIL " + t.getMessage();
        }
    }
}

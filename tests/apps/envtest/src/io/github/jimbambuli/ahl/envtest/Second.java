package io.github.jimbambuli.ahl.envtest;

/** Loaded by a class loader whose library path is the APK: libenv2.so from there. */
public final class Second {
    public static void load() { System.loadLibrary("env2"); }
}

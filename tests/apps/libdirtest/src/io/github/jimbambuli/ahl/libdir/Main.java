package io.github.jimbambuli.ahl.libdir;

import android.content.pm.ApplicationInfo;

/** One line "LIBDIR ..." in the log, then it finishes: whether the app's ApplicationInfo says it extracts its libraries,
 *  the device's ABI list, what its native library directory holds, the build of its library that loads (ABI and version)
 *  and the file its code is mapped from (/proc/self/maps at the address of one of its functions): the directory's file or
 *  the APK. */
public final class Main extends android.app.Activity {
    static native String build();
    static native long address();

    /** The file of the mapping that holds the address, or "none". */
    private static String mappedFrom(long a) throws java.io.IOException {
        try (java.io.BufferedReader r = new java.io.BufferedReader(new java.io.FileReader("/proc/self/maps"))) {
            for (String l; (l = r.readLine()) != null; ) {
                String[] f = l.trim().split("\\s+", 6);
                String[] range = f[0].split("-");
                long lo = Long.parseUnsignedLong(range[0], 16), hi = Long.parseUnsignedLong(range[1], 16);
                if (Long.compareUnsigned(a, lo) >= 0 && Long.compareUnsigned(a, hi) < 0) return f.length > 5 ? f[5] : "anonymous";
            }
        }
        return "none";
    }

    @Override
    protected void onCreate(android.os.Bundle b) {
        super.onCreate(b);
        ApplicationInfo ai = getApplicationInfo();
        String[] files = new java.io.File(ai.nativeLibraryDir).list();
        if (files != null) java.util.Arrays.sort(files);
        String line = "flag " + ((ai.flags & ApplicationInfo.FLAG_EXTRACT_NATIVE_LIBS) != 0 ? "extract" : "keep")
                + " abis " + String.join(",", android.os.Build.SUPPORTED_ABIS) + " dir " + ai.nativeLibraryDir
                + " files " + (files == null || files.length == 0 ? "none" : String.join(",", files));
        try {
            System.loadLibrary("libdir");
            line += " build " + build() + " from " + mappedFrom(address());
        } catch (Throwable t) {
            line += " load FAIL " + t;
        }
        android.util.Log.i("libdir", "LIBDIR " + line);
        finish();
    }
}

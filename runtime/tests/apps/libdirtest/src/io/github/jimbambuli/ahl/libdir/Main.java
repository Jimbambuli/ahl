package io.github.jimbambuli.ahl.libdir;

import android.content.pm.ApplicationInfo;

/** One line "LIBDIR ..." in the log, then it finishes: whether the app's ApplicationInfo says it extracts its libraries,
 *  the device's ABI list, what its native library directory holds, the build of its library that loads (ABI and version)
 *  and the file its code is mapped from (/proc/self/maps at the address of one of its functions): the directory's file or
 *  the APK. */
public final class Main extends android.app.Activity {
    static final String DATA = "io.github.jimbambuli.ahl.libdir.data";
    static final String OTHER = "io.github.jimbambuli.ahl.libdir.other";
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

    /** libprobe.so loaded by absolute paths through a class loader of its own without a library path, as an app's split or
     *  plugin loader (Chrome's split_on_demand): its linker namespace permits only /data (libnativeloader), checked by the
     *  file's real path. From the APK (stored), the native library directory and, when the intent asks (extra DATA), the
     *  app's files directory; "none" where the file is not there or not asked for. */
    private String loadOwn(ApplicationInfo ai, boolean withData) {
        String apk = "none", dir = "none", data = "none", entry = null;
        try (java.util.zip.ZipFile z = new java.util.zip.ZipFile(ai.sourceDir)) {
            for (String abi : android.os.Build.SUPPORTED_ABIS) {
                java.util.zip.ZipEntry e = z.getEntry("lib/" + abi + "/libprobe.so");
                if (e == null) continue;
                entry = e.getName();
                java.lang.reflect.Method m = new dalvik.system.PathClassLoader(ai.sourceDir, Object.class.getClassLoader())
                        .loadClass(Probe.class.getName()).getMethod("load", String.class);
                if (e.getMethod() == java.util.zip.ZipEntry.STORED) apk = (String) m.invoke(null, ai.sourceDir + "!/" + entry);
                java.io.File d = new java.io.File(ai.nativeLibraryDir, "libprobe.so");
                if (d.exists()) dir = (String) m.invoke(null, d.getPath());
                if (withData) {
                    java.io.File f = new java.io.File(getFilesDir(), "libprobe.so");
                    try (java.io.InputStream in = z.getInputStream(e)) { java.nio.file.Files.copy(in, f.toPath(), java.nio.file.StandardCopyOption.REPLACE_EXISTING); }
                    data = (String) m.invoke(null, f.getPath());
                }
                break;
            }
        } catch (Throwable t) {
            return "FAIL " + t;
        }
        return "apk " + apk + " | dir " + dir + " | data " + data;
    }

    /** Another installed package's code, as a dynamite module's user has it (createPackageContext with its code): its APK
     *  in the context's resources (ApkAssets by its path), Probe of its class loader loading its libprobe from its APK (its
     *  namespace: the linker checks the file's real path), and what the app lists of /data/app: the registry and its ~~
     *  directory (not listed, as on a device), the package's directory (listed). */
    private String other(String pkg) {
        String res, lib, app, tilde, dir;
        try {
            android.content.Context o = createPackageContext(pkg, CONTEXT_INCLUDE_CODE | CONTEXT_IGNORE_SECURITY);
            ApplicationInfo ai = o.getApplicationInfo();
            try (android.content.res.XmlResourceParser x = o.getAssets().openXmlResourceParser("AndroidManifest.xml")) { res = "ok"; }
            catch (Throwable t) { res = "FAIL " + t; }
            try {
                String abi = android.os.Build.SUPPORTED_ABIS[0];
                lib = (String) o.getClassLoader().loadClass(Probe.class.getName()).getMethod("load", String.class)
                        .invoke(null, ai.sourceDir + "!/lib/" + abi + "/libprobe.so");
            } catch (Throwable t) { lib = "FAIL " + t; }
            java.io.File d = new java.io.File(ai.sourceDir).getParentFile();
            app = new java.io.File("/data/app").list() == null ? "none" : "listed";
            tilde = d.getParentFile().list() == null ? "none" : "listed";
            dir = d.list() == null ? "none" : "listed";
        } catch (Throwable t) {
            return "FAIL " + t;
        }
        return "res " + res + " | lib " + lib + " | list app " + app + " | list tilde " + tilde + " | list pkg " + dir;
    }

    /** What its data directories are by the device's paths: "dir" a directory (natively a mount, in a Flatpak one in the
     *  sandbox' /data), "link" a symbolic link */
    private String dataDirs() {
        StringBuilder b = new StringBuilder();
        for (String p : new String[] {"/data/data/" + getPackageName(), "/data/user/0/" + getPackageName(), "/data/user_de/0/" + getPackageName()}) {
            String t;
            try { t = android.system.OsConstants.S_ISLNK(android.system.Os.lstat(p).st_mode) ? "link" : android.system.OsConstants.S_ISDIR(android.system.Os.lstat(p).st_mode) ? "dir" : "other"; }
            catch (Throwable e) { t = "FAIL"; }
            b.append(b.length() == 0 ? "" : " ").append(p.substring(0, p.lastIndexOf('/'))).append(' ').append(t);
        }
        return b.toString();
    }

    @Override
    protected void onCreate(android.os.Bundle b) {
        super.onCreate(b);
        ApplicationInfo ai = getApplicationInfo();
        android.util.Log.i("libdir", "LIBLOAD " + loadOwn(ai, getIntent().getBooleanExtra(DATA, false)));
        android.util.Log.i("libdir", "DATADIR " + dataDirs());
        String o = getIntent().getStringExtra(OTHER);
        if (o != null) android.util.Log.i("libdir", "OTHER " + other(o));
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

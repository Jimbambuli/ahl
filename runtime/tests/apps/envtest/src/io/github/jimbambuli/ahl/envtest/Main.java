package io.github.jimbambuli.ahl.envtest;

import android.content.pm.ApplicationInfo;
import java.io.BufferedReader;
import java.io.File;
import java.io.FileReader;
import java.io.PrintWriter;
import java.lang.reflect.Array;
import java.lang.reflect.Field;
import java.lang.reflect.Modifier;
import java.util.Map;
import java.util.TreeMap;

/** What an app sees of its process, from Java (files/java.txt) and native code (files/native.txt, jni/env.c), one "WAY SUBJECT|VALUE" line each. */
public final class Main extends android.app.Activity {
    static native void report(String file);
    static native String load(String file);

    private PrintWriter out;

    private void file(String p) {
        try (BufferedReader r = new BufferedReader(new FileReader(p))) {
            for (String l; (l = r.readLine()) != null;) out.println("J " + p + "|" + l.replace('\0', ' '));
        } catch (Exception e) {
            out.println("J " + p + "|" + e.getMessage());
        }
    }

    private void fields(String what, Class<?> c, Object o) throws IllegalAccessException {
        for (Field f : c.getFields()) {
            if (Modifier.isStatic(f.getModifiers()) != (o == null)) continue;
            Object v = f.get(o);
            if (v != null && v.getClass().isArray()) {
                StringBuilder b = new StringBuilder();
                for (int i = 0; i < Array.getLength(v); i++) b.append(Array.get(v, i)).append(',');
                v = b;
            }
            out.println("J " + what + "." + f.getName() + "|" + v);
        }
    }

    @Override
    protected void onCreate(android.os.Bundle b) {
        super.onCreate(b);
        try {
            out = new PrintWriter(new File(getFilesDir(), "java.txt"));
            file("/proc/self/status");
            shared(getExternalFilesDir(null));
            System.loadLibrary("env");
            fields("Build", android.os.Build.class, null);
            fields("Build.VERSION", android.os.Build.VERSION.class, null);
            ApplicationInfo a = getApplicationInfo();
            fields("ApplicationInfo", ApplicationInfo.class, a);
            for (Map.Entry<Object, Object> e : new TreeMap<>(System.getProperties()).entrySet()) out.println("J property " + e.getKey() + "|" + e.getValue());
            for (Map.Entry<String, String> e : new TreeMap<>(System.getenv()).entrySet()) out.println("J env|" + e.getKey() + "=" + e.getValue());
            android.system.StructUtsname u = android.system.Os.uname();
            out.println("J uname|" + u.sysname + " " + u.nodename + " " + u.release + " " + u.version + " " + u.machine);
            out.println("J ids|uid " + android.system.Os.getuid() + " my " + android.os.Process.myUid() + " 64 " + android.os.Process.is64Bit() + " isolated " + android.os.Process.isIsolated());
            out.println("J loader|" + getClassLoader());
            out.println("J processors|" + Runtime.getRuntime().availableProcessors());
            out.println("J debugger|" + android.os.Debug.isDebuggerConnected() + " waiting " + android.os.Debug.waitingForDebugger());
            for (StackTraceElement e : new Throwable().getStackTrace()) out.println("J stack|" + e.getClassName() + "." + e.getMethodName());
            for (File f = new File(a.nativeLibraryDir); f != null; f = f.getParentFile()) path(f);
            for (String p : new String[] {a.sourceDir, a.dataDir, a.deviceProtectedDataDir, getFilesDir().getPath(), a.nativeLibraryDir + "/libenv.so", "/proc/self/exe"}) path(new File(p));
            for (String p : new String[] {"/proc/self/maps", "/proc/self/cmdline", "/proc/self/mounts", "/proc/self/mountinfo", "/proc/self/attr/current", "/proc/self/cgroup", "/proc/cpuinfo", "/proc/version"}) file(p);
            String inApk = a.sourceDir + "!/lib/" + (a.nativeLibraryDir.endsWith("arm64") ? "arm64-v8a" : "x86_64") + "/libenv.so";
            out.println("J dlopen in APK|" + load(inApk).replace(a.sourceDir, "APK"));
            new dalvik.system.PathClassLoader(a.sourceDir, inApk.substring(0, inApk.lastIndexOf('/')), ClassLoader.getSystemClassLoader()).loadClass("io.github.jimbambuli.ahl.envtest.Second").getMethod("load").invoke(null);
            try (BufferedReader r = new BufferedReader(new FileReader("/proc/self/maps"))) {
java.util.TreeSet<String> from = new java.util.TreeSet<>();
                for (String l; (l = r.readLine()) != null;) if (l.contains("libenv2.so") || l.matches(".* [0-9a-f]*[1-9a-f][0-9a-f]* [0-9a-f:]+ .*/base.apk")) from.add(l.substring(l.indexOf('/')));
                for (String l : from) out.println("J loaded from|" + l.replace(a.sourceDir, "APK"));
            }
            String hidden;
            try { hidden = "" + ApplicationInfo.class.getDeclaredField("privateFlagsExt"); } catch (NoSuchFieldException e) { hidden = "denied"; }
            out.println("J hidden field|" + hidden);
            out.println("J cache|" + java.util.Arrays.toString(getCacheDir().list()));
            out.close();
            report(new File(getFilesDir(), "native.txt").getPath());
            new File(DOWNLOAD).delete();   // stays after the app is gone, and is no other app's to write
            android.util.Log.i("envtest", "ENV done");
            if (getIntent().getBooleanExtra("crash", false)) android.system.Os.kill(android.system.Os.getpid(), android.system.OsConstants.SIGSEGV);
        } catch (Throwable t) {
            android.util.Log.e("envtest", "ENV failed", t);
        }
    }

    private static final String SHARED = "/storage/emulated/0", DOWNLOAD = SHARED + "/Download/envtest.txt";

    /** The shared storage as Java code sees it: the lines native code writes by libc and by system calls (jni/env.c, shared). */
    private void shared(File own) throws java.io.IOException {
        java.nio.file.Files.write(new File(own, "own.txt").toPath(), "own".getBytes());
        java.nio.file.Files.write(new File(DOWNLOAD).toPath(), "download".getBytes());
        for (String p : new String[] {SHARED, SHARED + "/Download", DOWNLOAD, SHARED + "/Android", SHARED + "/Android/data", own.getPath(), own + "/own.txt", SHARED + "/none", "/sdcard/Download/envtest.txt"}) {
            boolean file = false;
            try {
                android.system.StructStat s = android.system.Os.stat(p);
                file = android.system.OsConstants.S_ISREG(s.st_mode);
                out.println("S J stat " + p + "|uid " + s.st_uid + " gid " + s.st_gid + " mode " + Integer.toOctalString(s.st_mode) + " nlink " + s.st_nlink + " size " + (file ? s.st_size : -1));
            } catch (android.system.ErrnoException e) { out.println("S J stat " + p + "|" + e.errno); }
            try {
                java.io.FileDescriptor d = android.system.Os.open(p, android.system.OsConstants.O_RDONLY, 0);
                try (android.os.ParcelFileDescriptor q = android.os.ParcelFileDescriptor.dup(d)) { out.println("S J name " + p + "|" + android.system.Os.readlink("/proc/self/fd/" + q.getFd())); }
                android.system.Os.close(d);
                String[] names = file ? null : new File(p).list();
                if (names != null) java.util.Arrays.sort(names);
                if (file) out.println("S J read " + p + "|" + new String(java.nio.file.Files.readAllBytes(new File(p).toPath())));
                else out.println("S J list " + p + "|" + (names == null ? "null" : names.length == 0 ? "" : String.join(" ", names) + " "));
            } catch (android.system.ErrnoException e) { out.println("S J open " + p + "|" + e.errno); }
        }
        for (String p : new String[] {"/sdcard", "/storage/self/primary"}) {
            try { out.println("S J link " + p + "|" + android.system.Os.readlink(p)); } catch (android.system.ErrnoException e) { out.println("S J link " + p + "|" + e.errno); }
        }
        out.println("S J cwd|" + new File("/sdcard/Download").getCanonicalPath());
    }

    private void path(File f) {
        String s;
        try {
            android.system.StructStat t = android.system.Os.lstat(f.getPath());
            s = "uid " + t.st_uid + " gid " + t.st_gid + " mode " + Integer.toOctalString(t.st_mode) + " real " + f.getCanonicalPath();
        } catch (Exception e) {
            s = e.getMessage();
        }
        out.println("J path " + f + "|" + s);
    }
}

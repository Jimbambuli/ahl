package io.github.jimbambuli.ahl.nbtest;

/** Runs libnbtest's native checks on the main thread and a Java thread: "NB NAME THREAD RESULT" lines, equal for x86_64 and arm64 except "NB abi" and "NB ids"; first the native-directory program (execve and Runtime.exec) and "NB reach". Extra "forbidden": then a system call the app seccomp filter forbids (swapoff): SIGSYS, as on a device. */
public final class Main extends android.app.Activity {
    static native String abi();
    static native String jni(Main self);
    static native double mixed(int a, long b, float c, double d, byte e, char f, short g, boolean h, long i, double j,
            int k, int l, int m, float n, float o, float p, float q, float r, float s, double t);
    static native String tls();
    static native String signals();
    static native String syscalls();
    static native String code();
    static native String exec(String libDir, String filesDir);
    static native String ids();
    static native String reach();
    static native String cwd(String dir);
    static native String node(String dir);
    static native long forbidden();

    int twice(int x) { return 2 * x; }
    static String upper(String s) { return s.toUpperCase(java.util.Locale.ROOT); }
    static void fail() { throw new IllegalStateException("asked"); }
    static double sum(int a, long b, float c, double d, byte e, char f, short g, boolean h, long i, double j) {
        return a + b + c + d + e + f + g + (h ? 1 : 0) + i + j;
    }
    static void log(String s) { System.err.println("NB " + s); }

    private static String javaExec(String program) throws Exception {
        ProcessBuilder b = new ProcessBuilder(program, "one");
        b.environment().put("NB_MARK", "java");
        Process p = b.start();
        String line = new java.io.BufferedReader(new java.io.InputStreamReader(p.getInputStream())).readLine();
        return (line != null && p.waitFor() == 7 ? "ok " : "FAIL ") + line + " status " + p.waitFor();
    }

    private void all(String thread) {
        log("jni " + thread + " " + jni(this));
        log("mixed " + thread + " " + mixed(1, 2L << 40, 3.5f, 4.25, (byte) -5, 'A', (short) -7, true, -9L, 10.125,
                11, 12, 13, 14.5f, 15.5f, 16.5f, 17.5f, 18.5f, 19.5f, 20.75));
        log("tls " + thread + " " + tls());
        log("signals " + thread + " " + signals());
        log("syscalls " + thread + " " + syscalls());
        log("code " + thread + " " + code());
    }

    @Override protected void onCreate(android.os.Bundle b) {
        super.onCreate(b);
        try {
            System.loadLibrary("nbtest");
            log("abi " + abi() + " dir " + getApplicationInfo().nativeLibraryDir);
            String lib = getApplicationInfo().nativeLibraryDir;
            log("exec native " + exec(lib, getFilesDir().getPath()));
            log("exec java " + javaExec(lib + "/libnbexec.so"));
            log("ids java " + android.os.Process.myUid() + " " + ids());
            log("reach " + reach());
            log("cwd " + cwd(getExternalFilesDir(null).getPath()));
            log("node " + node(getObbDir().getPath()));
            all("main");
            Thread t = new Thread(() -> all("thread"), "nb");
            t.start(); t.join();
        } catch (Throwable t) { log("FAILED " + android.util.Log.getStackTraceString(t)); }
        log("done");
        if (getIntent().hasExtra("forbidden")) log("forbidden returned " + forbidden());
    }
}

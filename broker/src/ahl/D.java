package ahl;

import android.content.Context;
import android.os.IBinder;
import android.os.Looper;
import android.os.Process;
import java.nio.file.Files;
import java.nio.file.Paths;

/**
 * Entry of the broker and of the shell client: each the device build's ART (app_process64 of the device world) with
 * broker.dex, connected by RPC binder over Unix sockets (broker/device-world.sh, broker/box.sh am).
 */
public final class D {
    /** «Verbose logs» (AHL Settings, ahl config logs; the starter's setting logs, AppConfig): every line. Off, the default:
     *  broker.log, device.log and the HALs' logs only with warnings, errors and crashes, an app's log at most 2 MB. */
    static volatile boolean verbose;
    /** what the broker does: in verbose logs only */
    static void log(String s) { if (verbose) System.err.println("D " + s); }
    /** a warning or error, and the broker's start and end: in every log */
    static void warn(String s) { System.err.println("D " + s); }

    static long rssKb() {
        try {
            for (String l : Files.readAllLines(Paths.get("/proc/self/status")))
                if (l.startsWith("VmRSS:")) return Long.parseLong(l.replaceAll("[^0-9]", ""));
        } catch (java.io.IOException e) { }
        return -1;
    }

    static void setServiceManager(Object sm) throws ReflectiveOperationException {
        java.lang.reflect.Field f = Class.forName("android.os.ServiceManager").getDeclaredField("sServiceManager");
        f.setAccessible(true); f.set(null, sm);
    }

    static long ms(long t0) { return (System.nanoTime() - t0) / 1000000; }

    /** Inside a Flatpak: sandboxes are portal sub-sandboxes (box.sh). */
    static final boolean FP = new java.io.File("/.flatpak-info").exists();

    /** A log of the desktop's side (broker/layout.sh: AHL_LOG; an app's, a native service's), for a writer: in verbose logs
     *  kept under 4 MB as logcat keeps its buffers, a larger one becomes NAME.log.1 and that one NAME.log.2; otherwise
     *  under 2 MB by keeping its newer half, NAME.log.1 stays the run before. */
    static java.io.File logFile(String name) {
        java.io.File f = logPath(name);
        if (f.length() <= logLimit()) return f;
        if (verbose) { new java.io.File(f + ".1").renameTo(new java.io.File(f + ".2")); f.renameTo(new java.io.File(f + ".1")); }
        else keepNewerHalf(f);
        return f;
    }
    /** liblog's line format (threadtime) with its level */
    private static final java.util.regex.Pattern LEVEL = java.util.regex.Pattern.compile("^\\d\\d-\\d\\d \\S+ +\\d+ +\\d+ ([VDIWEF]) .*");

    /** p's output (stdout and stderr) into the log NAME: in verbose logs every line, otherwise those of no level and
     *  liblog's warnings, errors and fatal ones */
    static void follow(java.lang.Process p, String name) {
        Thread t = new Thread(() -> {
            try (java.io.BufferedReader r = new java.io.BufferedReader(new java.io.InputStreamReader(p.getInputStream(), java.nio.charset.StandardCharsets.UTF_8));
                    java.io.FileOutputStream o = new java.io.FileOutputStream(logFile(name), true)) {
                for (String l; (l = r.readLine()) != null; ) {
                    java.util.regex.Matcher m = verbose ? null : LEVEL.matcher(l);
                    if (m != null && m.matches() && "VDI".contains(m.group(1))) continue;
                    o.write((l + "\n").getBytes(java.nio.charset.StandardCharsets.UTF_8));
                }
            } catch (java.io.IOException e) { warn("broker: log of " + name + ": " + e); }
        }, "log " + name);
        t.setDaemon(true);
        t.start();
    }

    /** The same log for a reader: never renamed here (an open writer would go on in the renamed file) */
    static java.io.File logPath(String name) { return new java.io.File(System.getenv("AHL_LOG"), name + ".log"); }
    static long logLimit() { return verbose ? 4L << 20 : 2L << 20; }

    private static void keepNewerHalf(java.io.File f) {
        java.io.File t = new java.io.File(f + ".new");
        try (java.io.RandomAccessFile in = new java.io.RandomAccessFile(f, "r"); java.io.FileOutputStream out = new java.io.FileOutputStream(t)) {
            in.seek(in.length() - logLimit() / 2);
            in.readLine();   // from a line's start
            byte[] b = new byte[1 << 16];
            for (int n; (n = in.read(b)) > 0; ) out.write(b, 0, n);
        } catch (java.io.IOException e) { t.delete(); return; }
        t.renameTo(f);
    }

    /** AHL's native code of this process. app_process64 has started the runtime with all of libandroid_runtime. */
    static void init() throws Throwable {
        // the native namespace of this class loader, as ZygoteInit.createPathClassLoader makes the system server's (shared,
        // with its class path): libnativeloader links it to the APEX namespaces of the APEX jars on it (their JNI
        // libraries, apex.libraries.config.txt: service-art.jar's libartservice). Made lazily by the first loadLibrary
        // instead, it has no class path and no such links.
        java.lang.reflect.Method ns = Class.forName("com.android.internal.os.ClassLoaderFactory").getDeclaredMethod("createClassloaderNamespace",
                ClassLoader.class, int.class, String.class, String.class, boolean.class, String.class, String.class);
        ns.setAccessible(true);
        String lp = System.getProperty("java.library.path");
        Class<?> vm = Class.forName("dalvik.system.VMRuntime");
        int sdk = (int) vm.getMethod("getTargetSdkVersion").invoke(vm.getMethod("getRuntime").invoke(null));
        String err = (String) ns.invoke(null, D.class.getClassLoader(), sdk, lp, lp, true,
                System.getProperty("java.class.path"), null);
        if (err != null) log("broker: class loader namespace: " + err);
        System.loadLibrary("ahl_d_rt");     // the RPC binder natives (aosp/vendor/ahl/rpc)
        System.loadLibrary("ahl_d_lock");   // DeviceLife.nLock (jni/lock_device.c)
        System.loadLibrary("ahl_d_seal");   // SystemZygote.nIsolatedProtection (jni/seal_device.c)
        // no preForkInit: RuntimeInit.main of app_process ran it (DDM handlers twice: "already registered")
        Looper.prepareMainLooper();
    }

    /** The broker's service manager socket of this process, as for every process of the world: for the shell client the
     *  shell's socket (box.sh am). */
    static final String SOCK = "/dev/socket/rpc_servicemanager";

    /** Exit status of a shell command whose broker ended meanwhile (sysexits' EX_UNAVAILABLE; ahl). */
    static final int GONE = 69;
    /** Exit status of a shell command that reached no broker: nothing of it was done (sysexits' EX_NOHOST; ahl
     *  starts the services anew and runs it again). */
    static final int NONE = 68;
    static android.os.IServiceManager brokerSm;
    static void connect(boolean threadPool) throws Throwable {
        long tc = System.nanoTime();
        IBinder root = Rpc.connect(SOCK, Process.SYSTEM_UID, threadPool);
        if (root == null) throw new java.io.IOException("no session with the broker at " + SOCK + " (it does not serve)");
        log("connected in " + (System.nanoTime() - tc) / 1000 + " us, root " + root.getInterfaceDescriptor()
                + ", Process.myUid " + Process.myUid() + " myPid " + Process.myPid());
        brokerSm = android.os.IServiceManager.Stub.asInterface(root);
        setServiceManager(brokerSm);
    }

    /** The process's system context (ActivityThread.getSystemContext), made once: a second ActivityThread as the current
     *  one would lose the broker's initial application (DeviceConfig, Settings.Config: currentApplication() null). */
    private static Context system;
    static synchronized Context systemContext() throws Throwable {
        if (system == null) system = newSystemContext();
        return system;
    }
    private static Context newSystemContext() throws Throwable {
        Class<?> atc = Class.forName("android.app.ActivityThread");
        java.lang.reflect.Constructor<?> k = atc.getDeclaredConstructor(); k.setAccessible(true);
        Object at = k.newInstance();
        java.lang.reflect.Field cur = atc.getDeclaredField("sCurrentActivityThread"); cur.setAccessible(true); cur.set(null, at);
        java.lang.reflect.Method csc = Class.forName("android.app.ContextImpl").getDeclaredMethod("createSystemContext", atc);
        csc.setAccessible(true);
        return (Context) csc.invoke(null, at);
    }

    /**
     * usage: D broker SOCKDIR (the broker, device-world.sh) | D shell COMMAND... (the shell client, uid 2000: Shell, box.sh am;
     * exit status 68: no broker reached, 69: it ended meanwhile)
     */
    public static void main(String[] a) throws Throwable {
        long t0 = System.nanoTime();
        if (a[0].equals("broker")) {
            // The system server's class loader as ZygoteInit makes it for system_server (SYSTEMSERVERCLASSPATH,
            // parent the boot class loader) and the broker in a child of it: the system server jars' odex files of the device
            // build hold exactly this class loader context, ART takes their compiled code only with it (with broker.dex on the
            // same class path the standalone jars' code is rejected, "ClassLoaderContext classpath size mismatch")
            if (D.class.getClassLoader() == ClassLoader.getSystemClassLoader()) {
                java.lang.reflect.Method m = Class.forName("com.android.internal.os.ZygoteInit").getDeclaredMethod("getOrCreateSystemServerClassLoader");
                m.setAccessible(true);
                ClassLoader broker = new dalvik.system.PathClassLoader(System.getProperty("java.class.path"),
                        System.getProperty("java.library.path"), (ClassLoader) m.invoke(null));
                Thread.currentThread().setContextClassLoader(broker);
                try { broker.loadClass(D.class.getName()).getMethod("main", String[].class).invoke(null, (Object) a); }
                catch (java.lang.reflect.InvocationTargetException e) { throw e.getCause(); }
                return;
            }
            // RuntimeInit's handler of uncaught exceptions asks the activity manager to
            // kill the process: the broker is the service manager itself, libbinder waits for one forever and the handler
            // holds ActivityManager's singleton, every later caller blocks (a hang, not an end). As system_server, the broker
            // ends: logged, then killed; its sandbox ends with it (device-world.sh)
            Thread.setDefaultUncaughtExceptionHandler((t, e) -> {
                warn("broker: FATAL EXCEPTION in thread " + t.getName() + ": " + android.util.Log.getStackTraceString(e));
                android.os.Process.killProcess(android.os.Process.myPid());
                System.exit(10);
            });
            init();
            Broker.run(a[1], t0);
            return;
        }
        verbose = true;   // the shell client's log is the command's
        init();
        int rc = 1;
        try { connect(true); }   // the broker calls back (install/uninstall results)
        catch (Throwable t) {
            warn("shell: " + t);
            System.exit(NONE);
        }
        try {
            if (!a[1].equals("shutdown")) brokerSm.asBinder().linkToDeath(() -> System.exit(GONE), 0);   // it ended while this waits for it
            rc = Shell.run(systemContext(), java.util.Arrays.copyOfRange(a, 1, a.length));
        } catch (Throwable t) {
            t.printStackTrace();
            if (!a[1].equals("shutdown") && (brokerSm == null || !brokerSm.asBinder().pingBinder())) rc = GONE;
        }
        System.exit(rc);
    }
}

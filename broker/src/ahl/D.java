package ahl;

import android.content.Context;
import android.os.IBinder;
import android.os.Looper;
import android.os.Process;
import java.nio.file.Files;
import java.nio.file.Paths;

/** Entry of the broker and of the shell client: each the device build's ART (app_process64 of the device world) with broker.dex, connected by RPC binder over Unix sockets. */
public final class D {
    /** «Verbose logs» (AHL Settings): every line. Off, the default: broker.log, device.log and the HALs' logs only with warnings, errors and crashes, an app's log at most 2 MB. */
    static volatile boolean verbose;
    static void log(String s) { if (verbose) warn(s); }
    static void warn(String s) { System.err.println("D " + s); keepSmall(); }

    private static final java.util.concurrent.atomic.AtomicLong LOOKED = new java.util.concurrent.atomic.AtomicLong();
    /** broker.log (this process' standard error) and device.log under their limit as the others: processes hold them open to append, so what they have goes to NAME.log.1 and they begin anew in place. Looks every 10 s at most. */
    static void keepSmall() {
        long now = android.os.SystemClock.uptimeMillis(), last = LOOKED.get();
        if (now - last < 10_000 || !LOOKED.compareAndSet(last, now)) return;
        for (String n : new String[] {"broker", "device"}) {
            java.io.File f = logPath(n);
            if (f.length() <= logLimit()) continue;
            try (java.io.RandomAccessFile all = new java.io.RandomAccessFile(f, "rw")) {
                try { Files.copy(f.toPath(), Paths.get(f + ".1"), java.nio.file.StandardCopyOption.REPLACE_EXISTING); }
                catch (java.io.IOException e) { if (f.length() < 4 * logLimit()) throw e; }   // a full disk: rather without the older lines
                all.setLength(0);
            } catch (java.io.IOException e) { }   // looked at again
        }
    }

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

    static void thread(String name, Runnable r) {
        Thread t = new Thread(r, name);
        t.setDaemon(true);
        t.start();
    }

    /** One thread for work on what apps and the desktop hand over: a task that fails, however, is only logged. An uncaught exception would end the broker. */
    static java.util.concurrent.ExecutorService worker(String name) {
        return new java.util.concurrent.ThreadPoolExecutor(1, 1, 0, java.util.concurrent.TimeUnit.SECONDS, new java.util.concurrent.LinkedBlockingQueue<>(), r -> {
            Thread t = new Thread(r, name); t.setDaemon(true); return t;
        }) {
            @Override public void execute(Runnable r) {
                super.execute(() -> { try { r.run(); } catch (Throwable e) { warn("broker: " + name + ": " + android.util.Log.getStackTraceString(e)); } });
            }
        };
    }

    static long ms(long t0) { return (System.nanoTime() - t0) / 1000000; }

    static final boolean FP = new java.io.File("/.flatpak-info").exists();

    /** A log of the desktop's side, for a writer: in verbose logs kept under 4 MB as logcat keeps its buffers (a larger one becomes NAME.log.1, then .2); otherwise under 2 MB by keeping its newer half. */
    static java.io.File logFile(String name) {
        java.io.File f = logPath(name);
        if (f.length() <= logLimit()) return f;
        if (verbose) { new java.io.File(f + ".1").renameTo(new java.io.File(f + ".2")); f.renameTo(new java.io.File(f + ".1")); }
        else keepNewerHalf(f);
        return f;
    }
    private static final java.util.regex.Pattern LEVEL = java.util.regex.Pattern.compile("^\\d\\d-\\d\\d \\S+ +\\d+ +\\d+ ([VDIWEF]) .*");

    /** p's output into the log NAME: in verbose logs every line, otherwise those of no level and liblog's warnings, errors and fatal ones */
    static void follow(java.lang.Process p, String name) {
        Thread t = new Thread(() -> {
            try (java.io.BufferedReader r = new java.io.BufferedReader(new java.io.InputStreamReader(p.getInputStream(), java.nio.charset.StandardCharsets.UTF_8));
                    LogFile o = new LogFile(name)) {
                for (String l; (l = r.readLine()) != null; ) {
                    java.util.regex.Matcher m = verbose ? null : LEVEL.matcher(l);
                    if (m != null && m.matches() && "VDI".contains(m.group(1))) continue;
                    o.line(l);
                }
            } catch (java.io.IOException e) { warn("broker: log of " + name + ": " + e); }
        }, "log " + name);
        t.setDaemon(true);
        t.start();
    }

    static java.io.File logPath(String name) { return new java.io.File(System.getenv("AHL_LOG"), name + ".log"); }
    static long logLimit() { return verbose ? 4L << 20 : 2L << 20; }

    private static void keepNewerHalf(java.io.File f) {
        java.io.File t = new java.io.File(f + ".new");
        try (java.io.RandomAccessFile in = new java.io.RandomAccessFile(f, "r"); java.io.FileOutputStream out = new java.io.FileOutputStream(t)) {
            in.seek(in.length() - logLimit() / 2);
            in.readLine();
            byte[] b = new byte[1 << 16];
            for (int n; (n = in.read(b)) > 0; ) out.write(b, 0, n);
        } catch (java.io.IOException e) { t.delete(); return; }
        t.renameTo(f);
    }

    static void init() throws Throwable {
        // the native namespace of this class loader, as ZygoteInit.createPathClassLoader makes the system server's: libnativeloader links it to the APEX namespaces of the jars on it (service-art.jar's libartservice)
        java.lang.reflect.Method ns = Class.forName("com.android.internal.os.ClassLoaderFactory").getDeclaredMethod("createClassloaderNamespace",
                ClassLoader.class, int.class, String.class, String.class, boolean.class, String.class, String.class);
        ns.setAccessible(true);
        String lp = System.getProperty("java.library.path");
        Class<?> vm = Class.forName("dalvik.system.VMRuntime");
        int sdk = (int) vm.getMethod("getTargetSdkVersion").invoke(vm.getMethod("getRuntime").invoke(null));
        String err = (String) ns.invoke(null, D.class.getClassLoader(), sdk, lp, lp, true,
                System.getProperty("java.class.path"), null);
        if (err != null) log("broker: class loader namespace: " + err);
        System.loadLibrary("ahl_d_rt");
        System.loadLibrary("ahl_d_lock");
        System.loadLibrary("ahl_d_seal");
        // no preForkInit: RuntimeInit.main of app_process ran it (DDM handlers twice: "already registered")
        Looper.prepareMainLooper();
    }

    /** The broker's service manager socket, as for every process of the world; for the shell client the shell's socket (box.sh am). */
    static final String SOCK = "/dev/socket/rpc_servicemanager";

    static final int GONE = 69;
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

    /** The process's system context, made once: a second ActivityThread as the current one would lose the broker's initial application (DeviceConfig, Settings.Config: currentApplication() null). */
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

    /** usage: D broker SOCKDIR | D shell COMMAND... (exit status 68: no broker reached, 69: it ended meanwhile) */
    public static void main(String[] a) throws Throwable {
        long t0 = System.nanoTime();
        if (a[0].equals("broker")) {
            // The system server's class loader as ZygoteInit makes it: the system server jars' odex files hold exactly this class loader context, and ART takes their compiled code only with it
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
            // RuntimeInit's uncaught-exception handler asks the activity manager to kill the process: the broker is the service manager itself, so the handler would block every later caller (a hang, not an end); like system_server, the broker ends
            Thread.setDefaultUncaughtExceptionHandler((t, e) -> {
                warn("broker: FATAL EXCEPTION in thread " + t.getName() + ": " + android.util.Log.getStackTraceString(e));
                android.os.Process.killProcess(android.os.Process.myPid());
                System.exit(10);
            });
            init();
            Broker.run(a[1], t0);
            return;
        }
        verbose = true;
        init();
        int rc = 1;
        try { connect(true); }
        catch (Throwable t) {
            warn("shell: " + t);
            System.exit(NONE);
        }
        try {
            if (!a[1].equals("shutdown")) brokerSm.asBinder().linkToDeath(() -> System.exit(GONE), 0);
            rc = Shell.run(systemContext(), java.util.Arrays.copyOfRange(a, 1, a.length));
        } catch (Throwable t) {
            t.printStackTrace();
            if (!a[1].equals("shutdown") && (brokerSm == null || !brokerSm.asBinder().pingBinder())) rc = GONE;
        }
        System.exit(rc);
    }
}

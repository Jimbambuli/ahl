package ahl;

import java.util.ArrayList;
import java.util.List;

/** The sockets AOSP's ActivityManagerService talks to, served by the device-ART broker: /dev/socket/zygote (process starts handed to the app's own zygote in its sandbox) and the WebView zygote's socket. */
final class SystemZygote {
    static volatile boolean serves;
    static void serveZygote() throws java.io.IOException {
        new Server("/dev/socket/zygote", android.net.LocalSocket.SOCKET_STREAM).serve("zygote", Integer.MAX_VALUE, c -> zygoteConnection(c, null));
        NativeZygote.serve();
        serves = true;
    }

    private static final String EXEMPTIONS = "--set-api-denylist-exemptions";
    /** ActivityManagerService's exemptions of hidden APIs (hidden_api_blacklist_exemptions): every app's zygote gets them before its next fork */
    private static volatile List<String> exemptions = List.of();

    /** one ZygoteProcess connection: commands "argc\nargs..."; child: of a child zygote (null: of /dev/socket/zygote) */
    private static void zygoteConnection(android.net.LocalSocket c, Child child) {
        try (android.net.LocalSocket s = c;
                java.io.BufferedReader r = new java.io.BufferedReader(new java.io.InputStreamReader(c.getInputStream()));
                java.io.DataOutputStream o = new java.io.DataOutputStream(c.getOutputStream())) {
            for (String n; (n = r.readLine()) != null; ) {
                List<String> args = new ArrayList<>();
                for (int i = Integer.parseInt(n.trim()); i > 0; i--) args.add(r.readLine());
                if (args.contains("--query-abi-list")) {
                    // as AOSP's 64-bit zygote answers (ro.product.cpu.abilist64): with the native bridge's ABI
                    byte[] b = String.join(",", android.os.Build.SUPPORTED_64_BIT_ABIS).getBytes(java.nio.charset.StandardCharsets.US_ASCII);
                    o.writeInt(b.length);
                    o.write(b);
                } else if (child != null && args.contains("--preload-app")) {
                    // the app the child zygote forks for (WebViewZygote: the provider), its ApplicationInfo as a base64 parcel
                    byte[] b = java.util.Base64.getDecoder().decode(args.get(args.indexOf("--preload-app") + 1));
                    android.os.Parcel pa = android.os.Parcel.obtain();
                    pa.unmarshall(b, 0, b.length); pa.setDataPosition(0);
                    child.app = android.content.pm.ApplicationInfo.CREATOR.createFromParcel(pa);
                    pa.recycle();
                    D.log("system zygote: child zygote " + child.name + " for " + child.app.packageName);
                    // an app's child zygote preloads the app's code itself (ZygotePreload)
                    o.writeInt(child.real != null ? child.preload(args) : 0);
                } else if (args.stream().anyMatch(x -> x.startsWith("--setuid="))) {
                    o.writeInt(child != null ? start(args, child) : !args.contains("--start-child-zygote") ? start(args, null)
                            : args.contains(APP_ZYGOTE_INIT) ? startAppChild(args) : startChild(args));
                    o.writeBoolean(false);
                } else if (child == null && args.contains(EXEMPTIONS)) {
                    exemptions = List.copyOf(args.subList(args.indexOf(EXEMPTIONS) + 1, args.size()));
                    D.log("system zygote: " + exemptions.size() + " exemptions of hidden APIs");
                    o.writeInt(0);
                } else {
                    o.writeInt(0);
                }
                o.flush();
            }
        } catch (java.io.IOException | RuntimeException e) { D.warn("system zygote: connection: " + e); }
    }

    /** What confines an isolated process with this kernel: "full: ..." or "reduced: ..."; isolated processes start either way. */
    static native String nIsolatedProtection();

    /** What the Landlock layer of an app's sandbox gives with this kernel (/sys, abstract sockets): "device: ..." or "reduced: ..." (below ABI 6); apps start either way. */
    static native String nSysView();

    /** Reports for the self-test: ro.ahl.isolated_protection and ro.ahl.sys_view, set once at boot. */
    static void reportProtection() {
        String p = nIsolatedProtection(), v = nSysView();
        android.os.SystemProperties.set("ro.ahl.isolated_protection", p);
        android.os.SystemProperties.set("ro.ahl.sys_view", v);
        D.log("system zygote: isolated processes: " + p);
        D.log("system zygote: an app's sandbox: " + v);
    }

    private static final java.util.concurrent.ExecutorService LAUNCHER = java.util.concurrent.Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "system-zygote-launcher"); t.setDaemon(true); return t;
    });

    /** The zygote of the system's packages, started while the services start, as init starts zygote beside system_server: the first process AMS asks for (WebView's, the persistent apps') finds it there. Once PackageManagerService knows the packages and made their data directories. */
    static void startSystem() {
        LAUNCHER.execute(() -> {
            try {
                SystemServices.packagesReady();
                // its sandbox shows the sockets of the native service dnsresolver (ahl sandbox appzygote; fwmarkd is the last of them)
                java.io.File sockets = new java.io.File("/dev/socket/fwmarkd");
                for (int i = 0; i < 500 && !sockets.exists(); i++) Thread.sleep(10);
                // its start is under way until its socket is there: the idle check ended a slow one that was still making its directories
                AppZygote z = AppZygote.system();
                Thread w = new Thread(() -> {
                    try { z.await(); } catch (Throwable e) { D.warn("system zygote: " + android.util.Log.getStackTraceString(e)); } finally { z.started(); }
                }, "system-zygote-ahead"); w.setDaemon(true); w.start();
            } catch (Throwable e) { D.warn("system zygote: " + android.util.Log.getStackTraceString(e)); }   // the first request starts it then
            Thread t = new Thread(SystemZygote::startApp, "app-zygote-ahead"); t.setDaemon(true); t.start();
        });
    }

    /** The zygote of the app the world is started for (ahl: AHL_START), ready when ActivityManagerService asks for its process; not asked for, it ends as any idle one. */
    private static void startApp() {
        String pkg = System.getenv("AHL_START");
        if (pkg == null) return;
        try { sandboxOf(pkg, appInet(pkg)).started(); }
        catch (android.content.pm.PackageManager.NameNotFoundException e) { }   // not installed: ahl's command says so
        catch (Throwable e) { D.warn("system zygote: the zygote of " + pkg + " ahead: " + android.util.Log.getStackTraceString(e)); }
    }

    /** a process of an app (child null), or a renderer of the child zygote child: an isolated process of the calling app */
    private static int start(List<String> args, Child child) {
        try {
            int uid = -1; long seq = -1; String nice = null, pkg = null; boolean inet = false;
            for (String a : args) {
                if (a.startsWith("--setuid=")) uid = Integer.parseInt(a.substring(9));
                else if (a.startsWith("--setgroups=")) inet = java.util.Arrays.asList(a.substring(12).split(",")).contains("3003");
                else if (a.startsWith("--nice-name=")) nice = a.substring(12);
                else if (a.startsWith("--package-name=")) pkg = a.substring(15);
                else if (a.startsWith("seq=")) seq = Long.parseLong(a.substring(4));
            }
            if (pkg == null) pkg = nice;
            // without what the sandbox does instead: the shared storage (MountEmulatedStorage bind-mounts /mnt/user/N)
            List<String> fwd = new ArrayList<>();
            for (String a : args) if (!a.startsWith("--mount-external-")) fwd.add(a);
            return start(z -> child != null && child.real != null ? z.fork(child.real, child.pid, fwd) : z.fork(fwd), child, uid, seq, nice, pkg, inet);
        } catch (Throwable e) {
            D.warn("system zygote: start " + args + ": " + android.util.Log.getStackTraceString(e));
            return -1;
        }
    }

    /** the request to a zygote of a sandbox for one process: its pid there, or -1 */
    interface Fork { int in(AppZygote z) throws Exception; }

    /** ... how: that request; inet: the process has group inet. The new process' pid here, or -1 */
    static int start(Fork how, Child child, int uid, long seq, String nice, String pkg, boolean inet) {
        try {
            long t0 = System.nanoTime();
            if (child != null) {
                if (child.app == null) throw new IllegalStateException("child zygote " + child.name + " not preloaded");
                if (!android.os.Process.isIsolated(uid)) throw new IllegalArgumentException("uid " + uid + " is not isolated");
            }
            if (child == null) Splash.appStep(pkg, 2, "app sandbox");
            // an app's child zygote forks in its own sandbox; a WebView renderer in its app's. The sandbox has the app's network whichever process comes first:
            // one without group inet (isolated, <deny-permission> of its <process>) is refused it by AOSP (Zygote: setAllowNetworkingForProcess)
            AppZygote z = child != null && child.z != null ? child.z.starting(child) : sandboxOf(pkg, inet || appInet(pkg));
            try {
                return fork(z, how, child, uid, seq, nice, pkg, t0);
            } finally {
                z.started();
            }
        } catch (Throwable e) {
            D.warn("system zygote: start " + nice + " uid " + uid + ": " + android.util.Log.getStackTraceString(e));
            if (child == null) try { notStarted(pkg); } catch (Exception f) { D.warn("system zygote: not told: " + f); }
            return -1;
        }
    }

    /** The user is told of an app he has opened, not of work in the background. Before ActivityManagerService hears of it: it stops the app then, whose task goes. */
    private static void notStarted(String pkg) throws java.io.IOException {
        String label = DesktopTasks.opened(pkg);
        if (label == null) return;
        ProcessBuilder pb = new ProcessBuilder(System.getenv("AHL_N") + "/bin/ahl", "not-started", label).redirectErrorStream(true).redirectOutput(new java.io.File("/dev/null"));
        pb.environment().remove("LD_PRELOAD");
        pb.environment().remove("LD_LIBRARY_PATH");
        pb.start();
    }

    private static int fork(AppZygote z, Fork how, Child child, int uid, long seq, String nice, String pkg, long t0) throws Exception {
        // an isolated process reaches the broker by a socket of its isolated uid (WebView renderer, android:isolatedProcess service), as a device knows it by uid
        if (android.os.Process.isIsolated(uid)) z.serveIsolated(uid);
        else if (z.uids != null) z.serve(uid);
        // the new process may connect before its pid is known here: its connection waits (Rpc.forking)
        final long forking = Rpc.forking();
        int inner, pid;
        byte[] end;
        z.forked.asks();
        try {
            inner = how.in(z);
            if (inner <= 0) { D.log("system zygote: " + nice + " uid " + uid + " seq " + seq + ": the app's " + (child != null && child.real != null ? "child " : "") + "zygote answered " + inner); return -1; }
            // the zygote reports the pid in the app's pid namespace; AMS needs the one Binder.getCallingPid gives here
            pid = outerPid(z.pid, inner);
            if (pid <= 0) { D.warn("system zygote: " + nice + " uid " + uid + " seq " + seq + ": pid " + inner + " of its sandbox ended at once"); return -1; }
            Rpc.forked(pid, uid);
            // before it can ask for anything (its connection waits)
            StorageProgram.process(pid, inner, uid, z.uids != null && StorageProgram.isMediaProvider(uid, nice));
            end = z.forked.add(inner, pid, uid);
        } finally {
            Rpc.forkEnded(forking);
            z.forked.answered();
        }
        LogReaders.forked(pid, uid, inner);
        AppLogs.forked(pid, pkg);
        if (child == null) Splash.appStep(pkg, 3, "app process");
        D.log("system zygote: " + nice + (child != null ? " isolated uid " + uid + " of " + pkg + " (code " + child.app.packageName + ")" : " uid " + uid)
                + " seq " + seq + " forked by AOSP's " + (child != null && child.real != null ? "child zygote of the app" : "zygote") + " as pid " + inner + ", here " + pid + " (" + D.ms(t0) + " ms)");
        if (end != null) z.ended(inner, pid, uid, end);
        return pid;
    }

    /** the installed packages (code below /data/app) of uid, sorted: the first names the sandbox */
    private static String[] installedOfUid(int uid) {
        String[] all = SystemServices.ctx.getPackageManager().getPackagesForUid(uid);
        java.util.List<String> r = new ArrayList<>();
        for (String s : all == null ? new String[0] : all) {
            try {
                String dir = SystemServices.ctx.getPackageManager().getApplicationInfo(s, 0).sourceDir;
                if (dir != null && dir.startsWith("/data/app/")) r.add(s);
            } catch (android.content.pm.PackageManager.NameNotFoundException e) { }
        }
        java.util.Collections.sort(r);
        return r.toArray(new String[0]);
    }

    static boolean appInet(String pkg) {
        return SystemServices.ctx.getPackageManager().checkPermission(android.Manifest.permission.INTERNET, pkg) == android.content.pm.PackageManager.PERMISSION_GRANTED;
    }

    private static String webViewProvider() {
        try {
            android.content.pm.PackageInfo pi = android.webkit.IWebViewUpdateService.Stub.asInterface(
                    android.os.ServiceManager.getService("webviewupdate")).getCurrentWebViewPackage();
            return pi == null ? null : pi.packageName;
        } catch (Throwable e) {
            D.warn("system zygote: WebView provider: " + e);
            return null;
        }
    }

    private static final String CHILD_DIR = "/dev/socket/zygote_child/";

    private static final String APP_ZYGOTE_INIT = "com.android.internal.os.AppZygoteInit";

    /** a child zygote (ZygoteProcess.startChildZygote): its socket and app; for an app's, its sandbox and own socket there */
    static final class Child {
        String name;
        boolean nativeOnly;   // of the native zygote (ahl.NativeZygote), which speaks its own protocol
        volatile android.content.pm.ApplicationInfo app;
        AppZygote z;
        String real;
        int pid;   // of an app's: as seen here
        Pid held;
        volatile boolean answered;
        byte[] message;   // of the native WebView zygote: the request for it, with which each sandbox forks its own

        void named() {
            if (name == null || !name.matches(CHILD_DIR + "[0-9a-f-]{36}")) throw new IllegalArgumentException("child zygote socket " + name + ": not " + CHILD_DIR + "UUID");
        }

        int preload(List<String> args) throws java.io.IOException {
            return z.answer(real, pid, args, 4);
        }
    }

    /** --start-child-zygote of an app (AppZygoteInit): the app's zygote forks it in the app's sandbox; the socket ZygoteProcess names is served here and hands each request on to the child zygote's own (Child.real). Its pid here, or -1; its end closes the socket. No broker socket serves it (it never uses binder). */
    private static int startAppChild(List<String> args) {
        try {
            Child child = new Child();
            int uid = -1;
            // without what the sandbox does instead: --bind-mount-data-dirs would mount tmpfs over /data/data, which no sandbox may; the child's confinement leaves it none of its app's data
            List<String> fwd = new ArrayList<>();
            for (String a : args) {
                if (a.startsWith("--zygote-socket=")) child.name = a.substring(16);
                else if (a.startsWith("--setuid=")) uid = Integer.parseInt(a.substring(9));
                if (!a.startsWith("--mount-external-") && !a.equals("--bind-mount-data-dirs")) fwd.add(a);
            }
            return startAppChild(z -> z.fork(fwd), child, uid);
        } catch (Throwable e) {
            D.warn("system zygote: child zygote " + args + ": " + android.util.Log.getStackTraceString(e));
            return -1;
        }
    }

    /** ... how: the request to the zygote of the app's sandbox; child: its socket's name */
    static int startAppChild(Fork how, Child child, int uid) {
        try {
            child.named();
            if (android.os.Process.isIsolated(uid) || uid < android.os.Process.FIRST_APPLICATION_UID)
                throw new IllegalArgumentException("uid " + uid + " is not an app's");
            // the app of the uid (the package defining the service), in its sandbox as for start
            String[] uidPkgs = installedOfUid(uid);
            String[] all = SystemServices.ctx.getPackageManager().getPackagesForUid(uid);
            String pkg = uidPkgs.length > 0 ? uidPkgs[0] : all != null && all.length > 0 ? all[0] : null;
            if (pkg == null) throw new IllegalArgumentException("uid " + uid + ": no package");
            final AppZygote z = sandboxOf(pkg, appInet(pkg));
            z.forked.asks();
            try {
                if (child.nativeOnly) child.app = SystemServices.ctx.getPackageManager().getApplicationInfo(pkg, 0);   // (it is told no app: it preloads its library at its start)
                int inner = how.in(z);
                child.held = inner > 0 ? held(z.pid, inner) : null;
                if (child.held == null) { D.log("system zygote: child zygote of " + pkg + ": the app's zygote answered " + inner); return -1; }
                int pid = child.held.number;
                child.z = z;
                child.pid = pid;
                child.real = z.sockets + CHILD_DIR.substring("/dev/socket/".length())
                        + child.name.substring(CHILD_DIR.length());
                LogReaders.forked(pid, uid, inner);
                AppLogs.forked(pid, pkg);
                serveChild(child, inner);
                byte[] end = z.forked.add(inner, pid, uid);
                if (end != null) z.ended(inner, pid, uid, end);
                D.log("system zygote: child zygote " + child.name + " of " + pkg + " uid " + uid + " forked by AOSP's " + (child.nativeOnly ? "native " : "") + "zygote as pid " + inner + ", here " + pid);
                return pid;
            } finally {
                z.forked.answered();
                z.started();
            }
        } catch (Throwable e) {
            D.warn("system zygote: child zygote " + child.name + " of uid " + uid + ": " + android.util.Log.getStackTraceString(e));
            return -1;
        }
    }

    /** the zygote of PKG's sandbox (inet: the network in it) */
    static AppZygote sandboxOf(String pkg, boolean inet) throws Exception {
        android.content.pm.ApplicationInfo ai = SystemServices.ctx.getPackageManager().getApplicationInfo(pkg, 0);
        boolean installed = ai.sourceDir != null && ai.sourceDir.startsWith("/data/app/");
        // A package of the system's partitions (starter app, WebView provider, PackageInstaller ...) starts from the one shared zygote (AppZygote.system); an installed app from its own, with the code of every installed package of the uid (a shared uid has several) as PackageManagerService installed it.
        String[] uidPkgs = installed ? installedOfUid(ai.uid) : null;
        StringBuilder codes = new StringBuilder();
        for (int k = 0; uidPkgs != null && k < uidPkgs.length; k++) {
            String dir = SystemServices.ctx.getPackageManager().getApplicationInfo(uidPkgs[k], 0).sourceDir;
            codes.append(k == 0 ? "" : " ").append(new java.io.File(dir).getParent().substring("/data/app/".length()));
        }
        String code = installed ? codes.toString() : null;
        final String names = installed ? String.join(" ", uidPkgs) : null;
        final String p = pkg; final int u = ai.uid; final boolean n = inet;
        for (int k = 1; ; k++) {
            // a sandbox dies with the thread that started it (parent-death signal): so it runs on one that lives as long as the broker
            AppZygote z = LAUNCHER.submit(() -> installed ? AppZygote.of(p, u, code, names, n) : AppZygote.system()).get();
            // its socket is waited for on the caller's thread, so that sandboxes come up side by side
            try { z.await(); return z; }
            catch (Exception e) {
                z.started();
                z.end("it did not become the app's: " + e);
                if (k == 2) throw new java.io.IOException("no sandbox for " + p + " (log/" + p + ".log says more)", e);   // once more, with another
            }
        }
    }

    /** served until the child zygote or its sandbox ends; then its socket in the sandbox goes too */
    private static void serveChild(Child child, int inner) throws java.io.IOException {
        Server srv = serveChild(child);
        child.z.childEnds.put(inner, () -> {
            D.log("system zygote: child zygote " + child.name + " ended");
            srv.closeAll();
            child.held.close();
            new java.io.File(child.real).delete();
        });
    }

    private static Server serveChild(Child child) throws java.io.IOException {
        new java.io.File(child.name).getParentFile().mkdirs();
        Server srv = new Server(child.name, child.nativeOnly ? android.net.LocalSocket.SOCKET_SEQPACKET : android.net.LocalSocket.SOCKET_STREAM);
        srv.serve("zygote-child", Integer.MAX_VALUE, c -> { if (child.nativeOnly) NativeZygote.connection(c, child); else zygoteConnection(c, child); });
        return srv;
    }

    /** --start-child-zygote: the child's socket is served here at the path ZygoteProcess names (a filesystem socket, since AOSP's abstract one would be open to every process in the host's network namespace); any other name is refused. The pid of its placeholder process, or -1 */
    private static int startChild(List<String> args) {
        Child child = new Child();
        for (String a : args) if (a.startsWith("--zygote-socket=")) child.name = a.substring(16);
        return startChild(child);
    }

    static int startChild(Child child) {
        try {
            child.named();
            if (child.nativeOnly) child.app = SystemServices.ctx.getPackageManager().getApplicationInfo(webViewProvider(), 0);   // (no --preload-app)
            Server srv = serveChild(child);
            Process holder = new ProcessBuilder("/system/bin/sleep", "2147483647").redirectErrorStream(true)
                    .redirectOutput(new java.io.File("/dev/null")).start();
            D.thread("zygote-child-holder", () -> {
                for (;;) try { holder.waitFor(); break; } catch (InterruptedException e) { }
                D.log("system zygote: child zygote " + child.name + " ended");
                srv.closeAll();
            });
            int pid = pid(holder);
            D.log("system zygote: child zygote " + child.name + " served here, placeholder pid " + pid);
            return pid;
        } catch (Throwable e) {
            D.warn("system zygote: child zygote " + child.name + ": " + android.util.Log.getStackTraceString(e));
            return -1;
        }
    }

    /** Android's UNIXProcess has no Process.pid() */
    static int pid(Process p) throws ReflectiveOperationException {
        java.lang.reflect.Field f = p.getClass().getDeclaredField("pid");
        f.setAccessible(true);
        return f.getInt(p);
    }

    /** The shared storage's program ended at lost (nanoTime): the sandboxes started before have dead mounts. Their windows go to the back first, so that every
     *  activity is paused and stopped and has its state kept, as when the user leaves it; then the processes end, and an app comes back as after any end of its process. */
    static void storageLost(long lost) {
        try { DesktopTasks.allToBack("the shared storage starts anew", 3_000); } catch (Throwable e) { D.warn("storage lost: " + android.util.Log.getStackTraceString(e)); }
        AppZygote.endBefore(lost, "the shared storage's mounts ended");
    }
    /** The program that makes the apps' sockets ended (AppNet): the sandboxes started before get none any more, nor another program (a filter keeps its listener). As above. */
    static void networkLost(long lost) {
        try { DesktopTasks.allToBack("the apps' network starts anew", 3_000); } catch (Throwable e) { D.warn("network lost: " + android.util.Log.getStackTraceString(e)); }
        AppZygote.endBefore(lost, "the apps' network ended");
    }

    /** The zygote of one app, in the app's sandbox: made for the first process or kept ahead (ahl sandbox neutral), then the app's (ahl sandbox appzygote). It ends after a grace period without a process or start (no keeping without use); every later start of any kind restarts it. */
    static final class AppZygote {
        private static final java.util.Map<Integer, AppZygote> BY_UID = new java.util.HashMap<>();
        /** Grace before an idle zygote ends: AMS starts an app's processes in short succession (1 s and more), each would otherwise restart the sandbox. */
        static final long GRACE_MS = 10_000;
        private static final java.util.concurrent.ScheduledExecutorService IDLE = java.util.concurrent.Executors.newSingleThreadScheduledExecutor(r -> {
            Thread t = new Thread(r, "zygote-idle"); t.setDaemon(true); return t;
        });
        Process process;
        long pid;
        long zygote;
        private Pid zygoteHeld;
        private int starting;
        private long lastActive;
        private volatile boolean ended;
        private final java.util.Set<String> isolatedServed = java.util.concurrent.ConcurrentHashMap.newKeySet();
        String sockets;   // its /dev/socket/ as seen here
        volatile String socket;    // its zygote's socket itself (held), whatever the app makes of the name
        private android.os.ParcelFileDescriptor held, nativeHeld;   // (the native zygote's)
        private volatile boolean answered;
        android.os.ParcelFileDescriptor dev;
        String isolated;
        String smaps;
        String dns;
        String logdr;
        String jdwp;
        int sandbox;
        String uids;
        private final java.util.Set<Integer> served = new java.util.HashSet<>();
        private What what;   // null: the shared sandbox
        private String packages;
        final Forks forked = new Forks();
        final java.util.Map<Integer, Runnable> childEnds = new java.util.concurrent.ConcurrentHashMap<>();
        android.net.LocalSocket exits;

        /** All that a sandbox gives its app, from PackageManagerService: a process is forked only in one that gives what the app may have now. */
        private static final class What {
            final String code, packages, domain, card; final boolean inet, noData, debuggable;
            What(int uid, String code, String packages, boolean inet) {
                this.code = code; this.packages = packages; this.inet = inet;
                domain = Broker.appDomain(uid); noData = noData(packages); debuggable = debuggable(packages); card = Cards.of(packages);
            }
            /** null: the same; else why the sandbox is not the app's any more */
            String differs(What w) {
                return inet != w.inet || noData != w.noData || debuggable != w.debuggable || !java.util.Objects.equals(domain, w.domain) ? "its app has other rights"
                        : !code.equals(w.code) || !packages.equals(w.packages) ? "its app has other code" : null;
            }
        }

        private long system;         // the pid of the system's sandbox it was started beside
        private ProcessBuilder assigner;   // makes the sandbox its app's; null: it did
        private Exception failed;   // why it is of no use, for whoever else waits for it

        private static long systemPid() {
            AppZygote sys = BY_UID.get(SYSTEM);
            return sys == null ? 0 : sys.pid;
        }

        /** The one sandbox no app has yet (ahl.Reserve), or null */
        private static AppZygote neutral;
        /** The numbers of the sandboxes there are: each has a render server's directory and a cgroup by it. */
        private static final java.util.BitSet NUMBERS = new java.util.BitSet();
        private int number;

        /** One is there or under way; on the launcher's thread, with which it ends */
        static void keepNeutral() {
            LAUNCHER.execute(() -> {
                try { startNeutral(); }
                catch (Throwable e) { D.warn("system zygote: the neutral sandbox: " + android.util.Log.getStackTraceString(e)); }   // the next app's is made at its start
            });
        }
        private static synchronized void startNeutral() throws Exception {
            if (neutral != null && neutral.usable()) return;
            endNeutral("it is of no use");
            if (!SessionEnd.mayStart()) return;
            AppZygote z = neutral = made(false, null);
            D.thread("neutral-sandbox", () -> {
                try { z.await(); }
                catch (Throwable e) { D.warn("system zygote: " + z.name + ": " + e); synchronized (AppZygote.class) { if (neutral == z) endNeutral("it did not start"); } }
            });
        }
        static synchronized void endNeutral(String why) {
            AppZygote z = neutral;
            neutral = null;
            if (z != null) z.endSandbox(why);
        }
        private void endSandbox(String why) {
            process.destroyForcibly();
            if (zygoteHeld != null) zygoteHeld.close();
            Child w = webView;
            if (w != null) w.held.close();
            for (android.os.ParcelFileDescriptor h : new android.os.ParcelFileDescriptor[] {held, nativeHeld}) if (h != null) try { h.close(); } catch (java.io.IOException e) { }
            NUMBERS.clear(number);
            D.log("system zygote: " + name + " ended: " + why);
        }
        private boolean usable() { return process.isAlive() && system == systemPid(); }

        /** A sandbox that is no app's, its zygote starting (ahl sandbox neutral); shared: the kind for the packages of the system's partitions; card: another than the world's (Cards) */
        private static AppZygote made(boolean shared, String card) throws java.io.IOException, ReflectiveOperationException {
            AppZygote z = new AppZygote();
            z.number = NUMBERS.nextClearBit(1);
            z.name = "the neutral sandbox n" + z.number;
            ProcessBuilder pb = new ProcessBuilder(System.getenv("AHL_N") + "/bin/ahl", "sandbox", "neutral", "n" + z.number);
            if (shared) pb.environment().put("AHL_APP_SHARED", "1"); else pb.environment().remove("AHL_APP_SHARED");
            if (card != null) pb.environment().put(Cards.CARD, card);
            // the mount of the system's packages, whose files MediaProvider hands out (storagemount); this one ends with that one's program
            z.system = shared ? 0 : systemPid();
            if (z.system != 0) pb.environment().put("AHL_STORAGE_SYSTEM", systemMount(z.system)); else pb.environment().remove("AHL_STORAGE_SYSTEM");
            pb.redirectErrorStream(true).redirectOutput(ProcessBuilder.Redirect.appendTo(D.logFile("neutral")));
            z.launched = System.nanoTime();
            z.process = pb.start();
            z.pid = pid(z.process);
            NUMBERS.set(z.number);
            return z;
        }
        /** The one there is, else one made now */
        private static AppZygote taken() throws java.io.IOException, ReflectiveOperationException {
            AppZygote z = neutral;
            if (z != null && !z.usable()) { endNeutral("it is of no use"); z = null; }
            neutral = null;
            Reserve.taken();
            return z != null ? z : made(false, null);
        }
        private static String systemMount(long pid) { return "/proc/" + pid + "/root" + System.getenv("AHL_STORAGE").replaceFirst("fuse/sock$", "mnt-" + SYSTEM); }

        /** The sandbox of uid, null: none. One whose storage mount has ended takes no process any more: a start waits until it has ended (storageLost, 7 s at most), with the class' lock given up */
        private static AppZygote present(int uid) throws InterruptedException {
            for (long end = System.nanoTime() + 10_000_000_000L; ; AppZygote.class.wait(50)) {
                AppZygote z = BY_UID.get(uid);
                if (z == null || !StorageProgram.endedAfter(z.since) || System.nanoTime() >= end) return z;
            }
        }

        /** inet: the app's processes are in init's group inet (AMS's --setgroups has AID_INET for an app with INTERNET) */
        static synchronized AppZygote of(String pkg, int uid, String code, String packages, boolean inet) throws Exception {
            AppZygote z = present(uid);
            What what = new What(uid, code, packages, inet);
            // it shows the code it was started with: an update's is at another place
            String why = z == null ? null : !z.process.isAlive() ? "its process had ended" : z.what.differs(what);
            // (one chosen while the app runs is for its next start)
            if (z != null && why == null && !java.util.Objects.equals(what.card, z.what.card) && !z.serves()) why = "its app draws with another graphics card";
            if (z != null && why == null) return z.starting();
            removals();
            if (z != null) { z.end(why); z.process.waitFor(); }
            awaitEnd(uid);   // (else the old one's processes write to the same data for a moment)
            // the sandbox's sockets serve only the processes forked for their uid (Rpc.forked)
            Rpc.checked(uid);
            Broker.serveUid(uid);
            z = what.card != null ? made(false, what.card) : taken();   // (the one kept ready has the world's card)
            z.what = what;
            z.packages = packages;
            z.sandbox = uid;
            try { z.assign(pkg, uid, null); }
            catch (Exception e) { z.endSandbox("nothing to give it: " + e); throw e; }
            BY_UID.put(uid, z);
            if (what.card != null) { CARDS.put(uid, what.card); D.log("system zygote: " + pkg + " draws with the card " + what.card); }
            return z.starting();
        }

        /** The cards of the app uids that have another than the world's */
        private static final java.util.Map<Integer, String> CARDS = new java.util.concurrent.ConcurrentHashMap<>();
        /** ... of a caller of the service manager, also an isolated process of such an app */
        static String cardOf(int uid) {
            if (CARDS.isEmpty()) return null;
            if (!android.os.Process.isIsolated(uid)) return CARDS.get(uid);
            synchronized (AppZygote.class) {
                for (AppZygote z : BY_UID.values()) if (z.isolatedServed.contains(z.isolated + "/" + uid)) return CARDS.get(z.sandbox);
            }
            return null;
        }

        /** A process of its app runs or starts */
        private boolean serves() {
            if (starting > 0) return true;
            for (int[] f : forked.all()) if (StorageProgram.runs(f[0])) return true;
            return false;
        }

        private static boolean removals;

        /** A removed package's zygote ends with it when no package of its uid is left (AMS ends the app's processes, as on a device). */
        private static void removals() {
            if (removals) return;
            removals = true;
            android.content.IntentFilter f = new android.content.IntentFilter(android.content.Intent.ACTION_PACKAGE_REMOVED);
            f.addDataScheme("package");
            SystemServices.ctx.registerReceiverAsUser(new android.content.BroadcastReceiver() {
                @Override public void onReceive(android.content.Context c, android.content.Intent i) {
                    int uid = i.getIntExtra(android.content.Intent.EXTRA_UID, -1);
                    if (i.getBooleanExtra(android.content.Intent.EXTRA_REPLACING, false) || uid < 0) return;
                    if (c.getPackageManager().getPackagesForUid(uid) != null) return;
                    LAUNCHER.execute(() -> end(uid));
                }
            }, android.os.UserHandle.ALL, f, null, null);
        }

        private static synchronized void end(int uid) {
            AppZygote z = BY_UID.get(uid);
            if (z != null) z.end("its package was removed");
        }

        /** All of them are dead before ActivityManager hears of the first: it resumes the next task's activity then, which else runs in a sandbox about to end and loses its kept state. */
        static synchronized void endBefore(long t, String why) {
            List<AppZygote> old = new ArrayList<>(BY_UID.values());
            old.removeIf(z -> z.since - t >= 0);
            killed(old);
            for (AppZygote z : old) z.end(why);
        }

        /** The world ends: the processes of all apps before the broker, whose end their render servers would not outlive (an app that loses its own aborts, and reports a crash at its next start). */
        static synchronized void endWithWorld() {
            long t = System.nanoTime();
            killed(BY_UID.values());
            D.log("system zygote: the apps ended with the world in " + (System.nanoTime() - t) / 1_000_000 + " ms");
        }
        private static void killed(java.util.Collection<AppZygote> all) {
            List<Long> first = new ArrayList<>();
            for (AppZygote z : all) if (z.zygoteHeld != null && z.zygoteHeld.runs()) { first.add(z.zygote); z.zygoteHeld.kill(); }
            gone(first);
        }

        /** Until every process of the sandboxes with these zygotes is gone, 2 s at most: the first process of a pid namespace is a zombie or gone only after all others of it. */
        private static void gone(java.util.Collection<Long> zygotes) { goneBy(zygotes, System.nanoTime() + GONE_NS); }
        private static void goneBy(java.util.Collection<Long> zygotes, long end) {
            boolean left;
            while ((left = zygotes.stream().anyMatch(StorageProgram::runs)) && System.nanoTime() < end)
                try { Thread.sleep(5); } catch (InterruptedException e) { break; }
            if (left) D.warn("system zygote: processes of ended sandboxes still run after " + GONE_NS / 1_000_000 + " ms, not waited for any longer");
        }
        private static final long GONE_NS = 2_000_000_000L;

        /** The sandboxes that ended lately, whoever ended them, by uid: zygote, when */
        private static final java.util.Map<Integer, long[]> ENDED = new java.util.HashMap<>();
        private static void awaitEnd(int uid) {
            long[] e = ENDED.remove(uid);
            if (e != null && System.nanoTime() - e[1] < GONE_NS) goneBy(List.of(e[0]), e[1] + GONE_NS);   // (later the pid may be another's)
        }

        /** The uid whose app the sandbox with that number is (its render server's directory: venus-app-nNUMBER), -1: none's */
        static synchronized int uidOf(String number) {
            for (AppZygote z : BY_UID.values()) if (number.equals("n" + z.number)) return z.sandbox;
            return -1;
        }

        /** The first process of each sandbox of apps that the user installed, with all below it the app's (its render server too) */
        static List<Long> ofUsersApps() {
            java.util.Map<Integer, Long> all = new java.util.HashMap<>();
            synchronized (AppZygote.class) { for (AppZygote z : BY_UID.values()) if (z.uids == null) all.put(z.sandbox, z.pid); }
            android.content.pm.PackageManager pm = SystemServices.ctx.getPackageManager();
            all.keySet().removeIf(uid -> {
                String[] of = pm.getPackagesForUid(uid);
                android.content.pm.ApplicationInfo a = of == null ? null : AppConfig.info(pm, of[0]);
                return a != null && (a.flags & android.content.pm.ApplicationInfo.FLAG_SYSTEM) != 0;
            });
            return new ArrayList<>(all.values());
        }

        private void end(String why) {
            synchronized (AppZygote.class) {
                if (ended) return;
                ended = true;
                Reserve.later();
                BY_UID.remove(sandbox, this);
                String card = CARDS.remove(sandbox);
                if (card != null && !CARDS.containsValue(card)) Hals.endAllocator(card);
                if (uids == null && zygote > 0) ENDED.put(sandbox, new long[] {zygote, System.nanoTime()});
                name = "AOSP's zygote of " + (uids == null ? "uid " + sandbox : "the system's packages");
                endSandbox(why);
                if (exits != null) Server.end(exits);
                if (uids == null) Broker.stopUid(sandbox);
                for (int u : served) Rpc.stop(uids + "/" + u);
                for (String i : isolatedServed) Rpc.stop(i);
                ProcessMemory.stop(smaps);
                if (dns != null) Rpc.stopDns(dns);
                LogReaders.stop(logdr);
                Jdwp.stop(jdwp);
                for (Runnable r : childEnds.values()) r.run();
                childEnds.clear();
            }
        }

        /** a start under way in this sandbox running an app's child zygote: as starting(), unless it ended */
        AppZygote starting(Child child) throws java.io.IOException {
            synchronized (AppZygote.class) {
                if (ended) throw new java.io.IOException("the sandbox of the child zygote " + child.name + " ended");
                return starting();
            }
        }

        /** a start under way: the zygote stays until started() */
        private AppZygote starting() {
            starting++;
            lastActive = android.os.SystemClock.uptimeMillis();
            return this;
        }

        void started() {
            synchronized (AppZygote.class) {
                starting--;
                lastActive = android.os.SystemClock.uptimeMillis();
            }
            idleLater();
            Reserve.later();
        }

        /** a process ended (reportExits): the zygote's end is considered after the grace period */
        private void idleLater() {
            synchronized (AppZygote.class) { lastActive = android.os.SystemClock.uptimeMillis(); }
            IDLE.schedule(this::idle, GRACE_MS, java.util.concurrent.TimeUnit.MILLISECONDS);
        }

        /** Ends when no start is under way, the grace period passed and the zygote has no child left. What the app's processes started themselves ends with the sandbox: on a device ActivityManager kills a process with its cgroup, which has them. */
        private void idle() {
            synchronized (AppZygote.class) {
                if (ended || starting > 0 || BY_UID.get(sandbox) != this) return;
                if (android.os.SystemClock.uptimeMillis() - lastActive < GRACE_MS) return;
                for (int[] f : forked.all()) if (StorageProgram.runs(f[0])) return;
                int left = appProcesses(zygote);
                end("no process of its app left for " + GRACE_MS / 1000 + " s" + (left > 0 ? ", " + left + " it had started end with it" : ""));
            }
        }

        synchronized void serveIsolated(int uid) throws java.io.IOException {
            String path = isolated + "/" + uid;
            Broker.serveAt(path, uid, sandbox, Broker.context(uid));
            isolatedServed.add(path);
        }

        /** an isolated process ended: its uid is no other's here, and neither is its socket */
        private synchronized void isolatedEnded(int uid) {
            for (int[] f : forked.all()) if (f[1] == uid) return;
            String path = isolated + "/" + uid;
            if (isolatedServed.remove(path)) { Rpc.stop(path); new java.io.File(path).delete(); }
        }

        /** The number of the shared sandbox (Rpc.serve): no app's uid. */
        private static final int SYSTEM = 1;
        /** Directory name of the shared sandbox below AHL_APPS: no package's (those have a dot). */
        private static final String SYSTEM_NAME = "sys";

        /** The zygote of the system partitions' packages, one sandbox for all (ahl sandbox appzygote with AHL_APP_SHARED): every package's data of user 0, the network, /data/app read only. Each process has the uid AMS asked for and reaches the broker at that uid's socket (Rpc.checked, Rpc.forked). NAMED DEVIATION: the packages share one mount, pid and network namespace and one kernel uid; what keeps them apart on a device (uid, SELinux domain) does not here. */
        static synchronized AppZygote system() throws Exception {
            AppZygote z = present(SYSTEM);
            if (z != null && z.process.isAlive()) return z.starting();
            if (z != null) z.end("its process had ended");
            z = made(true, null);
            z.sandbox = SYSTEM;
            z.uids = Broker.sockDir + "/" + SYSTEM_NAME + ".uid";
            Rpc.checked(SYSTEM);
            new java.io.File(z.uids).mkdirs();
            // the packages whose data the sandbox shows: those with their code on the system's partitions
            java.io.File list = new java.io.File(Broker.sockDir, SYSTEM_NAME + ".packages");
            StringBuilder names = new StringBuilder();
            for (android.content.pm.ApplicationInfo ai : SystemServices.ctx.getPackageManager().getInstalledApplications(
                    android.content.pm.PackageManager.MATCH_DISABLED_COMPONENTS | android.content.pm.PackageManager.MATCH_UNINSTALLED_PACKAGES))
                if (ai.sourceDir != null && !ai.sourceDir.startsWith("/data/app/")) names.append(ai.packageName).append('\n');
            java.nio.file.Files.write(list.toPath(), names.toString().getBytes(java.nio.charset.StandardCharsets.UTF_8));
            try { z.assign(SYSTEM_NAME, SYSTEM, list.getPath()); }
            catch (Exception e) { z.endSandbox("nothing to give it: " + e); throw e; }
            BY_UID.put(SYSTEM, z);
            return z.starting();
        }

        /** the shared sandbox: the broker socket of a uid in it, listening when this returns */
        synchronized void serve(int uid) throws java.io.IOException {
            if (served.add(uid)) Broker.serveAt(uids + "/" + uid, uid, sandbox, Broker.context(uid));
        }

        private static boolean debuggable(String packages) {
            if (packages == null) return false;
            for (String p : packages.split(" ")) try {
                if ((SystemServices.ctx.getPackageManager().getApplicationInfo(p, 0).flags & android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) != 0) return true;
            } catch (android.content.pm.PackageManager.NameNotFoundException e) { }
            return false;
        }

        /** PackageManager made no data directories for the app (AppDataHelper.shouldHaveAppStorage) */
        private static boolean noData(String packages) {
            if (packages == null || packages.indexOf(' ') >= 0) return false;
            try { return SystemServices.ctx.getPackageManager().getProperty(android.content.pm.PackageManager.PROPERTY_NO_APP_DATA_STORAGE, packages).getBoolean(); }
            catch (android.content.pm.PackageManager.NameNotFoundException e) { return false; }
        }

        /** What makes the sandbox this app's once its zygote listens (await), with all that the app may have, whose sockets are served from here on: ahl sandbox appzygote NAME UID SOCK;
         *  shared: the packages list file, null for an app's own */
        private void assign(String pkg, int uid, String shared) throws Exception {
            if (!SessionEnd.mayStart()) throw new java.io.IOException("the session ends: no sandbox for " + pkg);
            AppZygote z = this;
            boolean inet = shared != null || what.inet;
            if (inet) AppNet.allowed();
            reportExits(pkg, z);
            z.isolated = Broker.sockDir + "/" + (shared != null ? pkg : String.valueOf(uid)) + ".iso";
            new java.io.File(z.isolated).mkdirs();
            ProcessMemory.stop(z.smaps);
            z.smaps = ProcessMemory.serve(shared != null ? pkg : String.valueOf(uid));
            ProcessBuilder pb = new ProcessBuilder(System.getenv("AHL_N") + "/bin/ahl", "sandbox", "appzygote", pkg, String.valueOf(uid),
                    shared != null ? z.uids : Broker.sockDir + "/" + uid + ".sock");
            if (packages != null) pb.environment().put("AHL_APP_PACKAGES", packages); else pb.environment().remove("AHL_APP_PACKAGES");
            if (shared == null && what.noData) pb.environment().put("AHL_APP_NO_DATA", "1"); else pb.environment().remove("AHL_APP_NO_DATA");
            if (inet) pb.environment().put("AHL_APP_NET", "1"); else pb.environment().remove("AHL_APP_NET");
            if (z.smaps != null) pb.environment().put("AHL_APP_SMAPS", z.smaps); else pb.environment().remove("AHL_APP_SMAPS");
            z.dns = Broker.sockDir + "/" + (shared != null ? pkg : String.valueOf(uid)) + ".dns";
            if (inet && Rpc.serveDns(z.dns)) pb.environment().put("AHL_APP_DNS", z.dns); else { pb.environment().remove("AHL_APP_DNS"); z.dns = null; }
            LogReaders.stop(z.logdr);
            z.logdr = LogReaders.serve(shared != null ? pkg : String.valueOf(uid), shared != null ? -1 : uid);
            if (z.logdr != null) pb.environment().put("AHL_APP_LOGDR", z.logdr); else pb.environment().remove("AHL_APP_LOGDR");
            // the debug way (Jdwp) exists only in the sandbox of an app with android:debuggable
            Jdwp.stop(z.jdwp);
            z.jdwp = shared == null && what.debuggable ? Jdwp.serve(String.valueOf(uid)) : null;
            if (z.jdwp != null) pb.environment().put("AHL_APP_JDWP", z.jdwp); else pb.environment().remove("AHL_APP_JDWP");
            if (shared != null) pb.environment().put("AHL_APP_SHARED", shared); else pb.environment().remove("AHL_APP_SHARED");
            // the SELinux domain of the app (Broker.appDomain): its view of the property area (ahl sandbox)
            String domain = shared != null ? null : what.domain;
            if (domain != null) pb.environment().put("AHL_APP_DOMAIN", domain); else pb.environment().remove("AHL_APP_DOMAIN");
            pb.redirectErrorStream(true).redirectOutput(ProcessBuilder.Redirect.appendTo(D.logFile(pkg)));
            z.since = System.nanoTime();
            app = shared != null ? "the system's packages" : pkg + " uid " + uid;
            assigner = pb;
        }
        private String app;
        private long launched, since;
        private String name;

        private static final int START_S = 60;   // a slow machine takes more than 15 s

        /** Until the zygote listens; each caller waits here, none with the lock of all sandboxes */
        synchronized void await() throws Exception {
            if (failed != null) throw new java.io.IOException(failed.getMessage(), failed);
            try { ready(); } catch (Exception e) { failed = e; throw e; }
        }
        private void ready() throws Exception {
            for (long end = System.nanoTime() + START_S * 1000000000L; System.nanoTime() < end && socket == null && process.isAlive(); ) {
                long zp = descendant(pid, "zygote64");
                String s = "/proc/" + zp + "/root/dev/socket/zygote";
                if (zp > 0 && new java.io.File(s).exists()) {
                    Pid p = Pid.of((int) zp);
                    try { hold(s); }   // (still there: it is that one)
                    catch (java.io.IOException | android.system.ErrnoException e) { if (p != null) p.close(); throw e; }
                    zygoteHeld = p; zygote = zp;
                    break;
                }
                Thread.sleep(20);
            }
            if (socket == null) {
                boolean alive = process.isAlive();
                process.destroyForcibly();
                throw new java.io.IOException("AOSP's zygote of " + name + " did not start (" + (alive ? "no socket in " + START_S + " s" : "it ended") + ")");
            }
            if (launched != 0) D.log("system zygote: " + name + ": its zygote's socket " + D.ms(launched) + " ms after its start");
            launched = 0;
            if (assigner == null) return;
            long t0 = System.nanoTime();
            assigner.environment().put("AHL_APP_INTO", pid + " " + zygote + " n" + number);
            Process p = assigner.start();
            // (Process.waitFor with a time looks every 100 ms)
            java.util.concurrent.ScheduledFuture<?> late = IDLE.schedule(p::destroyForcibly, START_S, java.util.concurrent.TimeUnit.SECONDS);
            try { p.waitFor(); } finally { late.cancel(false); p.destroyForcibly(); }
            assigner = null;
            if (p.exitValue() != 0) throw new java.io.IOException(name + " did not become that of " + app + ": status " + p.exitValue());
            D.log("system zygote: AOSP's zygote of " + app + ": " + name + " is its since " + D.ms(t0) + " ms");
            name = app;
        }

        /** The socket at path before any code of the app runs: later connections go to it by its descriptor */
        private void hold(String path) throws java.io.IOException, android.system.ErrnoException {
            sockets = path.substring(0, path.length() - "zygote".length());
            nativeHeld = heldAt(sockets + "zygote_next");
            held = heldAt(path);
            socket = "/proc/self/fd/" + held.getFd();
        }
        private static android.os.ParcelFileDescriptor heldAt(String path) throws java.io.IOException, android.system.ErrnoException {
            java.io.FileDescriptor f = android.system.Os.open(path, O_PATH | android.system.OsConstants.O_NOFOLLOW | android.system.OsConstants.O_CLOEXEC, 0);
            try { return android.os.ParcelFileDescriptor.dup(f); } finally { android.system.Os.close(f); }
        }
        private static final int O_PATH = 010000000;

        /** AOSP's zygote reports each child's end (pid, uid, wait status) to system_server's /data/system/unsolzygotesocket for ApplicationExitInfo. In the sandbox that path is a broker socket; the report goes on with the pid and uid AMS knows (AppExitInfoTracker needs both), since the kernel's si_uid is the Android uid only where the sandbox maps it (not in the shared sandbox, for isolated processes). A pid not forked for AMS by this zygote is dropped. */
        private static void reportExits(String pkg, AppZygote z) {
            String sandboxDir = z.packages != null && z.packages.indexOf(' ') >= 0 ? "uid-" + z.sandbox : pkg;
            java.io.File root = new java.io.File(System.getenv("AHL_APPS"), sandboxDir + "/root");
            android.net.LocalSocket s = new android.net.LocalSocket(android.net.LocalSocket.SOCKET_DGRAM);
            root.mkdirs();
            try (HeldDir r = HeldDir.at(root.toPath())) {
                if (r == null) throw new java.io.IOException(root + ": no directory");
                if (r.isLink("system")) r.remove("system");   // the app's
                try (HeldDir d = r.make("system")) {
                    if (d == null) throw new java.io.IOException(root + "/system: no directory");
                    String path = d.path("unsolzygotesocket");   // a short path for the socket (108 bytes)
                    new java.io.File(path).delete();
                    s.bind(new android.net.LocalSocketAddress(path, android.net.LocalSocketAddress.Namespace.FILESYSTEM));
                }
            } catch (java.io.IOException e) { D.warn("system zygote: ends of " + pkg + "'s processes not reported: " + e); return; }
            z.exits = s;
            Thread t = new Thread(() -> {
                byte[] b = new byte[16];   // UnsolicitedZygoteMessageSigChld: type, pid, uid, status (native ints)
                try {
                    java.io.InputStream in = s.getInputStream();
                    for (;;) {
                        int n = in.read(b);
                        if (n < 0) return;
                        if (n != b.length) continue;
                        z.idleLater();
                        int inner = java.nio.ByteBuffer.wrap(b).order(java.nio.ByteOrder.nativeOrder()).getInt(4);
                        int[] here = z.forked.ended(inner, b);
                        if (here != null) z.ended(inner, here[0], here[1], b);
                    }
                } catch (java.io.IOException e) { }
            }, "zygote ends " + pkg);
            t.setDaemon(true);
            t.start();
        }

        /** The process inner, pid here, that was forked for ActivityManager has ended: the zygote's report goes on to it */
        private void ended(int inner, int pid, int uid, byte[] report) {
            Runnable ce = childEnds.remove(inner);
            if (ce != null) ce.run();
            Rpc.forked(pid, -1);
            Rpc.endSessions(null, pid);
            java.nio.ByteBuffer.wrap(report).order(java.nio.ByteOrder.nativeOrder()).putInt(4, pid).putInt(8, uid);
            try (android.net.LocalSocket out = new android.net.LocalSocket(android.net.LocalSocket.SOCKET_DGRAM)) {
                out.connect(new android.net.LocalSocketAddress("/data/system/unsolzygotesocket", android.net.LocalSocketAddress.Namespace.FILESYSTEM));
                out.getOutputStream().write(report);
            } catch (java.io.IOException e) { D.warn("system zygote: end of pid " + pid + " not reported: " + e); }
            if (android.os.Process.isIsolated(uid)) isolatedEnded(uid);
        }

        /** ZygoteProcess' request on a connection of its own: the pid in the app's pid namespace, or -1 */
        int fork(List<String> args) throws java.io.IOException {
            tellExemptions();
            return fork(socket, zygote, args);
        }

        private List<String> told = List.of();   // the exemptions its zygote has; a new one: none

        private synchronized void tellExemptions() throws java.io.IOException {
            List<String> now = exemptions;
            if (now.equals(told)) return;
            List<String> args = new ArrayList<>(now);
            args.add(0, EXEMPTIONS);
            int status = answer(socket, zygote, args, 4);
            if (status != 0) throw new java.io.IOException("exemptions of hidden APIs: the zygote answered " + status);
            told = now;
        }

        int fork(String path, long peer, List<String> args) throws java.io.IOException {
            return answer(path, peer, args, 5);   // the pid, whether a wrapper runs
        }

        /** Its first answer comes after its preload; from then on it answers in milliseconds. One that does not is no use to its app, and AMS waits for it with every other start: its sandbox ends. */
        private static final int FIRST_MS = START_S * 1000, ANSWER_MS = 10_000;

        /** the number in the answer, bytes long, of the zygote with the pid peer (as seen here) to args at path */
        private int answer(String path, long peer, List<String> args, int bytes) throws java.io.IOException {
            try (android.os.ParcelFileDescriptor c = connect(path, peer, false, answered && uids == null ? ANSWER_MS : FIRST_MS)) {
                try {
                    StringBuilder m = new StringBuilder().append(args.size()).append('\n');
                    for (String a : args) m.append(a).append('\n');
                    byte[] w = m.toString().getBytes(java.nio.charset.StandardCharsets.UTF_8), r = new byte[bytes];
                    for (int at = 0; at < w.length; ) at += android.system.Os.write(c.getFileDescriptor(), w, at, w.length - at);
                    for (int at = 0, n; at < bytes; at += n)
                        if ((n = android.system.Os.read(c.getFileDescriptor(), r, at, bytes - at)) <= 0) throw new java.io.EOFException();
                    answered = true;
                    return java.nio.ByteBuffer.wrap(r).getInt();
                } catch (java.io.IOException | android.system.ErrnoException e) {
                    if (uids == null) end("no answer of its zygote: " + e);
                    throw new java.io.IOException(e);
                }
            }
        }

        /** The native zygote preloads nothing; its child zygotes load the app's library before their first answer. ActivityManager waits with every other start meanwhile. */
        private static final int CHILD_FIRST_MS = 20_000, NATIVE_REST_MS = 30_000;
        private volatile long nativeRests;   // uptime until which it is not asked: it did not answer

        /** a message to the sandbox' native zygote (child: to that child zygote of it), which starts with the first one (jni/appzygote_device.c): its answer. The socket is the held one, so whoever listens there is that service.
         *  One that does not answer in time is killed: the native zygote starts anew with the next request, which fails at once for a while */
        byte[] askNative(byte[] message, Child child) throws java.io.IOException {
            if (child == null && android.os.SystemClock.uptimeMillis() < nativeRests) throw new java.io.IOException("the native zygote did not answer a moment ago");
            try (android.os.ParcelFileDescriptor c = child == null ? connect("/proc/self/fd/" + nativeHeld.getFd(), 0, true, ANSWER_MS)
                    : connect(child.real, child.pid, true, child.answered ? ANSWER_MS : CHILD_FIRST_MS)) {
                android.system.Os.write(c.getFileDescriptor(), message, 0, message.length);
                byte[] r = new byte[NativeZygote.MAX];
                r = java.util.Arrays.copyOf(r, android.system.Os.read(c.getFileDescriptor(), r, 0, r.length));
                if (child != null) child.answered = true;
                return r;
            } catch (android.system.ErrnoException e) {
                if (e.errno == android.system.OsConstants.EAGAIN) silent(child);
                throw new java.io.IOException(e);
            }
        }
        private void silent(Child child) {
            long p = child != null ? child.pid : nativeZygote();
            if (child == null) nativeRests = android.os.SystemClock.uptimeMillis() + NATIVE_REST_MS;
            D.warn("system zygote: the native " + (child != null ? "child zygote " + child.name : "zygote") + " of " + name + ", pid " + p + ", does not answer: killed");
            if (child != null) child.held.kill();
            else if (p > 0) try { android.system.Os.kill((int) p, android.system.OsConstants.SIGKILL); } catch (android.system.ErrnoException e) { }
        }
        /** The program itself, the child of the process that waits for its start; -1: it does not run */
        private long nativeZygote() {
            for (java.io.File d : new java.io.File("/proc").listFiles()) {
                if (!d.getName().matches("[0-9]+")) continue;
                long p = Long.parseLong(d.getName()), up = parent(p);
                if (up > 1 && comm(up).equals(NATIVE_INIT) && !comm(p).equals(NATIVE_INIT)) for (long a = up; a > 1; a = parent(a)) if (a == zygote) return p;
            }
            return -1;
        }

        private volatile Child webView;
        private final Object webViewLock = new Object();
        /** This sandbox' own native WebView zygote, forked with ActivityManager's request for the one of the device (of) and confined as an app's (jni/appzygote_device.c). It has the WebView's library for the renderers of this app and ends with the sandbox. */
        Child webView(Child of) throws java.io.IOException {
            synchronized (webViewLock) {
                if (webView != null && webView.name.equals(of.name) && webView.held.runs()) return webView;
                if (webView != null) { webView.held.kill(); webView.held.close(); }   // another WebView's
                webView = null;
                Child c = new Child();
                c.name = of.name;
                c.nativeOnly = true;
                c.app = of.app;
                c.z = this;
                c.real = sockets + CHILD_DIR.substring("/dev/socket/".length()) + of.name.substring(CHILD_DIR.length());
                new java.io.File(c.real).delete();
                int inner = NativeZygote.pid(askNative(of.message, null));
                c.held = inner > 0 ? held(pid, inner) : null;
                if (c.held == null) throw new java.io.IOException("the native zygote answered " + inner + " for the WebView zygote");
                c.pid = c.held.number;
                D.log("system zygote: WebView zygote of the sandbox of " + (uids == null ? "uid " + sandbox : "the system's packages") + ", pid " + inner + ", here " + c.pid);
                webView = c;
                if (ended) c.held.close();   // (its sandbox meanwhile, and it with that)
                return c;
            }
        }

        /** a connection to the zygote peer (0: whoever listens) at path, by packets or as a stream, each step of it at most ms; one binding just now (an app's child zygote after its fork) is waited for, up to 10 s */
        private static android.os.ParcelFileDescriptor connect(String path, long peer, boolean packets, int ms) throws java.io.IOException {
            for (int i = 0; ; i++) {
                int c = Rpc.connectTo(path, (int) peer, packets, ms);
                if (c >= 0) return android.os.ParcelFileDescriptor.adoptFd(c);
                if (i == 200 || c == -android.system.OsConstants.EAGAIN || c == -android.system.OsConstants.EPERM)
                    throw new java.io.IOException("the zygote " + peer + " at " + path + ": " + android.system.Os.strerror(-c));
                android.os.SystemClock.sleep(50);
            }
        }
    }

    /** How many processes there are in the sandbox of the zygote, its first one, which all others come from; not counted is the one that waits for a start of the native zygote. */
    static int appProcesses(long zygote) {
        java.util.Map<Long, Long> parent = new java.util.HashMap<>();
        for (java.io.File d : new java.io.File("/proc").listFiles()) {
            if (!d.getName().matches("[0-9]+")) continue;
            try {
                long ppid = -1; String name = "";
                for (String l : java.nio.file.Files.readAllLines(new java.io.File(d, "status").toPath())) {
                    if (l.startsWith("Name:")) name = l.substring(5).trim();
                    else if (l.startsWith("PPid:")) { ppid = Long.parseLong(l.substring(5).trim()); break; }
                }
                if (!name.equals(NATIVE_INIT)) parent.put(Long.parseLong(d.getName()), ppid);
            } catch (java.io.IOException | RuntimeException e) { }
        }
        int n = 0;
        for (long p : parent.keySet()) for (Long a = parent.get(p); a != null; a = parent.get(a)) if (a == zygote) { n++; break; }
        return n;
    }

    private static long descendant(long ancestor, String name) {
        for (java.io.File d : new java.io.File("/proc").listFiles()) {
            if (!d.getName().matches("[0-9]+")) continue;
            try {
                byte[] b = java.nio.file.Files.readAllBytes(new java.io.File(d, "cmdline").toPath());
                if (!new String(b, java.nio.charset.StandardCharsets.UTF_8).startsWith(name)) continue;
            } catch (java.io.IOException e) { continue; }
            long me = Long.parseLong(d.getName());
            for (long p = parent(me); p > 1; p = parent(p)) if (p == ancestor) return me;
        }
        return -1;
    }

    private static final String NATIVE_INIT = "zygote_next-ini";   // (15 characters of its name)
    private static String comm(long pid) {
        try { return java.nio.file.Files.readString(java.nio.file.Paths.get("/proc/" + pid + "/comm")).trim(); } catch (java.io.IOException e) { return ""; }
    }

    /** The process inner of the sandbox, null: it has ended */
    private static Pid held(long sandbox, int inner) throws java.io.IOException {
        int n = outerPid(sandbox, inner);
        Pid p = n > 0 ? Pid.of(n) : null;
        if (p == null || outerPid(sandbox, inner) == n) return p;
        p.close();   // the number was another's by then
        return null;
    }

    private static int outerPid(long zygote, int inner) throws java.io.IOException {
        for (java.io.File d : new java.io.File("/proc").listFiles()) {
            if (!d.getName().matches("[0-9]+")) continue;
            String ns = null; long ppid = -1;
            try {
                for (String l : java.nio.file.Files.readAllLines(new java.io.File(d, "status").toPath())) {
                    if (l.startsWith("NSpid:")) ns = l.substring(6).trim();
                    else if (l.startsWith("PPid:")) ppid = Long.parseLong(l.substring(5).trim());
                }
            } catch (java.io.IOException e) { continue; }
            String[] n = ns == null ? new String[0] : ns.split("\\s+");
            if (n.length < 2 || !n[n.length - 1].equals(String.valueOf(inner))) continue;
            for (long p = ppid; p > 1; p = parent(p)) if (p == zygote) return Integer.parseInt(d.getName());
        }
        return -1;
    }

    private static long parent(long pid) {
        try {
            for (String l : java.nio.file.Files.readAllLines(java.nio.file.Paths.get("/proc/" + pid + "/status")))
                if (l.startsWith("PPid:")) return Long.parseLong(l.substring(5).trim());
        } catch (java.io.IOException e) { }
        return -1;
    }
}

package ahl;

import java.util.ArrayList;
import java.util.List;

/**
 * The sockets AOSP's ActivityManagerService talks to on a device, served by the device-ART broker (AHL draft 7.1 §4):
 * <ul>
 * <li>/dev/socket/zygote (ZygoteProcess' protocol): the ABI list, boot completed and the other settings answered; a process
 * start of an app is handed on to the app's own zygote: AOSP's, unchanged, in the device ART, in the app's sandbox (AppZygote,
 * box.sh appzygote, AHL draft 7.2 §3), with the package as the unchanged PackageManagerService installed it; the answer is
 * the pid as this process sees it. The packages of the system's partitions (the WebView provider's own process, AOSP's
 * PackageInstaller and PermissionController with their dialogs, the starter app ...) start as on a device from one
 * zygote: AOSP's, in one sandbox they share (AppZygote.system), each process under the uid ActivityManagerService
 * names, with the broker socket of that uid.</li>
 * <li>the WebView zygote (WebViewZygote: ZygoteProcess.startChildZygote, a child zygote with its own socket, a filesystem
 * socket of the world here (aosp/patches frameworks-base-0017, startChild),
 * uids of the isolated range): AOSP forks the WebView's renderers from it (isolated services of the provider
 * that run for the calling app: BIND_EXTERNAL_SERVICE, --package-name). A renderer belongs into the calling app's sandbox
 * (AHL draft 7.2 §3, §6), and one child zygote serves every app; so the child zygote is served here, without a process of
 * its own (its pid is that of a placeholder the system may end: WebViewZygote kills it when the provider changes, which
 * closes its socket), and each renderer start is handed on to the calling app's zygote (AOSP's, as above): an isolated
 * process of that app, with a broker socket of its isolated uid and under Landlock (libahl_d_appzygote).</li>
 * </ul>
 */
final class SystemZygote {
    private static android.net.LocalSocket zygote;   // kept: its descriptor is the listening socket's

    static void serveZygote() throws java.io.IOException {
        android.net.LocalSocket l = zygote = new android.net.LocalSocket(android.net.LocalSocket.SOCKET_STREAM);
        l.bind(new android.net.LocalSocketAddress("/dev/socket/zygote", android.net.LocalSocketAddress.Namespace.FILESYSTEM));
        android.net.LocalServerSocket srv = new android.net.LocalServerSocket(l.getFileDescriptor());
        daemon("zygote", () -> {
            for (;;) try {
                android.net.LocalSocket c = srv.accept();
                daemon("zygote-connection", () -> zygoteConnection(c, null));
            } catch (java.io.IOException e) { D.log("system zygote: accept: " + e); return; }
        });
    }

    private static void daemon(String name, Runnable r) {
        Thread t = new Thread(r, name);
        t.setDaemon(true);
        t.start();
    }

    /** one connection of ZygoteProcess: commands "argc\nargs..." (ZygoteConnection/ZygoteArguments); child: of a child
     *  zygote (null: of /dev/socket/zygote) */
    private static void zygoteConnection(android.net.LocalSocket c, Child child) {
        try (android.net.LocalSocket s = c;
                java.io.BufferedReader r = new java.io.BufferedReader(new java.io.InputStreamReader(c.getInputStream()));
                java.io.DataOutputStream o = new java.io.DataOutputStream(c.getOutputStream())) {
            for (String n; (n = r.readLine()) != null; ) {
                List<String> args = new ArrayList<>();
                for (int i = Integer.parseInt(n.trim()); i > 0; i--) args.add(r.readLine());
                if (args.contains("--query-abi-list")) {
                    // as AOSP's 64-bit zygote answers (app_main.cpp: ro.product.cpu.abilist64): with the native bridge's ABI
                    byte[] b = String.join(",", android.os.Build.SUPPORTED_64_BIT_ABIS).getBytes(java.nio.charset.StandardCharsets.US_ASCII);
                    o.writeInt(b.length);
                    o.write(b);
                } else if (child != null && args.contains("--preload-app")) {
                    // the app the child zygote forks for (WebViewZygote: the provider), its ApplicationInfo as a parcel in base64
                    byte[] b = java.util.Base64.getDecoder().decode(args.get(args.indexOf("--preload-app") + 1));
                    android.os.Parcel pa = android.os.Parcel.obtain();
                    pa.unmarshall(b, 0, b.length); pa.setDataPosition(0);
                    child.app = android.content.pm.ApplicationInfo.CREATOR.createFromParcel(pa);
                    pa.recycle();
                    D.log("system zygote: child zygote " + child.name + " for " + child.app.packageName);
                    // an app's child zygote preloads the app's code itself (AppZygoteInit: ZygotePreload), its answer
                    o.writeInt(child.real != null ? child.preload(args) : 0);   // preloaded
                } else if (args.stream().anyMatch(x -> x.startsWith("--setuid="))) {
                    o.writeInt(child != null ? start(args, child) : !args.contains("--start-child-zygote") ? start(args, null)
                            : args.contains(APP_ZYGOTE_INIT) ? startAppChild(args) : startChild(args));
                    o.writeBoolean(false);   // usingWrapper
                } else {
                    o.writeInt(0);   // the settings commands (boot completed, API deny list, ...): accepted
                }
                o.flush();
            }
        } catch (java.io.IOException | RuntimeException e) { D.log("system zygote: connection: " + e); }
    }

    /** What confines an isolated process with this kernel (libahl_d_appzygote isolate(), jni/seal.h): "full: ..." or
     *  "reduced: ..." with what is not confined. Isolated processes start in either case (AHL draft 8.3 §6.3). */
    static native String nIsolatedProtection();

    /** What an app's sandbox reads of /sys with this kernel (libahl_d_appzygote, jni/seal.h seal_sys_view): "device: ..."
     *  (what an app domain reads on a device) or "reduced: ..." (a kernel without Landlock ABI 2: in a Flatpak the
     *  machine's). Apps start in either case (AHL draft 8.3 §6.3). */
    static native String nSysView();

    /** The self-test's reports (the starter app shows them): ro.ahl.isolated_protection and ro.ahl.sys_view, set once at boot. */
    static void reportProtection() {
        String p = nIsolatedProtection(), v = nSysView();
        android.os.SystemProperties.set("ro.ahl.isolated_protection", p);
        android.os.SystemProperties.set("ro.ahl.sys_view", v);
        D.log("system zygote: isolated processes: " + p);
        D.log("system zygote: an app's /sys: " + v);
    }

    /** the pid of the started process (as this process sees it), or -1 */
    private static final java.util.concurrent.ExecutorService LAUNCHER = java.util.concurrent.Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "system-zygote-launcher"); t.setDaemon(true); return t;
    });

    /** a process of an app (child null), or a renderer of the child zygote child: an isolated process of the calling app */
    private static int start(List<String> args, Child child) {
        try {
            int uid = -1; long seq = -1; String nice = null, pkg = null; boolean inet = false;
            for (String a : args) {
                if (a.startsWith("--setuid=")) uid = Integer.parseInt(a.substring(9));
                else if (a.startsWith("--setgroups=")) inet = java.util.Arrays.asList(a.substring(12).split(",")).contains("3003");   // AID_INET: INTERNET
                else if (a.startsWith("--nice-name=")) nice = a.substring(12);
                else if (a.startsWith("--package-name=")) pkg = a.substring(15);
                else if (a.startsWith("seq=")) seq = Long.parseLong(a.substring(4));
            }
            if (pkg == null) pkg = nice;
            long t0 = System.nanoTime();
            if (child != null) {
                if (child.app == null) throw new IllegalStateException("child zygote " + child.name + " not preloaded");
                if (!android.os.Process.isIsolated(uid)) throw new IllegalArgumentException("uid " + uid + " is not isolated");
            }
            // Not started: the WebView provider's relro file creator (relroRefused).
            if (nice != null && nice.startsWith("WebViewLoader-")) {
                relroRefused(nice);
                D.log("system zygote: start of " + nice + " (uid " + uid + ") refused: no relro file here");
                return -1;
            }
            // an app's child zygote (startAppChild) forks in the sandbox it runs in; a renderer of the WebView zygote in its
            // app's (with the app's network)
            AppZygote z = child != null && child.z != null ? child.z.starting(child) : sandboxOf(pkg, inet || child != null && appInet(pkg));
            try {
                return fork(z, args, child, uid, seq, nice, pkg, t0);
            } finally {
                z.started();   // its end is considered again (AppZygote.idle)
            }
        } catch (Throwable e) {
            D.log("system zygote: start " + args + ": " + android.util.Log.getStackTraceString(e));
            return -1;
        }
    }

    /** the start of a process by z (start): the pid here, or -1 */
    private static int fork(AppZygote z, List<String> args, Child child, int uid, long seq, String nice, String pkg, long t0) throws Exception {
        // an isolated process' way to the broker, a socket of its isolated uid: a renderer of the WebView zygote, and an
        // isolated service of the app itself (android:isolatedProcess, started through the zygote's main socket); the
        // broker knows it by the socket as that uid, as a device knows it by its uid (libahl_d_appzygote isolate())
        if (android.os.Process.isIsolated(uid)) z.serveIsolated(uid);
        else if (z.uids != null) z.serve(uid);   // the shared sandbox: the socket of this process' uid
        // the request as ActivityManagerService made it, without what the app's sandbox does instead: the shared storage
        // (MountEmulatedStorage bind-mounts /mnt/user/N; box.sh gives the app its storage view)
        List<String> fwd = new ArrayList<>();
        for (String a : args) if (!a.startsWith("--mount-external-")) fwd.add(a);
        // the new process may connect to the broker before its pid is known here: its connection waits for the record
        // while this fork is on its way (Rpc.forking)
        final long forking = Rpc.forking();
        int inner, pid;
        try {
            inner = child != null && child.real != null ? AppZygote.fork(child.real, fwd) : z.fork(fwd);
            if (inner <= 0) { D.log("system zygote: " + nice + " uid " + uid + " seq " + seq + ": the app's " + (child != null && child.real != null ? "child " : "") + "zygote answered " + inner); return -1; }
            // the zygote reports the pid in the app's own pid namespace; AMS needs the one Binder.getCallingPid gives here
            pid = outerPid(z.pid, inner);
            Rpc.forked(pid, uid);   // whose socket this process may open (Rpc.checked: every sandbox)
        } finally {
            Rpc.forkEnded(forking);
        }
        z.forked.put(inner, new int[] {pid, uid});   // for its exit status (reportExits)
        AppLogs.forked(pid, pkg);
        D.log("system zygote: " + nice + (child != null ? " isolated uid " + uid + " of " + pkg + " (code " + child.app.packageName + ")" : " uid " + uid)
                + " seq " + seq + " forked by AOSP's " + (child != null && child.real != null ? "child zygote of the app" : "zygote") + " as pid " + inner + ", here " + pid + " (" + D.ms(t0) + " ms)");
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
            } catch (android.content.pm.PackageManager.NameNotFoundException e) { /* removed meanwhile */ }
        }
        java.util.Collections.sort(r);
        return r.toArray(new String[0]);
    }

    private static boolean appInet(String pkg) {
        return SystemServices.ctx.getPackageManager().checkPermission(android.Manifest.permission.INTERNET, pkg) == android.content.pm.PackageManager.PERMISSION_GRANTED;
    }

    /**
     * The WebView provider's relro file creator (WebViewLibraryLoader.createRelroFile: an isolated process of the system,
     * uid 1037) is not started. A relro file shares the provider's relocated pages between processes that load the library
     * at the address one zygote reserved for it (WebViewFactory.prepareWebViewInZygote); here every app has a zygote of its
     * own, each reserving at another address, so no app's pages would match the file. As the creator's crash handler does
     * ("Proceeding without"), the update service is told it finished; else every app's WebViewFactory waits 1 s for it
     * (WebViewUpdateServiceImpl2.waitForAndGetProvider). Apps then load the library without it, as AOSP does when the file
     * is missing (WebViewLibraryLoader.loadNativeLibrary).
     */
    private static void relroRefused(String nice) {
        daemon("relro-refused", () -> {
            try {
                android.webkit.IWebViewUpdateService.Stub.asInterface(android.os.ServiceManager.getService("webviewupdate")).notifyRelroCreationCompleted();
                D.log("system zygote: " + nice + " not started, the WebView provider loads without a relro file");
            } catch (android.os.RemoteException e) { D.log("system zygote: " + nice + ": " + e); }
        });
    }

    /** the package of the WebView provider WebViewUpdateService names, or null */
    private static String webViewProvider() {
        try {
            android.content.pm.PackageInfo pi = android.webkit.IWebViewUpdateService.Stub.asInterface(
                    android.os.ServiceManager.getService("webviewupdate")).getCurrentWebViewPackage();
            return pi == null ? null : pi.packageName;
        } catch (Throwable e) {
            D.log("system zygote: WebView provider: " + e);
            return null;
        }
    }

    private static final String CHILD_DIR = "/dev/socket/zygote_child/";

    /** the program of an app's child zygote (AppZygote: android:useAppZygote) */
    private static final String APP_ZYGOTE_INIT = "com.android.internal.os.AppZygoteInit";

    /** a child zygote (ZygoteProcess.startChildZygote): its socket and the app it was preloaded with; for an app's
     *  (startAppChild) the sandbox it runs in and its own socket there, seen from here */
    private static final class Child {
        String name;
        volatile android.content.pm.ApplicationInfo app;
        AppZygote z;
        String real;
        // kept while the child zygote lives: its descriptor is the listening socket's. A collected LocalSocket closes it
        // (LocalSocketImpl.finalize): the WebView zygote's connections were refused then, WebViewZygote waited 60 s for its
        // socket under its lock and no renderer started (an app's WebView not drawn: JW Library's cold start, pendency G1)
        android.net.LocalSocket socket;

        /** --preload-app handed on to the child zygote: its answer */
        int preload(List<String> args) throws java.io.IOException {
            try (android.net.LocalSocket c = AppZygote.connect(real)) {
                AppZygote.send(c, args);
                return new java.io.DataInputStream(c.getInputStream()).readInt();
            }
        }
    }

    /** --start-child-zygote of an app (ProcessList: AppZygote for a service with android:useAppZygote, AppZygoteInit): as on
     *  a device AOSP's zygote of the app forks it, here in the app's sandbox, with the request as ActivityManagerService made
     *  it; it binds the socket ZygoteProcess names at the same path in the sandbox (/dev/socket/zygote_child/UUID,
     *  frameworks-base-0017), preloads the app's code (ZygotePreload.doPreload) and forks the app's isolated processes of
     *  that service, confined from its specialization on as an app_zygote is on a device (libahl_d_appzygote: seinfo
     *  app_zygote; what an isolated process has is never more). The socket ZygoteProcess connects to is served here, as the
     *  WebView zygote's, and hands each request on to the child zygote's own (Child.real): a start's pid is the one here.
     *  Its pid here (Process.killProcess ends it), or -1. Its end (the sandbox' zygote reports it) closes the socket here. No
     *  broker socket of the app's uid serves it (it never uses binder) */
    private static int startAppChild(List<String> args) {
        try {
            Child child = new Child();
            int uid = -1;
            for (String a : args) {
                if (a.startsWith("--zygote-socket=")) child.name = a.substring(16);
                else if (a.startsWith("--setuid=")) uid = Integer.parseInt(a.substring(9));
            }
            if (child.name == null || !child.name.matches(CHILD_DIR + "[0-9a-f-]{36}"))
                throw new IllegalArgumentException("child zygote socket " + child.name + ": not " + CHILD_DIR + "UUID");
            if (android.os.Process.isIsolated(uid) || uid < android.os.Process.FIRST_APPLICATION_UID)
                throw new IllegalArgumentException("uid " + uid + " is not an app's");
            // the app of the uid (ProcessList: the uid of the package that defines the service), in its sandbox as for
            // its processes (start)
            String[] uidPkgs = installedOfUid(uid);
            String[] all = SystemServices.ctx.getPackageManager().getPackagesForUid(uid);
            String pkg = uidPkgs.length > 0 ? uidPkgs[0] : all != null && all.length > 0 ? all[0] : null;
            if (pkg == null) throw new IllegalArgumentException("uid " + uid + ": no package");
            final AppZygote z = sandboxOf(pkg, appInet(pkg));
            try {
                // without what the sandbox does instead: ZygoteProcess.startChildZygote asks to hide every app's data
                // (--bind-mount-data-dirs without packages: Zygote isolateAppData, a tmpfs over /data/data and
                // /data/user_de, isolateJitProfile one over the profiles), which no sandbox may mount; the child
                // zygote's confinement leaves it none of its app's data to read (libahl_d_appzygote), and the sandbox
                // shows no other app's
                List<String> fwd = new ArrayList<>();
                for (String a : args) if (!a.startsWith("--mount-external-") && !a.equals("--bind-mount-data-dirs")) fwd.add(a);
                int inner = z.fork(fwd);
                int pid = inner > 0 ? outerPid(z.pid, inner) : -1;
                if (pid <= 0) { D.log("system zygote: child zygote of " + pkg + ": the app's zygote answered " + inner); return -1; }
                child.z = z;
                child.real = z.socket.substring(0, z.socket.length() - "zygote".length()) + CHILD_DIR.substring("/dev/socket/".length())
                        + child.name.substring(CHILD_DIR.length());
                z.forked.put(inner, new int[] {pid, uid});   // its end, as the zygote's other children's (reportExits)
                AppLogs.forked(pid, pkg);
                serveChild(child, inner);
                D.log("system zygote: child zygote " + child.name + " of " + pkg + " uid " + uid + " forked by AOSP's zygote as pid " + inner + ", here " + pid);
                return pid;
            } finally {
                z.started();
            }
        } catch (Throwable e) {
            D.log("system zygote: child zygote " + args + ": " + android.util.Log.getStackTraceString(e));
            return -1;
        }
    }

    /** the zygote of PKG's sandbox (inet: the network in it), a start under way in it (AppZygote.started) */
    private static AppZygote sandboxOf(String pkg, boolean inet) throws Exception {
        android.content.pm.ApplicationInfo ai = SystemServices.ctx.getPackageManager().getApplicationInfo(pkg, 0);
        boolean installed = ai.sourceDir != null && ai.sourceDir.startsWith("/data/app/");
        // A package of the system's partitions (/system, /product, an APEX: the starter app, the WebView provider,
        // AOSP's PackageInstaller and PermissionController ...) starts from the zygote all of them share, in their
        // one sandbox (AppZygote.system); an installed app from its own.
        // the code as PackageManagerService installed it (/data/app/~~X/PKG-Y), or none of the app's own: the provider's
        // is on its partition, which every app's sandbox shows (box.sh appzygote)
        // of every installed package of the uid: a shared user id (sharedUserId) has more than one, all in this sandbox
        // with their code and data (box.sh appzygote: AHL_APP_CODE, AHL_APP_PACKAGES)
        String[] uidPkgs = installed ? installedOfUid(ai.uid) : null;
        StringBuilder codes = new StringBuilder();
        for (int k = 0; uidPkgs != null && k < uidPkgs.length; k++) {
            String dir = SystemServices.ctx.getPackageManager().getApplicationInfo(uidPkgs[k], 0).sourceDir;
            codes.append(k == 0 ? "" : " ").append(new java.io.File(dir).getParent().substring("/data/app/".length()));
        }
        // and the code of each installed instrumentation of the app (another package): ActivityManagerService runs it in
        // the app's process (startInstrumentation: the target's class loader has the instrumentation's APK), and only
        // when both are signed alike (its check of the signatures); on a device every app reads an APK by its path
        for (android.content.pm.InstrumentationInfo ii : installed
                ? SystemServices.ctx.getPackageManager().queryInstrumentation(pkg, 0) : java.util.List.<android.content.pm.InstrumentationInfo>of()) {
            if (ii.sourceDir == null || !ii.sourceDir.startsWith("/data/app/") || java.util.Arrays.asList(uidPkgs).contains(ii.packageName)
                    || SystemServices.ctx.getPackageManager().checkSignatures(pkg, ii.packageName) < 0) continue;
            String dir = new java.io.File(ii.sourceDir).getParent().substring("/data/app/".length());
            if (!(" " + codes + " ").contains(" " + dir + " ")) codes.append(' ').append(dir);
        }
        String code = installed ? codes.toString() : null;
        // the overlays enabled for the packages of the uid (ApplicationInfo.overlayPaths, OverlayManagerService): the app's
        // resources apply them in its process (ResourcesManager: the idmap in /data/resource-cache, the overlay's APK by
        // its path), as on a device, where every app reads both; at the start of its sandbox (box.sh appzygote:
        // AHL_APP_OVERLAYS), an overlay enabled later at its next one
        StringBuilder ov = new StringBuilder();
        for (int k = 0; uidPkgs != null && k < uidPkgs.length; k++) {
            String[] op = SystemServices.ctx.getPackageManager().getApplicationInfo(uidPkgs[k], 0).overlayPaths;
            if (op != null) for (String o : op) if (o != null && o.startsWith("/") && o.indexOf(' ') < 0 && !(" " + ov + " ").contains(" " + o + " ")) ov.append(ov.length() == 0 ? "" : " ").append(o);
        }
        final String overlays = installed && ov.length() > 0 ? ov.toString() : null;
        final String names = installed ? String.join(" ", uidPkgs) : null;
        final String p = pkg; final int u = ai.uid; final boolean n = inet;
        // the app's zygote dies with the thread that started it (its sandbox's parent-death signal): one that lives as
        // long as the broker, not this connection's
        // a privileged or platform-signed app reads what a session staged by its path (AOSP's PackageInstaller:
        // SessionInfo.getResolvedBaseApkPath; on a device SELinux gives priv_app and platform_app the staging
        // directories, apk_tmp_file, and seInfo names those domains): its sandbox shows /data/app read only
        final boolean staged = ai.seInfo != null && (ai.seInfo.startsWith("platform") || ai.seInfo.contains(":privapp"));
        return LAUNCHER.submit(() -> installed ? AppZygote.of(p, u, code, names, n, staged, overlays) : AppZygote.system()).get();
    }

    /** the socket ZygoteProcess connects to for an app's child zygote (startAppChild), served here until the child zygote
     *  (pid inner in its sandbox) or its sandbox ends; then its socket in the sandbox goes as well */
    private static void serveChild(Child child, int inner) throws java.io.IOException {
        java.io.File path = new java.io.File(child.name);
        path.getParentFile().mkdirs(); path.delete();
        android.net.LocalSocket l = child.socket = new android.net.LocalSocket();   // kept: see Child.socket
        l.bind(new android.net.LocalSocketAddress(path.getPath(), android.net.LocalSocketAddress.Namespace.FILESYSTEM));
        android.net.LocalServerSocket srv = new android.net.LocalServerSocket(l.getFileDescriptor());
        daemon("zygote-child", () -> {
            for (;;) try {
                android.net.LocalSocket c = srv.accept();
                daemon("zygote-child-connection", () -> zygoteConnection(c, child));
            } catch (java.io.IOException e) { return; }   // closed: the child zygote ended
        });
        child.z.childEnds.put(inner, () -> {
            D.log("system zygote: child zygote " + child.name + " ended");
            try { srv.close(); l.close(); } catch (java.io.IOException e) { }
            path.delete();
            new java.io.File(child.real).delete();
        });
    }

    /** --start-child-zygote: the child zygote's socket, served here at the path ZygoteProcess names and connects to
     *  (--zygote-socket=/dev/socket/zygote_child/UUID, aosp/patches frameworks-base-0017): a filesystem socket in the
     *  world's socket directory, which no app's sandbox has. AOSP's abstract name would be in the host's network namespace
     *  here, open to every process in it (apps with INTERNET too); any other name is refused. The pid of its placeholder
     *  process, or -1 */
    private static int startChild(List<String> args) {
        try {
            Child child = new Child();
            for (String a : args) if (a.startsWith("--zygote-socket=")) child.name = a.substring(16);
            if (child.name == null || !child.name.matches(CHILD_DIR + "[0-9a-f-]{36}"))
                throw new IllegalArgumentException("child zygote socket " + child.name + ": not " + CHILD_DIR + "UUID");
            java.io.File path = new java.io.File(child.name);
            path.getParentFile().mkdirs(); path.delete();
            android.net.LocalSocket l = child.socket = new android.net.LocalSocket();
            l.bind(new android.net.LocalSocketAddress(path.getPath(), android.net.LocalSocketAddress.Namespace.FILESYSTEM));
            android.net.LocalServerSocket srv = new android.net.LocalServerSocket(l.getFileDescriptor());
            Process holder = new ProcessBuilder("/system/bin/sleep", "2147483647").redirectErrorStream(true)
                    .redirectOutput(new java.io.File("/dev/null")).start();
            daemon("zygote-child", () -> {
                for (;;) try {
                    android.net.LocalSocket c = srv.accept();
                    daemon("zygote-child-connection", () -> zygoteConnection(c, child));
                } catch (java.io.IOException e) { return; }   // closed: the placeholder ended
            });
            daemon("zygote-child-holder", () -> {
                for (;;) try { holder.waitFor(); break; } catch (InterruptedException e) { }
                D.log("system zygote: child zygote " + child.name + " ended");
                try { srv.close(); l.close(); } catch (java.io.IOException e) { }   // (the socket's descriptor is l's)
                path.delete();
            });
            int pid = pid(holder);
            D.log("system zygote: child zygote " + child.name + " served here, placeholder pid " + pid);
            return pid;
        } catch (Throwable e) {
            D.log("system zygote: child zygote " + args + ": " + android.util.Log.getStackTraceString(e));
            return -1;
        }
    }

    /** the pid of a process this process started (Android's UNIXProcess has no Process.pid()) */
    private static int pid(Process p) throws ReflectiveOperationException {
        java.lang.reflect.Field f = p.getClass().getDeclaredField("pid");
        f.setAccessible(true);
        return f.getInt(p);
    }

    /** The zygote of one app: AOSP's, in the device ART, in the app's sandbox (box.sh appzygote), one per app uid, started
     *  with the app's first process. It and its sandbox end when no process of the app is left in it and no start is under
     *  way, after a grace period (idle; AHL 8.3 §6.4: no keeping without use): ActivityManagerService decides how long the
     *  app's processes live, and every process it starts later, for any reason (an activity, a service, a broadcast such as
     *  BOOT_COMPLETED, a job, a provider), comes through start, which starts the zygote and sandbox anew. Else they end with
     *  the broker, or with the app's package (removals). */
    static final class AppZygote {
        private static final java.util.Map<Integer, AppZygote> BY_UID = new java.util.HashMap<>();
        /** How long an app's zygote stays without a process of its app: ActivityManagerService starts processes of an app
         *  in short succession (a receiver after another, a service restarted after its process died: 1 s and more,
         *  ActiveServices), each of which would otherwise start the sandbox and zygote anew. */
        static final long GRACE_MS = 10_000;
        private static final java.util.concurrent.ScheduledExecutorService IDLE = java.util.concurrent.Executors.newSingleThreadScheduledExecutor(r -> {
            Thread t = new Thread(r, "zygote-idle"); t.setDaemon(true); return t;
        });
        Process process;
        long pid;          // the process all of the app's descend from: its sandbox (bwrap), in a Flatpak the zygote itself
        long zygote;       // the zygote's pid here
        private int starting;      // starts of a process under way (start): it stays
        private long lastActive;   // uptime (ms) of the last start or report of a process' end
        private boolean ended;
        private final java.util.Set<String> isolatedServed = new java.util.HashSet<>();   // the broker sockets of its isolated uids
        String socket;     // its /dev/socket/zygote, seen from here
        android.os.ParcelFileDescriptor dev;   // in a Flatpak: its /dev/socket, open (socket is below it)
        String isolated;   // the broker sockets of its isolated processes, one per uid (box.sh appzygote: /dev/socket/isolated)
        String smaps;      // the socket its processes hand over their smaps on (ProcessMemory), or null
        String jdwp;       // the JDWP control socket of a debuggable app's sandbox (Jdwp), else null
        int sandbox;       // the number of its sandbox for Rpc.serve: the app's uid, SYSTEM for the shared one
        String uids;       // the shared sandbox: the broker sockets of its uids, one per uid (/dev/socket/uid), else null
        private final java.util.Set<Integer> served = new java.util.HashSet<>();   // the uids with a socket in uids
        String sdk;        // the Android version its app sees (AppConfig "sdk"), null: the system's
        String overlays;   // the paths of the overlays enabled for its packages at its start (AHL_APP_OVERLAYS), null: none
        String packages;   // the installed packages of its uid (a shared user id: more than one), null: the shared sandbox
        String code;       // the code directories below /data/app its sandbox shows (each package of the uid), null: none
        final java.util.Map<Integer, int[]> forked = new java.util.concurrent.ConcurrentHashMap<>();   // pid there -> {pid here, the uid it was forked for}
        final java.util.Map<Integer, Runnable> childEnds = new java.util.concurrent.ConcurrentHashMap<>();   // an app's child zygote (pid there): what its end ends here
        android.net.LocalSocket exits;   // the zygote's reports of its children's ends (reportExits)

        /** inet: the app's processes are in init's group inet (ActivityManagerService's --setgroups has AID_INET for an app
         *  with INTERNET): the network in its sandbox (box.sh appzygote); staged: it shows /data/app read only */
        static synchronized AppZygote of(String pkg, int uid, String code, String packages, boolean inet, boolean staged, String overlays) throws Exception {
            AppZygote z = BY_UID.get(uid);
            // the Android version is the zygote's (Build.VERSION, preloaded there): another one needs another zygote
            // and it shows the code it was started with: an update's is at another place
            if (z != null && z.process.isAlive() && java.util.Objects.equals(z.sdk, AppConfig.get(pkg, "sdk"))
                    && java.util.Objects.equals(z.code, code)) return z.starting();
            removals();
            if (z != null && z.process.isAlive()) { z.process.destroyForcibly(); z.process.waitFor(); new java.io.File(z.socket).delete(); }
            if (z != null && z.exits != null) try { z.exits.close(); } catch (java.io.IOException e) { }
            z = new AppZygote();
            z.sdk = AppConfig.sdk(pkg);
            z.code = code;
            z.sandbox = uid;
            // the sandbox's sockets serve the processes forked for their uid only (Rpc.forked): the app's socket not its
            // isolated processes, an isolated one's not the app's processes (AHL draft 8.3 §6.2: the session bound to an
            // authorized start)
            Rpc.checked(uid);
            Broker.serveUid(uid);   // the app's way to the broker: its service manager
            z.packages = packages;
            z.overlays = overlays;
            z.launch(pkg, uid, code, inet, staged, null);
            D.log("system zygote: AOSP's zygote of " + pkg + " uid " + uid + ": its socket " + z.ready + " ms after its start");
            BY_UID.put(uid, z);
            return z.starting();
        }

        private static boolean removals;

        /** A removed package's zygote ends with it, when no package of its uid is left: ActivityManagerService ends the
         *  app's processes, as on a device, where nothing else of the app is left then; here its zygote and sandbox would be. */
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

        /** this zygote, its sandbox (with the app's render server) and the broker sockets of its uids end */
        private void end(String why) {
            synchronized (AppZygote.class) {
                if (ended) return;
                ended = true;
                BY_UID.remove(sandbox, this);
                process.destroyForcibly();
                if (exits != null) try { exits.close(); } catch (java.io.IOException e) { }
                if (dev != null) try { dev.close(); } catch (java.io.IOException e) { }
                if (uids == null) Broker.stopUid(sandbox);
                for (int u : served) Rpc.stop(uids + "/" + u);
                for (String i : isolatedServed) Rpc.stop(i);
                ProcessMemory.stop(smaps);
                Jdwp.stop(jdwp);
                for (Runnable r : childEnds.values()) r.run();
                childEnds.clear();
            }
            D.log("system zygote: AOSP's zygote of " + (uids == null ? "uid " + sandbox : "the system's packages") + " ended: " + why);
        }

        /** a start under way in this sandbox, which runs an app's child zygote (start): as starting(), unless it ended */
        AppZygote starting(Child child) throws java.io.IOException {
            synchronized (AppZygote.class) {
                if (ended) throw new java.io.IOException("the sandbox of the child zygote " + child.name + " ended");
                return starting();
            }
        }

        /** a start under way (of, system): the zygote stays until started() */
        private AppZygote starting() {
            starting++;
            lastActive = android.os.SystemClock.uptimeMillis();
            return this;
        }

        /** the start under way is done (start), with or without a process */
        void started() {
            synchronized (AppZygote.class) {
                starting--;
                lastActive = android.os.SystemClock.uptimeMillis();
            }
            idleLater();
        }

        /** a process of the app ended (reportExits): the zygote's end is considered after the grace period */
        private void idleLater() {
            synchronized (AppZygote.class) { lastActive = android.os.SystemClock.uptimeMillis(); }
            IDLE.schedule(this::idle, GRACE_MS, java.util.concurrent.TimeUnit.MILLISECONDS);
        }

        /** The zygote ends when no start is under way, nothing happened for the grace period and no process of the app is in
         *  its sandbox' pid namespace: those the zygote forked and their children (an isolated process, a WebView renderer
         *  forked for the WebView zygote, the processes of an app zygote), also one whose parent ended. While a process is
         *  left that the zygote does not report the end of (not its child), this is looked at again after the grace period. */
        private void idle() {
            synchronized (AppZygote.class) {
                if (ended || starting > 0 || BY_UID.get(sandbox) != this) return;
                if (android.os.SystemClock.uptimeMillis() - lastActive < GRACE_MS) return;   // a later look is scheduled
                int[] left = appProcesses(zygote);
                if (left[0] == 0) { end("no process of its app left for " + GRACE_MS / 1000 + " s"); return; }
                if (left[1] == 0) IDLE.schedule(this::idle, GRACE_MS, java.util.concurrent.TimeUnit.MILLISECONDS);
            }
        }

        /** an isolated uid's broker socket (start): served until the zygote ends */
        synchronized void serveIsolated(int uid) throws java.io.IOException {
            String path = isolated + "/" + uid;
            Broker.serveAt(path, uid, sandbox);
            isolatedServed.add(path);
        }

        /** The number of the shared sandbox (Rpc.serve) and its key: no app's uid. */
        private static final int SYSTEM = 1;
        /** The name of the shared sandbox' directory below AHL_APPS and of its log: no package's (a package name has a dot). */
        private static final String SYSTEM_NAME = "sys";

        /**
         * The zygote of the packages of the system's partitions, as on a device one for all of them, in one sandbox
         * (box.sh appzygote with AHL_APP_SHARED): every package's data directory of user 0, the network (as the processes
         * of init's group inet), /data/app read only (as SELinux gives it to priv_app and platform_app). Each process has
         * the uid ActivityManagerService asked for (libahl_d_appzygote reports it) and reaches the broker at the socket of
         * that uid (serve), which the broker gives to no process forked for another uid (Rpc.checked, Rpc.forked).
         * NAMED DEVIATION: the packages in it share one mount, pid and network namespace and one uid of the kernel; what
         * keeps their files and processes apart on a device (uid, SELinux domain) does not here.
         */
        static synchronized AppZygote system() throws Exception {
            AppZygote z = BY_UID.get(SYSTEM);
            if (z != null && z.process.isAlive()) return z.starting();
            if (z != null && z.exits != null) try { z.exits.close(); } catch (java.io.IOException e) { }
            z = new AppZygote();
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
            z.launch(SYSTEM_NAME, SYSTEM, null, true, true, list.getPath());
            D.log("system zygote: AOSP's zygote of the system's packages: its socket " + z.ready + " ms after its start");
            BY_UID.put(SYSTEM, z);
            return z.starting();
        }

        /** the shared sandbox: the broker socket of a uid in it, listening when this returns */
        synchronized void serve(int uid) throws java.io.IOException {
            if (served.add(uid)) Broker.serveAt(uids + "/" + uid, uid, sandbox);
        }

        private long ready;   // ms from the start of its sandbox to its socket

        /** a package of these (separated by spaces) has android:debuggable (ApplicationInfo.FLAG_DEBUGGABLE) */
        private static boolean debuggable(String packages) {
            if (packages == null) return false;
            for (String p : packages.split(" ")) try {
                if ((SystemServices.ctx.getPackageManager().getApplicationInfo(p, 0).flags & android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) != 0) return true;
            } catch (android.content.pm.PackageManager.NameNotFoundException e) { }
            return false;
        }

        /** starts the sandbox with the zygote (box.sh appzygote NAME UID SOCK) and waits for its socket; shared: the list
         *  of the shared sandbox' packages (a file), null for an app's own sandbox */
        private void launch(String pkg, int uid, String code, boolean inet, boolean staged, String shared) throws Exception {
            if (!SessionEnd.mayStart()) throw new java.io.IOException("the session ends: no sandbox for " + pkg);
            AppZygote z = this;
            reportExits(pkg, z);
            z.isolated = Broker.sockDir + "/" + (shared != null ? pkg : String.valueOf(uid)) + ".iso";
            new java.io.File(z.isolated).mkdirs();
            ProcessMemory.stop(z.smaps);
            z.smaps = ProcessMemory.serve(shared != null ? pkg : String.valueOf(uid));   // its processes' smaps
            ProcessBuilder pb = new ProcessBuilder("/bin/bash", System.getenv("AHL_B") + "/box.sh", "appzygote", pkg, String.valueOf(uid),
                    shared != null ? z.uids : Broker.sockDir + "/" + uid + ".sock");
            if (code != null) pb.environment().put("AHL_APP_CODE", code); else pb.environment().remove("AHL_APP_CODE");
            if (packages != null) pb.environment().put("AHL_APP_PACKAGES", packages); else pb.environment().remove("AHL_APP_PACKAGES");
            if (overlays != null) pb.environment().put("AHL_APP_OVERLAYS", overlays); else pb.environment().remove("AHL_APP_OVERLAYS");
            if (inet) pb.environment().put("AHL_APP_NET", "1"); else pb.environment().remove("AHL_APP_NET");
            if (staged) pb.environment().put("AHL_APP_STAGED", "1"); else pb.environment().remove("AHL_APP_STAGED");
            if (z.smaps != null) pb.environment().put("AHL_APP_SMAPS", z.smaps); else pb.environment().remove("AHL_APP_SMAPS");
            // the debug way (Jdwp): only the sandbox of an app with android:debuggable has it, nothing else is loosened
            Jdwp.stop(z.jdwp);
            z.jdwp = shared == null && debuggable(packages) ? Jdwp.serve(String.valueOf(uid)) : null;
            if (z.jdwp != null) pb.environment().put("AHL_APP_JDWP", z.jdwp); else pb.environment().remove("AHL_APP_JDWP");
            if (shared != null) pb.environment().put("AHL_APP_SHARED", shared); else pb.environment().remove("AHL_APP_SHARED");
            // the SELinux domain seapp_contexts gives the app (Broker.appDomain): its view of the property area (box.sh)
            String domain = shared != null ? null : Broker.appDomain(uid);
            if (domain != null) pb.environment().put("AHL_APP_DOMAIN", domain); else pb.environment().remove("AHL_APP_DOMAIN");
            if (z.sdk != null) { pb.environment().put("AHL_SDK", z.sdk); pb.environment().put("AHL_RELEASE", AppConfig.release(Integer.parseInt(z.sdk))); }
            else { pb.environment().remove("AHL_SDK"); pb.environment().remove("AHL_RELEASE"); }
            pb.redirectErrorStream(true).redirectOutput(ProcessBuilder.Redirect.appendTo(D.logFile(pkg)));
            long t0 = System.nanoTime();
            z.process = pb.start();
            z.pid = pid(z.process);
            for (int i = 0; i < 300 && z.socket == null && z.process.isAlive(); i++) {
                if (D.FP) {   // its /dev/socket is SOCK.dev (box.sh appzygote), held open: a short socket path (108 bytes)
                    java.io.File dev = new java.io.File(Broker.sockDir + "/" + (shared != null ? pkg : String.valueOf(uid)) + ".dev");
                    android.os.ParcelFileDescriptor dir = dev.isDirectory() ? android.os.ParcelFileDescriptor.open(dev, android.os.ParcelFileDescriptor.MODE_READ_ONLY) : null;
                    String s = dir == null ? null : "/proc/self/fd/" + dir.getFd() + "/zygote";
                    long zp = s != null && new java.io.File(s).exists() ? listener(s) : -1;   // the zygote's pid from its socket
                    if (zp > 0) { z.socket = s; z.pid = zp; z.zygote = zp; z.dev = dir; continue; }
                    if (dir != null) dir.close();
                    Thread.sleep(50);
                    continue;
                }
                long zp = descendant(z.pid, "zygote64");
                String s = "/proc/" + zp + "/root/dev/socket/zygote";
                if (zp > 0 && new java.io.File(s).exists()) { z.socket = s; z.zygote = zp; } else Thread.sleep(50);
            }
            if (z.socket == null) {
                z.process.destroyForcibly();
                throw new java.io.IOException("AOSP's zygote of " + pkg + " did not start (" + (z.process.isAlive() ? "no socket in 15 s" : "it ended") + ")");
            }
            z.ready = D.ms(t0);
        }

        /** AOSP's zygote reports each child's end (pid, uid, wait status) to system_server's socket
         *  /data/system/unsolzygotesocket (com_android_internal_os_Zygote.cpp sendSigChildStatus), from which
         *  ActivityManagerService records ApplicationExitInfo. In the app's sandbox that path is a socket of the broker
         *  (the app's /data: AHL_APPS/PKG/root); the report goes on to system_server's socket with the pid AMS knows and
         *  the uid AMS started the process with (AppExitInfoTracker finds the record by both). The zygote names the uid the
         *  kernel has for the child (SIGCHLD's si_uid), which is the Android uid only where the sandbox maps it: not in
         *  the shared sandbox of the system's packages (one uid mapped), for an isolated process (the app's) or in a portal
         *  sub-sandbox (none mapped) (AHL 8.3 §5: the uid emulation is the broker's). The sandbox has its own pid
         *  namespace: a pid not forked for AMS by this zygote is dropped. */
        private static void reportExits(String pkg, AppZygote z) {
            java.io.File dir = new java.io.File(System.getenv("AHL_APPS"), pkg + "/root/system");
            android.net.LocalSocket s = new android.net.LocalSocket(android.net.LocalSocket.SOCKET_DGRAM);
            try (android.os.ParcelFileDescriptor d = (dir.mkdirs() || dir.isDirectory()) ? android.os.ParcelFileDescriptor.open(dir, android.os.ParcelFileDescriptor.MODE_READ_ONLY) : null) {
                if (d == null) throw new java.io.IOException(dir + ": no directory");
                String path = "/proc/self/fd/" + d.getFd() + "/unsolzygotesocket";   // a short path for the socket (108 bytes)
                new java.io.File(path).delete();
                s.bind(new android.net.LocalSocketAddress(path, android.net.LocalSocketAddress.Namespace.FILESYSTEM));
            } catch (java.io.IOException e) { D.log("system zygote: ends of " + pkg + "'s processes not reported: " + e); return; }
            z.exits = s;
            Thread t = new Thread(() -> {
                byte[] b = new byte[16];   // UnsolicitedZygoteMessageSigChld: type, pid, uid, status (native ints)
                try (android.net.LocalSocket out = new android.net.LocalSocket(android.net.LocalSocket.SOCKET_DGRAM)) {
                    out.connect(new android.net.LocalSocketAddress("/data/system/unsolzygotesocket", android.net.LocalSocketAddress.Namespace.FILESYSTEM));
                    java.io.InputStream in = s.getInputStream();
                    for (;;) {
                        int n = in.read(b);
                        if (n < 0) return;
                        if (n != b.length) continue;
                        z.idleLater();   // a child of the zygote ended: an app process, an isolated one, a renderer
                        java.nio.ByteBuffer m = java.nio.ByteBuffer.wrap(b).order(java.nio.ByteOrder.nativeOrder());
                        Runnable ce = z.childEnds.remove(m.getInt(4));   // an app's child zygote (its children report here as well)
                        if (ce != null) ce.run();
                        int[] here = z.forked.remove(m.getInt(4));
                        if (here == null) continue;
                        Rpc.forked(here[0], -1);
                        Rpc.endSessions(null, here[0]);   // also those whose descriptors another process holds
                        m.putInt(4, here[0]);
                        m.putInt(8, here[1]);
                        try { out.getOutputStream().write(b); }
                        catch (java.io.IOException e) { D.log("system zygote: end of pid " + here[0] + " not reported: " + e); }
                    }
                } catch (java.io.IOException e) { /* its zygote was replaced, or no socket of system_server */ }
            }, "zygote ends " + pkg);
            t.setDaemon(true);
            t.start();
        }

        /** ZygoteProcess' request on a connection of its own: the pid in the app's pid namespace, or -1 */
        int fork(List<String> args) throws java.io.IOException {
            return fork(socket, args);
        }

        /** the same to the zygote at path (an app's child zygote: Child.real) */
        static int fork(String path, List<String> args) throws java.io.IOException {
            try (android.net.LocalSocket c = connect(path)) {
                send(c, args);
                java.io.DataInputStream in = new java.io.DataInputStream(c.getInputStream());
                int pid = in.readInt();
                in.readBoolean();   // usingWrapper
                return pid;
            }
        }

        /** a connection to the zygote at path; one that binds it just now (an app's child zygote after its fork) is waited
         *  for, up to 10 s */
        static android.net.LocalSocket connect(String path) throws java.io.IOException {
            for (int i = 0; ; i++) {
                android.net.LocalSocket c = new android.net.LocalSocket(android.net.LocalSocket.SOCKET_STREAM);
                try {
                    c.connect(new android.net.LocalSocketAddress(path, android.net.LocalSocketAddress.Namespace.FILESYSTEM));
                    return c;
                } catch (java.io.IOException e) {
                    c.close();
                    if (i == 200) throw e;
                    android.os.SystemClock.sleep(50);
                }
            }
        }

        /** a command of ZygoteProcess' protocol: the number of arguments, then each, one per line */
        static void send(android.net.LocalSocket c, List<String> args) throws java.io.IOException {
            StringBuilder m = new StringBuilder().append(args.size()).append('\n');
            for (String a : args) m.append(a).append('\n');
            c.getOutputStream().write(m.toString().getBytes(java.nio.charset.StandardCharsets.UTF_8));
        }
    }

    /** the pid of the process listening on the socket at PATH (its credentials), or -1 if it does not accept yet; the
     *  connection ends without a request (ZygoteServer closes it) */
    private static long listener(String path) {
        try (android.net.LocalSocket c = new android.net.LocalSocket(android.net.LocalSocket.SOCKET_STREAM)) {
            c.connect(new android.net.LocalSocketAddress(path, android.net.LocalSocketAddress.Namespace.FILESYSTEM));
            return c.getPeerCredentials().getPid();
        } catch (java.io.IOException e) {
            return -1;
        }
    }

    /** The app's processes in the pid namespace of its zygote (pid here): {all, the zygote's own children}. All: the
     *  zygote's descendants, and the processes below the namespace's first process (its pid 1, the sandbox' bwrap) that are
     *  not on the way from it to the zygote (the sandbox' own launchers, box.sh appzygote): an app's process whose parent
     *  ended. From /proc/PID/status (PPid, NSpid), which shows every process here. */
    static int[] appProcesses(long zygote) {
        java.util.Map<Long, Long> parent = new java.util.HashMap<>();
        java.util.Map<Long, Integer> depth = new java.util.HashMap<>();   // the number of pid namespaces a process is in
        java.util.Map<Long, String> inner = new java.util.HashMap<>();
        for (java.io.File d : new java.io.File("/proc").listFiles()) {
            if (!d.getName().matches("[0-9]+")) continue;
            long ppid = -1; String[] ns = null;
            try {
                for (String l : java.nio.file.Files.readAllLines(new java.io.File(d, "status").toPath())) {
                    if (l.startsWith("NSpid:")) ns = l.substring(6).trim().split("\\s+");
                    else if (l.startsWith("PPid:")) ppid = Long.parseLong(l.substring(5).trim());
                }
            } catch (java.io.IOException | RuntimeException e) { continue; }   // ended meanwhile
            if (ns == null) continue;
            long p = Long.parseLong(d.getName());
            parent.put(p, ppid); depth.put(p, ns.length); inner.put(p, ns[ns.length - 1]);
        }
        if (!depth.containsKey(zygote)) return new int[] {0, 0};
        // the namespace's pid 1: the zygote's ancestor in the same namespace numbered 1 there
        java.util.Set<Long> way = new java.util.HashSet<>();
        long root = zygote;
        for (long a = zygote; depth.containsKey(a) && depth.get(a).equals(depth.get(zygote)); a = parent.getOrDefault(a, -1L)) {
            way.add(a);
            root = a;
            if ("1".equals(inner.get(a))) break;
        }
        int all = 0, children = 0;
        for (long p : parent.keySet()) {
            if (way.contains(p)) continue;
            boolean mine = false;
            for (long a = p, prev = p; a > 0; prev = a, a = parent.getOrDefault(a, -1L)) {
                if (a == zygote) { mine = true; break; }
                if (a == root) { mine = !way.contains(prev); break; }   // below pid 1 beside the way to the zygote
            }
            if (!mine) continue;
            all++;
            if (parent.get(p) == zygote) children++;
        }
        return new int[] {all, children};
    }

    /** a process below ANCESTOR whose command line starts with NAME, or -1 */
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

    /** the process below the zygote's sandbox (pid zygote, this namespace) whose pid in its innermost namespace is inner, or -1 */
    private static int outerPid(long zygote, int inner) throws java.io.IOException {
        for (java.io.File d : new java.io.File("/proc").listFiles()) {
            if (!d.getName().matches("[0-9]+")) continue;
            String ns = null; long ppid = -1;
            try {
                for (String l : java.nio.file.Files.readAllLines(new java.io.File(d, "status").toPath())) {
                    if (l.startsWith("NSpid:")) ns = l.substring(6).trim();
                    else if (l.startsWith("PPid:")) ppid = Long.parseLong(l.substring(5).trim());
                }
            } catch (java.io.IOException e) { continue; }   // ended meanwhile
            String[] n = ns == null ? new String[0] : ns.split("\\s+");   // "NSpid:<tab>267<tab>8": outermost first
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

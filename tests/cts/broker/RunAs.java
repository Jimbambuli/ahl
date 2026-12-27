package ahl;

/** The broker's part of run-as in a CTS test world (test/adbd.dex, not in the package): who may be run as is decided here with AOSP's rules and messages (system/core/run-as). The command's process is forked by the app's own zygote in the app's sandbox, as any process of the app; the shell's connection goes on to it (tests/cts/adbd/run_as.c). */
final class RunAs {
    private static final java.util.concurrent.atomic.AtomicInteger COUNT = new java.util.concurrent.atomic.AtomicInteger();
    // kept: a collected LocalSocket closes its descriptor
    private static android.net.LocalSocket socket;

    static void serve() throws java.io.IOException {
        String path = Broker.sockDir + "/runas.sock";
        new java.io.File(path).delete();
        socket = new android.net.LocalSocket(android.net.LocalSocket.SOCKET_SEQPACKET);
        socket.bind(new android.net.LocalSocketAddress(path, android.net.LocalSocketAddress.Namespace.FILESYSTEM));
        android.net.LocalServerSocket srv = new android.net.LocalServerSocket(socket.getFileDescriptor());
        daemon("run-as", () -> {
            for (;;) try {
                android.net.LocalSocket c = srv.accept();
                daemon("run-as-command", () -> command(c));
            } catch (java.io.IOException e) { D.warn("run-as: " + e); return; }
        });
    }

    /** the first packet: PACKAGE NUL USER, answered with G or E and why not; the next, with the descriptors, is for the process in the sandbox */
    private static void command(android.net.LocalSocket c) {
        try (android.net.LocalSocket s = c) {
            byte[] b = new byte[4096];
            int n = s.getInputStream().read(b);
            if (n <= 0) return;
            String[] a = new String(b, 0, n, java.nio.charset.StandardCharsets.UTF_8).split("\0");
            String why;
            try { why = start(s, a[0], Integer.parseInt(a[1])); }
            catch (Exception e) { D.warn("run-as: " + android.util.Log.getStackTraceString(e)); why = "no process in the sandbox of " + a[0] + ": " + e; }
            if (why != null) s.getOutputStream().write(("E" + why).getBytes(java.nio.charset.StandardCharsets.UTF_8));
        } catch (java.io.IOException e) { D.warn("run-as: " + e); }
    }

    /** why not, or null: the process in the sandbox has the connection */
    private static String start(android.net.LocalSocket s, String pkg, int user) throws Exception {
        android.content.pm.ApplicationInfo ai;
        try { ai = SystemServices.ctx.getPackageManager().getApplicationInfo(pkg, 0); }
        catch (android.content.pm.PackageManager.NameNotFoundException e) { return "unknown package: " + pkg; }
        if (ai.uid < android.os.Process.FIRST_APPLICATION_UID) return "package not an application: " + pkg;
        // the packages of the system's partitions share one sandbox: never
        if ((ai.flags & android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) == 0 || !ai.sourceDir.startsWith("/data/app/")) return "package not debuggable: " + pkg;
        if (user != 0) return "couldn't stat /data/user/" + user + ": No such file or directory";
        String name = "runas-" + COUNT.incrementAndGet();
        SystemZygote.AppZygote z = SystemZygote.sandboxOf(pkg, SystemZygote.appInet(pkg));
        try {
            // as ActivityManagerService asks for a process of the app; --invoke-with (a debuggable app's wrap.sh) runs a program in it instead of the app
            int pid = z.fork(java.util.List.of("--runtime-args", "--setuid=" + ai.uid, "--setgid=" + ai.uid,
                    "--runtime-flags=" + com.android.internal.os.Zygote.DEBUG_ENABLE_JDWP, "--target-sdk-version=" + ai.targetSdkVersion, "--nice-name=run-as",
                    "--seinfo=" + ai.seInfo + (ai.seInfoUser == null ? "" : ai.seInfoUser), "--instruction-set=x86_64", "--app-data-dir=" + ai.dataDir,
                    "--package-name=" + pkg, "--invoke-with", "exec /test/run-as -serve /dev/socket/" + name, "android.app.ActivityThread"));
            if (pid <= 0) return "the zygote of " + pkg + " answered " + pid;
            try (android.net.LocalSocket h = connect(z.sockets + name)) {
                h.setFileDescriptorsForSend(new java.io.FileDescriptor[] {s.getFileDescriptor()});
                h.getOutputStream().write(pkg.getBytes(java.nio.charset.StandardCharsets.UTF_8));
            }
            D.log("run-as: a command as " + pkg + " uid " + ai.uid + ", pid " + pid + " of its sandbox");
            s.getOutputStream().write('G');
            return null;
        } finally { z.started(); }
    }

    private static void daemon(String name, Runnable r) {
        Thread t = new Thread(r, name);
        t.setDaemon(true);
        t.start();
    }

    /** a connection to the socket at path; one binding just now is waited for, up to 10 s */
    private static android.net.LocalSocket connect(String path) throws java.io.IOException {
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
}

package ahl;

/**
 * The world's JDWP transport (AHL 8.3 §6.3, the debug way): the role adbd's jdwp service has on a device, without adbd. ART
 * starts its adbconnection plugin in a process of a debuggable app only (ActivityManagerService gives DEBUG_ENABLE_JDWP to
 * an app with android:debuggable, ZygoteHooks; persist.debug.dalvik.vm.jdwp.enabled is not set in the world), which
 * connects to adbd's control socket "jdwp-control" (libadbconnection_client: SOCK_SEQPACKET, its ProcessEntry), and
 * receives a descriptor there for each debugger that connects (one byte with SCM_RIGHTS), where it answers the JDWP
 * handshake and starts the JDWP agent (dt_fd_forward).
 * Here the control socket is one per sandbox of a debuggable app, NAME.jdwp in the broker's socket directory, which the
 * sandbox shows as /dev/socket/jdwp-control (box.sh appzygote: AHL_APP_JDWP; libahl_d_appzygote sends the abstract name
 * there, which would be the host's network namespace's, and shows the broker as adbd, uid shell, and init.svc.adbd as
 * running in that sandbox only). The sandbox of an app that is not debuggable has none: it is not loosened (§6.3: its
 * processes stay not dumpable, and so do the debuggable app's; JDWP needs no ptrace). For each process that connects, the
 * debugger's side is a Unix socket of the user, AHL_RUN/jdwp/PID (its pid here, as ActivityManagerService has it): every
 * connection there is handed to the process as adbd hands it on. No app's sandbox shows that directory; a TCP port would be
 * open to every app with INTERNET (the host's loopback, AHL 8.3 §9), so none is opened here (apk-starter debug: socat).
 */
final class Jdwp {
    private static final java.util.Map<String, android.net.LocalServerSocket> SERVED = new java.util.concurrent.ConcurrentHashMap<>();
    /** kept with SERVED: the socket whose descriptor the listening socket's is (collected, its finalizer would close it:
     *  the sandbox' control socket refused every connection, R17) */
    private static final java.util.Map<String, android.net.LocalSocket> KEPT = new java.util.concurrent.ConcurrentHashMap<>();

    /** the control socket of the sandbox NAME (its uid), listening when this returns; null if it cannot be (no debugging) */
    static String serve(String name) {
        String path = Broker.sockDir + "/" + name + ".jdwp";
        try {
            new java.io.File(path).delete();
            android.net.LocalSocket l = new android.net.LocalSocket(android.net.LocalSocket.SOCKET_SEQPACKET);
            l.bind(new android.net.LocalSocketAddress(path, android.net.LocalSocketAddress.Namespace.FILESYSTEM));
            android.net.LocalServerSocket srv = new android.net.LocalServerSocket(l.getFileDescriptor());
            KEPT.put(path, l);
            SERVED.put(path, srv);
            daemon("jdwp-control", () -> {
                for (;;) try {
                    android.net.LocalSocket c = srv.accept();
                    daemon("jdwp-process", () -> process(c));
                } catch (java.io.IOException e) { return; }   // stopped
            });
            return path;
        } catch (java.io.IOException e) {
            D.log("jdwp: no control socket " + path + ": " + e);
            return null;
        }
    }

    static void stop(String path) {
        android.net.LocalServerSocket srv = path == null ? null : SERVED.remove(path);
        if (srv == null) return;
        try { srv.close(); } catch (java.io.IOException e) { }
        android.net.LocalSocket l = KEPT.remove(path);
        try { if (l != null) l.close(); } catch (java.io.IOException e) { }
        new java.io.File(path).delete();
    }

    /** one process' control connection: its ProcessEntry, then the debuggers' socket, until the process ends */
    private static void process(android.net.LocalSocket c) {
        android.net.LocalSocket l = null;
        android.net.LocalServerSocket debuggers = null;
        java.io.File path = null, link = null;
        try (android.net.LocalSocket s = c) {
            int pid = s.getPeerCredentials().getPid();   // here (0: not seen here)
            java.io.InputStream in = s.getInputStream();
            byte[] b = new byte[4096];
            int n = in.read(b);
            if (n <= 0) return;
            if (pid <= 0) pid = (int) varint(b, n, 1);   // its own pid then
            path = new java.io.File(System.getenv("AHL_RUN") + "/jdwp/" + pid);
            path.getParentFile().mkdirs();
            try { android.system.Os.chmod(path.getParent(), 0700); } catch (android.system.ErrnoException e) { }   // the user's alone
            path.delete();
            l = new android.net.LocalSocket(android.net.LocalSocket.SOCKET_STREAM);
            l.bind(new android.net.LocalSocketAddress(path.getPath(), android.net.LocalSocketAddress.Namespace.FILESYSTEM));
            final android.net.LocalServerSocket srv = debuggers = new android.net.LocalServerSocket(l.getFileDescriptor());
            final java.io.OutputStream out = s.getOutputStream();
            final String where = path.getPath();
            daemon("jdwp-debuggers", () -> {
                for (;;) try (android.net.LocalSocket d = srv.accept()) {
                    // as adbd's jdwp service: one byte with the debugger's descriptor; ART answers its handshake
                    synchronized (out) {
                        s.setFileDescriptorsForSend(new java.io.FileDescriptor[] {d.getFileDescriptor()});
                        out.write(0);
                        s.setFileDescriptorsForSend(null);
                    }
                    D.log("jdwp: a debugger at " + where);
                } catch (java.io.IOException e) { return; }   // the process ended
            });
            String name = null;
            for (; n > 0; n = in.read(b)) {   // a ProcessEntry per message (updates: its name, its packages)
                String now = field(b, n, 6);
                if (now != null && !now.isEmpty() && !now.equals(name) && !now.contains("/") && !now.startsWith(".")) {
                    // found by its process' name as well: AHL_RUN/jdwp/NAME links to it (apk-starter --debug)
                    if (link != null) link.delete();
                    link = new java.io.File(path.getParentFile(), now);
                    link.delete();
                    try { android.system.Os.symlink(String.valueOf(pid), link.getPath()); } catch (android.system.ErrnoException e) { D.log("jdwp: " + link + ": " + e); }
                    D.log("jdwp: process " + (name = now) + " pid " + pid + ": debugger socket " + path);
                }
                else if (name == null) D.log("jdwp: process pid " + pid + ": debugger socket " + path);
            }
        } catch (java.io.IOException | RuntimeException e) {
            D.log("jdwp: " + e);
        } finally {
            try { if (debuggers != null) debuggers.close(); if (l != null) l.close(); } catch (java.io.IOException e) { }
            if (path != null) path.delete();
            try { if (link != null && String.valueOf(path.getName()).equals(android.system.Os.readlink(link.getPath()))) link.delete(); }
            catch (android.system.ErrnoException e) { }
        }
    }

    /** the varint field NUMBER of a protobuf message (ProcessEntry: 1 pid), or -1 */
    static long varint(byte[] b, int n, int number) {
        int i = 0;
        while (i < n) {
            long key = 0; int shift = 0;
            while (i < n) { int x = b[i++] & 0xff; key |= (long) (x & 0x7f) << shift; shift += 7; if (x < 0x80) break; }
            int type = (int) (key & 7), num = (int) (key >>> 3);
            if (type == 0) {
                long v = 0; shift = 0;
                while (i < n) { int x = b[i++] & 0xff; v |= (long) (x & 0x7f) << shift; shift += 7; if (x < 0x80) break; }
                if (num == number) return v;
                continue;
            }
            if (type == 1) { i += 8; continue; }
            if (type == 5) { i += 4; continue; }
            if (type != 2) return -1;
            long len = 0; shift = 0;
            while (i < n) { int x = b[i++] & 0xff; len |= (long) (x & 0x7f) << shift; shift += 7; if (x < 0x80) break; }
            i += (int) len;
        }
        return -1;
    }

    /** the string field NUMBER of a protobuf message (app_processes.proto ProcessEntry: 6 process_name), or null */
    static String field(byte[] b, int n, int number) {
        int i = 0;
        while (i < n) {
            long key = 0; int shift = 0;
            while (i < n) { int x = b[i++] & 0xff; key |= (long) (x & 0x7f) << shift; shift += 7; if (x < 0x80) break; }
            int type = (int) (key & 7), num = (int) (key >>> 3);
            if (type == 0) { while (i < n && (b[i++] & 0x80) != 0) { } continue; }
            if (type == 1) { i += 8; continue; }
            if (type == 5) { i += 4; continue; }
            if (type != 2) return null;
            long len = 0; shift = 0;
            while (i < n) { int x = b[i++] & 0xff; len |= (long) (x & 0x7f) << shift; shift += 7; if (x < 0x80) break; }
            if (len < 0 || i + len > n) return null;
            if (num == number) return new String(b, i, (int) len, java.nio.charset.StandardCharsets.UTF_8);
            i += (int) len;
        }
        return null;
    }

    private static void daemon(String name, Runnable r) {
        Thread t = new Thread(r, name);
        t.setDaemon(true);
        t.start();
    }
}

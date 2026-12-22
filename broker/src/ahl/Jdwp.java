package ahl;

/** The world's JDWP transport (AHL 8.3 §6.3, the debug way): the role adbd's jdwp service has on a device, without adbd. ART starts its adbconnection plugin only in a process of a debuggable app and connects to this control socket. */
final class Jdwp {
    private static final java.util.Map<String, android.net.LocalServerSocket> SERVED = new java.util.concurrent.ConcurrentHashMap<>();
    /** kept with SERVED: a collected socket's finalizer would close the descriptor the listening socket has, and the sandbox' control socket refused every connection */
    private static final java.util.Map<String, android.net.LocalSocket> KEPT = new java.util.concurrent.ConcurrentHashMap<>();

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
                } catch (java.io.IOException e) { return; }
            });
            return path;
        } catch (java.io.IOException e) {
            D.warn("jdwp: no control socket " + path + ": " + e);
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

    /** a CTS test world's adbd (the tree's test part, tests/cts/adbd; the Flatpak has none): the debuggable app's connection goes to it */
    private static final String ADBD = System.getenv("AHL_TEST_ADBD") == null || !new java.io.File(System.getenv("AHL_TREE") + "/device/test/adbd/box.sh").exists()
            ? null : System.getenv("AHL_SHELL") + "/jdwp.sock";

    private static void toAdbd(android.net.LocalSocket c) {
        try (android.net.LocalSocket s = c) {
            try (android.net.LocalSocket a = new android.net.LocalSocket()) {
                a.connect(new android.net.LocalSocketAddress(ADBD, android.net.LocalSocketAddress.Namespace.FILESYSTEM));
                a.setFileDescriptorsForSend(new java.io.FileDescriptor[] {s.getFileDescriptor()});
                a.getOutputStream().write(String.valueOf(s.getPeerCredentials().getPid()).getBytes(java.nio.charset.StandardCharsets.US_ASCII));
            } catch (java.io.IOException e) {
                D.warn("jdwp: no adbd at " + ADBD + ": " + e);
                android.os.SystemClock.sleep(1000);   // ART asks again as soon as this closes
            }
        } catch (java.io.IOException e) { }
    }

    private static void process(android.net.LocalSocket c) {
        if (ADBD != null) { toAdbd(c); return; }
        android.net.LocalSocket l = null;
        android.net.LocalServerSocket debuggers = null;
        java.io.File path = null, link = null;
        try (android.net.LocalSocket s = c) {
            int pid = s.getPeerCredentials().getPid();
            java.io.InputStream in = s.getInputStream();
            byte[] b = new byte[4096];
            int n = in.read(b);
            if (n <= 0) return;
            if (pid <= 0) pid = (int) varint(b, n, 1);
            path = new java.io.File(System.getenv("AHL_RUN") + "/jdwp/" + pid);
            path.getParentFile().mkdirs();
            try { android.system.Os.chmod(path.getParent(), 0700); } catch (android.system.ErrnoException e) { }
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
                } catch (java.io.IOException e) { return; }
            });
            String name = null;
            for (; n > 0; n = in.read(b)) {
                String now = field(b, n, 6);
                if (now != null && !now.isEmpty() && !now.equals(name) && !now.contains("/") && !now.startsWith(".")) {
                    // found by its process' name as well: AHL_RUN/jdwp/NAME links to it (ahl --debug)
                    if (link != null) link.delete();
                    link = new java.io.File(path.getParentFile(), now);
                    link.delete();
                    try { android.system.Os.symlink(String.valueOf(pid), link.getPath()); } catch (android.system.ErrnoException e) { D.warn("jdwp: " + link + ": " + e); }
                    D.log("jdwp: process " + (name = now) + " pid " + pid + ": debugger socket " + path);
                }
                else if (name == null) D.log("jdwp: process pid " + pid + ": debugger socket " + path);
            }
        } catch (java.io.IOException | RuntimeException e) {
            D.warn("jdwp: " + e);
        } finally {
            try { if (debuggers != null) debuggers.close(); if (l != null) l.close(); } catch (java.io.IOException e) { }
            if (path != null) path.delete();
            try { if (link != null && String.valueOf(path.getName()).equals(android.system.Os.readlink(link.getPath()))) link.delete(); }
            catch (android.system.ErrnoException e) { }
        }
    }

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

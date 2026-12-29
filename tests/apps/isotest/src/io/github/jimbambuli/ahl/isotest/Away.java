package io.github.jimbambuli.ahl.isotest;

import java.io.File;

/** What is left of the machine's network in the sandbox of an app that may not have it, by every way round: other processes and threads of the sandbox, their descriptors, namespaces, sockets. */
final class Away {
    /** port, name: of listeners on the machine, 127.0.0.1 and abstract */
    static void step(int port, String name) {
        for (String p : new File("/proc").list()) {
            if (!p.matches("[0-9]+")) continue;
            String who = text("/proc/" + p + "/comm").trim();
            devices(who, "/proc/" + p + "/net/dev");
            String[] threads = new File("/proc/" + p + "/task").list();
            for (String t : threads == null ? new String[0] : threads) devices(who + "-thread", "/proc/" + p + "/task/" + t + "/net/dev");
            if (Integer.parseInt(p) == android.os.Process.myPid()) continue;
            long ns = Try.call(257, -100, "/proc/" + p + "/ns/net", 0, 0);
            NsProbe.log("away " + who + " ns " + r(ns) + " join " + (ns < 0 ? "-" : r(Try.call(308, ns, 0x40000000))));
            long fd = Try.call(434, Integer.parseInt(p), 0);
            int got = 0;
            for (int i = 0; fd >= 0 && i < 256; i++) if (Try.call(438, fd, i, 0) >= 0) got++;
            NsProbe.log("away " + who + " attach " + r(Try.call(101, 0x4206, Integer.parseInt(p), 0, 0)) + " descriptors " + got + " joinpid " + (fd < 0 ? "-" : r(Try.call(308, fd, 0x40000000))));
        }
        sockets();
        NsProbe.log("away self unshare " + r(Try.call(272, 0x40000000L)) + " unshare-user " + r(Try.call(272, 0x50000000L)));
        byte[] a = new byte[16];
        a[0] = 2; a[2] = (byte) (port >> 8); a[3] = (byte) port; a[4] = 127; a[7] = 1;
        long s = Try.call(41, 2, 1, 0);
        // (e111 where nobody listens: its own loopback device is up)
        NsProbe.log("away machine tcp " + (s < 0 ? r(s) : r(Try.call(42, s, a, 16))));
        s = Try.call(41, 1, 1, 0);
        byte[] u = NsProbe.abstractName(name);
        NsProbe.log("away machine abstract " + r(Try.call(42, s, u, u.length)));
    }
    /** Its own sockets that were made in another network than its: a connected pair of messages is one the system handed it (input channels), any other came from the zygote. */
    private static void sockets() {
        long s = Try.call(41, 1, 1, 0), own = option(s, 71);   // SO_NETNS_COOKIE
        Try.call(3, s);
        int inherited = 0;
        for (int fd = 3; fd < 1024; fd++) {
            long c = option(fd, 71);
            if (c == -1 || c == own) continue;
            long type = option(fd, 3), listens = option(fd, 30);   // SO_TYPE, SO_ACCEPTCONN
            if (type == 5 && listens == 0) NsProbe.log("away handed " + fd); else { inherited++; NsProbe.log("away came " + fd + " type " + type + " listens " + listens); }
        }
        NsProbe.log("away inherited " + inherited + (own == -1 ? " no cookies" : ""));
    }
    private static long option(long fd, int name) {
        byte[] v = new byte[8], n = {8, 0, 0, 0};
        if (Try.call(55, fd, 1, name, v, n) < 0) return -1;
        return java.nio.ByteBuffer.wrap(v).order(java.nio.ByteOrder.LITTLE_ENDIAN).getLong();
    }
    private static void devices(String who, String file) {
        StringBuilder b = new StringBuilder();
        for (String l : text(file).split("\n")) if (l.contains(":")) b.append(' ').append(l.substring(0, l.indexOf(':')).trim());
        NsProbe.log("away " + who + " devices" + (b.length() == 0 ? " none" : b));
    }
    private static String text(String f) {
        try { return new String(java.nio.file.Files.readAllBytes(new File(f).toPath())); } catch (java.io.IOException e) { return ""; }
    }
    private static String r(long r) { return r >= 0 ? "OPEN" : "e" + -r; }

    /** Processes whose parent ends before them, and signals to the sandbox' first one. */
    static void orphans() throws Exception {
        for (int i = 0; i < 20; i++) new ProcessBuilder("/system/bin/sh", "-c", "(sleep 0.3 &) ; (sh -c 'kill -SEGV $$' &) ; exit 0").start().waitFor();
        Thread.sleep(2000);
        int dead = 0, left = 0;
        for (String p : new File("/proc").list()) {
            if (!p.matches("[0-9]+")) continue;
            String s = text("/proc/" + p + "/status");
            if (s.contains("State:\tZ")) dead++;
            if (s.startsWith("Name:\tsleep") || s.startsWith("Name:\tsh\n")) left++;
        }
        StringBuilder b = new StringBuilder();
        for (int sig : new int[] {1, 2, 3, 6, 9, 11, 15, 19, 17}) b.append(' ').append(sig).append('=').append(Try.call(62, 1, sig) >= 0 ? "sent" : "refused");
        Thread.sleep(500);
        NsProbe.log("orphans zombies " + dead + " left " + left + " first " + text("/proc/1/comm").trim() + " signals" + b);
    }
}

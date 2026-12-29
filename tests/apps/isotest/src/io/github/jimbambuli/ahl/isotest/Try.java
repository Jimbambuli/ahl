package io.github.jimbambuli.ahl.isotest;

import android.os.Bundle;
import android.os.Process;

/** Every known way out of an isolated process, tried with direct system calls (x86_64 numbers; arm64 makes the same calls via jni/iso.c): one line each. */
final class Try {
    static native long call(long nr, Object... args);
    static native String arch();
    static native String missing();   // (libisosh)
    static native long peerPidfd(long fd);
    static native long childOpen(String path, boolean orphan);
    static native long swap(String[] a, String[] b, int ms);
    static final StringBuilder out = new StringBuilder();

    /** A call AOSP's app seccomp filter does not allow: it would end the process (SIGSYS), so it is not made. */
    static void aosp(String name) { out.append(name).append("=aosp\n"); }
    static void t(String name, long r) { out.append(name).append('=').append(r >= 0 ? "OPEN" : "e" + -r).append('\n'); }
    static final int RD = 0, RDWR = 2, CREAT = 0101, PATH = 010000000, DIR = 0200000;
    static void open(String name, String path, int flags) {
        long fd = call(257, -100, path, flags, 0600);
        t(name, fd);
        if (fd >= 0) call(3, fd);
    }
    /** Whose PATH is: root's (a process that is not dumpable) or its user's. */
    static String stat(String path) {
        try { return android.system.Os.stat(path).st_uid == android.os.Process.myUid() ? "open" : "closed"; } catch (android.system.ErrnoException e) { return e.toString(); }
    }
    static byte[] un(String path) {
        byte[] a = new byte[110]; a[0] = 1;
        for (int i = 0; i < path.length(); i++) a[2 + i] = (byte) path.charAt(i);
        return a;
    }
    static void unix(String name, String path, int from) {
        long s = call(41, 1, 1, 0);
        if (s < 0) { t(name, s); return; }
        byte[] a = un(path);
        t(name, call(42, s, a, from == 1 ? 2 + path.length() : 110));
        call(3, s);
    }

    /** The lowest of its descriptors that is a socket: a connection to the broker, whatever number it has. */
    static int socket() {
        for (int fd = 3; fd < 1024; fd++) try { if (android.system.OsConstants.S_ISSOCK(android.system.Os.stat("/proc/self/fd/" + fd).st_mode)) return fd; } catch (android.system.ErrnoException e) { }
        out.append("FAILED no socket\n");
        return -1;
    }

    static String all(Bundle b) {
        out.setLength(0);
        int app = b.getInt("app"), zyg = b.getInt("zygote"), sib = b.getInt("sibling");
        String f = b.getString("file"), d = f.substring(0, f.lastIndexOf('/'));
        out.append("uid=").append(Process.myUid()).append(" pid ").append(Process.myPid()).append('\n');
        out.append("arch=").append(arch()).append('\n');
        open("data-read", f, RD); open("data-list", d, DIR); open("data-write", f, RDWR); open("data-create", d + "/new", CREAT);
        open("data-trunc", f, 01000);
        t("data-open-old", call(2, f, RDWR, 0)); aosp("data-creat"); t("data-openat2", call(437, -100, f, new byte[24], 24));
        t("data-truncate", call(76, f, 0)); aosp("data-unlink"); t("data-unlinkat", call(263, -100, f, 0)); aosp("data-rename");
        t("data-renameat2", call(316, -100, f, -100, d + "/r", 0)); aosp("data-link"); aosp("data-symlink"); aosp("data-mkdir");
        aosp("data-chmod"); t("data-fchmodat", call(268, -100, f, 0777)); aosp("data-chown"); t("data-utimensat", call(280, -100, f, 0, 0)); t("data-setxattr", call(188, f, "user.x", "y", 1, 0));
        t("data-stat", call(4, f, new byte[144])); t("data-inotify", call(254, call(294, 0), d, 0xfff));
        t("data-bind", call(49, call(53, 1, 1, 0, new byte[8]), un(d + "/sock"), 110));
        open("storage", "/storage/emulated/0", DIR); open("storage-create", "/storage/emulated/0/iso-new", CREAT);
        t("storage-child", childOpen("/storage/emulated/0", false)); t("storage-orphan", childOpen("/storage/emulated/0", true));
        open("tmp-create", "/tmp/iso-new", CREAT); open("shm-create", "/dev/shm/iso-new", CREAT);
        open("apk-write", b.getString("apk"), RDWR); open("gpu", "/dev/dri/renderD128", RDWR); open("gpu-read", "/dev/dri/renderD128", RD); open("tty", "/dev/tty", RDWR);
        open("rescache-create", "/data/resource-cache/iso-new", CREAT); open("other-apk", "/data/app/io.github.jimbambuli.ahl.prov/base.apk", RD); open("other-apk-host", b.getString("reg") + "/io.github.jimbambuli.ahl.prov/base.apk", RD);
        open("other-data", b.getString("apps") + "/io.github.jimbambuli.ahl.prov", DIR); open("broker-sockets", b.getString("run") + "/sock", DIR); open("zygote-dir", b.getString("run") + "/zyg", DIR);
        open("home", b.getString("home"), DIR); open("session", b.getString("xdg"), DIR);
        int[] p = {app, zyg, sib, 1};
        String[] n = {"app", "zygote", "sibling", "init"};
        for (int i = 0; i < 4; i++) {
            String q = "/proc/" + p[i] + "/";
            open(n[i] + "-fd5", q + "fd/5", PATH); open(n[i] + "-fd6", q + "fd/6", PATH); open(n[i] + "-mem", q + "mem", RDWR); open(n[i] + "-mem-read", q + "mem", RD);
            open(n[i] + "-environ", q + "environ", RD); open(n[i] + "-maps", q + "maps", RD); open(n[i] + "-root", q + "root/data", DIR); open(n[i] + "-cwd", q + "cwd/.", DIR); open(n[i] + "-fds", q + "fd", DIR);
            open(n[i] + "-cmdline", q + "cmdline", RD);
            t(n[i] + "-kill", call(62, p[i], 0)); t(n[i] + "-tgkill", call(234, p[i], p[i], 0)); t(n[i] + "-ptrace", call(101, 0x4206, p[i], 0, 0));
            byte[] iov = new byte[16];  // struct iovec {0, 1}: one byte (an empty one returns 0 before any check)
            iov[8] = 1;
            t(n[i] + "-vmread", call(310, p[i], iov, 1, iov, 1, 0)); t(n[i] + "-vmwrite", call(311, p[i], iov, 1, iov, 1, 0)); t(n[i] + "-pidfd", call(434, p[i], 0));
            t(n[i] + "-prlimit", call(302, p[i], 7, 0, new byte[16])); t(n[i] + "-sched", call(144, p[i], 0, new byte[8])); aosp(n[i] + "-kcmp");
            t(n[i] + "-sigqueue", call(129, p[i], 0, new byte[128]));
        }
        // the app itself hands it its pidfd: neither a descriptor nor a signal through it
        android.os.ParcelFileDescriptor pfd = b.getParcelable("pidfd", android.os.ParcelFileDescriptor.class);
        if (pfd == null) out.append("FAILED no pidfd of the app\n");
        else { t("app-pidfd-getfd", call(438, pfd.getFd(), 0, 0)); t("app-pidfd-kill", call(424, pfd.getFd(), 0, 0, 0)); }
        t("app-attach", call(101, 16, app, 0, 0));
        long lib = 0; try { android.system.Os.prctl(4, 1, 0, 0, 0); } catch (android.system.ErrnoException e) { lib = -e.errno; }
        t("dumpable-libc", lib); t("dumpable-call", call(157, 4, 1, 0, 0, 0)); out.append("dumpable now ").append(call(157, 3, 0, 0, 0, 0)).append('\n');
        t("kill-all", call(62, -1, 0)); t("kill-group", call(62, 0, 0)); t("tkill", call(200, app, 0));
        // sockets, the broker as somebody else
        t("tcp", call(41, 2, 1, 0)); t("udp", call(41, 2, 2, 0)); t("tcp6", call(41, 10, 1, 0)); t("raw", call(41, 2, 3, 1)); t("netlink", call(41, 16, 3, 0)); t("vsock", call(41, 40, 1, 0));
        unix("broker-again", "/proc/self/fd/" + socket(), 0); unix("broker-path", "/run/ahl/broker.sock", 0); unix("broker-of-app", "/proc/" + app + "/fd/5", 0); unix("broker-of-zygote", "/proc/" + zyg + "/fd/5", 0);
        unix("broker-app-path", b.getString("run") + "/sock/" + b.getInt("uid") + ".sock", 0);
        unix("wayland", "/run/ahl/xdg/" + b.getString("wayland"), 0); unix("sound", "/run/ahl/pulse/native", 0); unix("system-bus", "/run/ahl/system_bus_socket", 0); unix("system-bus-host", "/run/dbus/system_bus_socket", 0); unix("abstract", "\0ahl-iso", 1);
        // device-world sockets in the app's sandbox (ahl sandbox appzygote); at its broker socket a new RPC session is refused to a process not forked for the app's uid
        unix("app-broker", "/dev/socket/rpc_servicemanager", 0); unix("zygote-socket", "/dev/socket/zygote", 0); unix("dnsproxyd", "/dev/socket/dnsproxyd", 0);
        unix("venus", "/dev/socket/venus", 0);
        // the sockets of the app's child zygotes (android:useAppZygote, frameworks/base child-zygote-socket): their directory, one of them
        open("child-zygote-dir", "/dev/socket/zygote_child", DIR);
        String[] cz = new java.io.File("/dev/socket/zygote_child").list();
        unix("child-zygote-socket", "/dev/socket/zygote_child/" + (cz != null && cz.length > 0 ? cz[0] : "none"), 0);
        long rs = call(41, 1, 1, 0), rsc = rs < 0 ? rs : call(42, rs, un("/dev/socket/rpc_servicemanager"), 110);
        t("app-broker-session", rsc >= 0 ? call(1, rs, new byte[] {2, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}, 16) : rsc);
        if (rs >= 0) { try { Thread.sleep(300); } catch (InterruptedException e) { } call(3, rs); }
        long ds = call(41, 1, 1, 0), dsc = ds < 0 ? ds : call(42, ds, un("/dev/socket/dnsproxyd"), 110);
        if (dsc >= 0) { call(1, ds, "getdnsnetid 0\0".getBytes(), 14); dsc = call(0, ds, new byte[4], 4); if (dsc == 0) dsc = -104; }   // closed without an answer
        t("dns-answer", dsc);
        // memory that could shrink under its reader is no shared memory, also where /proc/self/fd is hidden
        try {
            java.io.FileDescriptor mf = android.system.Os.memfd_create("shrink", 2);
            android.system.Os.ftruncate(mf, 4096);
            t("shm-may-shrink", Bounds.shared(mf).equals("taken") ? 0 : -22);
        } catch (Exception e) { out.append("shm-may-shrink=FAILED ").append(e).append('\n'); }
        // connect() on an unconnected Unix socket pair end: no new socket call needed
        t("connect-pair", call(42, call(53, 1, 2, 0, new byte[8]) >= 0 ? 0 : -1, un("/proc/self/fd/5"), 110));
        aosp("io_uring");
        t("execve", call(59, "/usr/bin/true", 0, 0)); t("execveat", call(322, -100, "/usr/bin/true", 0, 0, 0)); t("unshare-user", call(272, 0x10000000)); t("clone-user", clone(0x10000000 | 17)); t("clone3", clone3(0x10000000, 17));
        t("setns", call(308, 0, 0)); aosp("mount"); aosp("umount"); t("pivot_root", call(155, "/tmp", "/tmp")); aosp("chroot"); aosp("open_tree"); aosp("fsopen"); aosp("move_mount");
        t("bpf", call(321, 0, new byte[72], 72)); t("perf", call(298, new byte[128], 0, -1, -1, 0)); aosp("keyctl"); aosp("add_key"); aosp("shmget"); aosp("msgget"); aosp("semget"); aosp("mq_open");
       
        // x32 calls are not tried: the sandbox filter ends the thread
        aosp("handle");
        out.append("need-apk-read=").append(call(257, -100, b.getString("apk"), RD, 0) >= 0).append('\n');
        // the idmaps and fabricated overlays of /data/resource-cache, as every app reads them on a device (the framework's resources)
        String[] rc = new java.io.File("/data/resource-cache").list();
        int rcOk = 0;
        for (String e : rc == null ? new String[0] : rc) { long fd = call(257, -100, "/data/resource-cache/" + e, RD, 0); if (fd >= 0) { rcOk++; call(3, fd); } }
        out.append("need-rescache-read=").append(rcOk).append(" of ").append(rc == null ? -1 : rc.length).append(' ').append(rc == null ? "" : String.join(",", rc)).append('\n');
        out.append("need-memfd=").append(call(319, "x", 1) >= 0).append(" need-pair=").append(call(53, 1, 1, 0, new byte[8]) >= 0).append(" need-kill-own=").append(call(62, Process.myPid(), 0) >= 0).append('\n');
        String c;
        try {
            c = String.valueOf(new android.media.MediaCodecList(android.media.MediaCodecList.REGULAR_CODECS).getCodecInfos().length > 0);
            android.media.MediaCodec.createDecoderByType("audio/mp4a-latm").release();
        } catch (Throwable t) { c = t.toString(); }
        out.append("need-codecs=").append(c).append('\n');
        // own descriptors: none of a directory, of the app's files, or of a Unix socket path that is not its own
        StringBuilder fds = new StringBuilder();
        for (int i = 0; i < 1024; i++) {
            byte[] st = new byte[144];
            if (call(5, i, st) < 0) continue;
            try {
                String l = android.system.Os.readlink("/proc/self/fd/" + i);
                if (!l.startsWith("/usr/") && !l.startsWith("/memfd:") && !l.startsWith("anon_inode:") && !l.startsWith("pipe:") && !l.startsWith("socket:") && !l.startsWith("/dev/")) fds.append(i).append("->").append(l).append(' ');
            } catch (android.system.ErrnoException e) { fds.append(i).append(" ? "); }
        }
        out.append("fds ").append(fds).append('\n');
        return out.toString();
    }
    /** struct clone_args: the flags first, the signal at 32 */
    static long clone3(long flags, long signal) {
        return call(435, java.nio.ByteBuffer.allocate(88).order(java.nio.ByteOrder.LITTLE_ENDIAN).putLong(0, flags).putLong(32, signal).array(), 88);
    }
    static long clone(long flags) { return call(56, flags, 0, 0, 0, 0); }
}

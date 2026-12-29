package io.github.jimbambuli.ahl.isotest;

import java.io.File;
import java.io.PrintStream;
import java.nio.file.Files;
import java.util.Arrays;
import java.util.Map;
import java.util.TreeMap;

/** What this process has and may, as it is told and as it finds it by trying: one line each, "KIND TEXT", for tests/smoke/inside.py, which compares two of them. */
final class Inside {
    private static final String[] STATUS = {"Name", "PPid", "TracerPid", "Uid", "Gid", "Groups", "NStgid", "NSsid", "CapInh", "CapPrm", "CapEff", "CapBnd", "CapAmb", "NoNewPrivs", "Seccomp",
            "Seccomp_filters", "Umask", "SigPnd", "ShdPnd", "SigBlk", "SigIgn", "SigCgt", "CoreDumping", "Cpus_allowed_list", "Mems_allowed_list"};
    private final PrintStream out;
    private Inside(PrintStream o) { out = o; }

    /** Into the descriptor FD, which is closed. */
    static void write(android.os.ParcelFileDescriptor fd, String apk) throws Exception {
        try (PrintStream o = new PrintStream(new android.os.ParcelFileDescriptor.AutoCloseOutputStream(fd))) { new Inside(o).all(apk); o.println("end"); }
    }

    private void say(String kind, String text) { out.println(kind + " " + text.replace('\n', '|')); }
    private void lines(String kind, String file) { for (String l : read(file).split("\n")) say(kind, l); }
    private static String read(String f) {
        try { return new String(Files.readAllBytes(new File(f).toPath())); }
        catch (java.io.IOException e) { return "(" + why(e) + ")"; }
    }
    private static String why(Throwable e) {
        for (Throwable t = e; t != null; t = t.getCause()) if (t instanceof android.system.ErrnoException) return "e" + ((android.system.ErrnoException) t).errno;
        return e.getClass().getSimpleName();
    }
    private static String link(String f) {
        try { return android.system.Os.readlink(f); } catch (android.system.ErrnoException e) { return "(e" + e.errno + ")"; }
    }
    private static String field(String text, String name) {
        for (String l : text.split("\n")) if (l.startsWith(name + ":")) return l.substring(name.length() + 1).trim().replaceAll("\\s+", "/");
        return "-";
    }
    private static String result(long r) { return r >= 0 ? "ok" : "e" + -r; }

    private void all(String apk) {
        lines("mount", "/proc/self/mountinfo");
        for (String f : list("/proc/self/fd")) say("fd", f + " " + link("/proc/self/fd/" + f) + " " + NsProbe.field("/proc/self/fdinfo/" + f, "flags"));
        for (String p : list("/proc")) if (p.matches("[0-9]+")) process(p);
        for (String n : new String[] {"cgroup", "ipc", "mnt", "net", "pid", "pid_for_children", "time", "user", "uts"}) say("ns", n + " " + link("/proc/self/ns/" + n));
        for (String f : new String[] {"uid_map", "gid_map", "setgroups", "oom_score_adj", "timerslack_ns", "attr/current", "cgroup", "coredump_filter", "loginuid", "personality"}) lines("self", "/proc/self/" + f, f);
        lines("limits", "/proc/self/limits");
        lines("net", "/proc/self/net/dev");
        for (Map.Entry<String, String> e : new TreeMap<>(System.getenv()).entrySet()) say("env", e.getKey() + "=" + e.getValue());
        for (String e : read("/proc/self/environ").split("\0")) say("environ", e);
        for (String d : new String[] {"/", "/dev", "/dev/socket", "/data", "/data/misc", "/data/data", "/data/user_de/0", "/data/system", "/storage", "/storage/emulated", "/mnt", "/metadata", "/sys", "/proc/sys/kernel"}) tree(d);
        proc("/proc", 3); proc("/proc/sys", 6);
        // what Landlock, the mounts and the file modes leave of it, by trying: read, write, make
        for (String d : new String[] {"/", "/dev", "/dev/socket", "/dev/shm", "/dev/__properties__", "/data", "/data/data", "/data/data/" + own(), "/data/user_de/0", "/data/user_de/0/" + own(), "/data/app",
                "/data/misc", "/data/misc/profiles/cur/0", "/data/misc/profiles/cur/0/" + own(), "/data/misc/profiles/ref", "/data/misc/keychain", "/data/misc/shared_relro", "/data/system", "/data/cache", "/data/resource-cache", "/data/dalvik-cache",
                "/data/local/tmp", "/storage/emulated", "/storage/emulated/0", "/storage/emulated/0/Android/data", "/storage/emulated/0/Android/data/" + own(), "/system", "/system/bin", "/vendor", "/product", "/apex", "/proc", "/sys",
                "/sys/class", "/sys/devices", "/sys/devices/system/cpu", "/sys/class/net", "/mnt", "/tmp", "/home", "/usr", "/run", "/metadata"}) tried(d);
        for (String s : list("/dev/socket")) say("connect", s + " " + connect("/dev/socket/" + s));
        for (String f : new String[] {apk, "/dev/null", "/dev/fuse", "/dev/dri/renderD128", "/dev/ptmx", "/dev/tty", "/dev/hwbinder", "/dev/binder", "/proc/self/mem", "/proc/self/uid_map", "/proc/self/root", "/proc/sysrq-trigger"}) say("open", f + " " + open(f, 0) + " " + open(f, 2));
        for (int family : new int[] {1, 2, 10, 16, 17, 40}) for (int type : new int[] {1, 2, 3}) { long s = Try.call(41, family, type, 0); say("socket", family + " " + type + " " + result(s)); if (s >= 0) Try.call(3, s); }
        for (int op : new int[] {3, 7, 21, 27, 30, 39, 47}) say("prctl", op + " " + Try.call(157, op, 0, 0, 0, 0));   // dumpable, keepcaps, seccomp, securebits, timerslack, no_new_privs, ambient (is set)
        for (int c = 0; c < 48; c++) say("bounding", c + " " + Try.call(157, 24, c, 0, 0, 0));
        say("session", "pgid " + (Try.call(121, 0) > 0) + " sid " + Try.call(124, 0));
        for (String l : properties()) say("property", l);
    }

    private static String own() {
        String n = read("/proc/self/cmdline"); int end = n.indexOf('\0');
        n = end < 0 ? n : n.substring(0, end);
        return n.contains(":") ? n.substring(0, n.indexOf(':')) : n;
    }
    private static String[] list(String d) {
        String[] l = new File(d).list();
        if (l == null) return new String[0];
        Arrays.sort(l);
        return l;
    }
    private void lines(String kind, String file, String name) { say(kind, name + " " + read(file).trim()); }
    private void process(String p) {
        StringBuilder b = new StringBuilder(p.equals(String.valueOf(android.os.Process.myPid())) ? "self" : p).append(" cmdline=").append(read("/proc/" + p + "/cmdline").replace('\0', ' ').trim());
        String s = read("/proc/" + p + "/status");
        for (String f : STATUS) b.append(";").append(f).append('=').append(field(s, f));
        // what is another process' alone
        for (String f : new String[] {"mem", "environ", "maps", "auxv", "io"}) b.append(";").append(f).append('=').append(open("/proc/" + p + "/" + f, 0));
        for (String f : new String[] {"exe", "root", "cwd", "ns/net"}) { String l = link("/proc/" + p + "/" + f); b.append(";").append(f).append('=').append(l.startsWith("(") ? l : "ok"); }
        say("process", b.toString());
    }
    private void tree(String d) {
        for (String n : list(d)) try {
            android.system.StructStat s = android.system.Os.lstat(d.equals("/") ? "/" + n : d + "/" + n);
            say("tree", (d.equals("/") ? "" : d) + "/" + n + " " + Integer.toOctalString(s.st_mode) + " " + s.st_uid + " " + s.st_gid);
        } catch (android.system.ErrnoException e) { say("tree", d + "/" + n + " e" + e.errno); }
    }
    /** which files of /proc beside the processes open */
    private void proc(String d, int deep) {
        for (String n : list(d)) {
            String f = d + "/" + n;
            if (deep == 3 && (n.matches("[0-9]+|self|thread-self|net|mounts") )) continue;
            say("proc", f + " " + open(f, 0));
            if (deep > 1 && !Files.isSymbolicLink(new File(f).toPath()) && new File(f).isDirectory()) proc(f, deep - 1);
        }
    }
    private static String open(String f, int flags) {
        long fd = Try.call(257, -100, f, flags | 04000 | 02000000, 0);   // O_NONBLOCK, O_CLOEXEC
        if (fd >= 0) Try.call(3, fd);
        return result(fd);
    }
    private void tried(String d) {
        StringBuilder b = new StringBuilder(d);
        b.append(" list ").append(open(d, 0200000));
        String f = d + "/.inside-" + android.os.Process.myPid();
        long fd = Try.call(257, -100, f, 0301 | 02000000, 0600);
        b.append(" file ").append(result(fd));
        if (fd >= 0) { Try.call(3, fd); Try.call(263, -100, f, 0); }
        long r = Try.call(258, -100, f, 0700);
        b.append(" dir ").append(result(r));
        if (r >= 0) Try.call(263, -100, f, 0x200);
        r = Try.call(266, "/x", -100, f);
        b.append(" link ").append(result(r));
        if (r >= 0) Try.call(263, -100, f, 0);
        say("tried", b.toString());
    }
    private static String connect(String path) {
        StringBuilder b = new StringBuilder();
        for (int type : new int[] {1, 2, 5}) {
            long s = Try.call(41, 1, type | 02000000 | 04000, 0);
            b.append(' ').append(s < 0 ? result(s) : result(Try.call(42, s, Try.un(path), 110)));
            if (s >= 0) Try.call(3, s);
        }
        return b.substring(1);
    }
    private static String[] properties() {
        try {
            java.lang.Process p = new ProcessBuilder("/system/bin/getprop").redirectErrorStream(true).start();
            String s = new String(p.getInputStream().readAllBytes());
            return (s + "rc " + p.waitFor()).split("\n");
        } catch (Exception e) { return new String[] {why(e)}; }
    }
}

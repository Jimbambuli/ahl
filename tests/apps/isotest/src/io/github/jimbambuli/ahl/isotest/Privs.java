package io.github.jimbambuli.ahl.isotest;

import android.app.Activity;
import android.os.Process;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.nio.file.Files;
import java.util.List;

/** Step privs (tests/smoke/newprivs.sh): an app process has no no_new_privs, as on a device, and still gains nothing: its capabilities, the mounts, programs with setuid and what a process of it could change. */
final class Privs {
    static final String[] FIELDS = {"NoNewPrivs", "Seccomp", "CapInh", "CapPrm", "CapEff", "CapBnd", "CapAmb", "Uid"};

    static String of(String status) {
        StringBuilder b = new StringBuilder();
        for (String f : FIELDS) b.append(' ').append(f).append('=').append(NsProbe.field(status, f));
        return b.toString();
    }

    static void step(Activity a) throws Exception {
        NsProbe.log("privs self" + of("/proc/self/status"));
        int zygote = -1;
        for (String p : new File("/proc").list()) {
            if (!p.matches("[0-9]+")) continue;
            String c = NsProbe.text("/proc/" + p + "/cmdline");
            if (c.startsWith("zygote")) zygote = Integer.parseInt(p);
            NsProbe.log("privs process " + (c.isEmpty() ? "?" : c.split(" ")[0]) + of("/proc/" + p + "/status"));
        }
        int n = 0;
        for (String l : Files.readAllLines(new File("/proc/self/mountinfo").toPath())) {
            n++;
            if (!("," + l.split(" ")[5] + ",").contains(",nosuid,")) NsProbe.log("privs suid-mount " + l.split(" ")[4]);
        }
        NsProbe.log("privs mounts " + n);
        // a program of the app's own with the setuid and setgid bits: it runs, with nothing more
        File f = new File(a.getFilesDir(), "cat");
        f.delete();
        try (InputStream i = new FileInputStream("/system/bin/toybox"); FileOutputStream o = new FileOutputStream(f)) { android.os.FileUtils.copy(i, o); }
        Try.call(268, -100, f.getPath(), 0755);
        NsProbe.log("privs setuid-bit " + Try.call(268, -100, f.getPath(), 06755));
        run("setuid", f.getPath(), "/proc/self/status");
        run("exec", "/system/bin/cat", "/proc/self/status");
        // file capabilities (security.capability, version 2: every one, effective) need a right the app has not
        byte[] cap = {1, 0, 0, 2, -1, -1, -1, -1, 0, 0, 0, 0, -1, 1, 0, 0, 0, 0, 0, 0};
        t("setcap", Try.call(188, f.getPath(), "security.capability", cap, 20, 0));
        // namespaces, one kind each
        long[] kind = {0x10000000L, 0x20000, 0x20000000, 0x40000000, 0x08000000, 0x04000000, 0x02000000};
        String[] name = {"user", "mnt", "pid", "net", "ipc", "uts", "cgroup"};
        for (int i = 0; i < kind.length; i++) { t("unshare-" + name[i], Try.call(272, kind[i])); t("clone-" + name[i], Try.clone(kind[i] | 17)); }
        long ns = Try.call(257, -100, "/proc/self/ns/mnt", 0, 0);
        t("setns", ns < 0 ? ns : Try.call(308, ns, 0));
        t("pivot_root", Try.call(155, "/data", "/data"));
        // ptrace of the sandbox's first process and of its zygote
        for (int p : new int[] {1, zygote}) {
            String w = p == 1 ? "init" : "zygote";
            t(w + "-ptrace", Try.call(101, 0x4206, p, 0, 0));
            open(w + "-mem", "/proc/" + p + "/mem", 2);
            byte[] iov = new byte[16];
            iov[8] = 1;
            t(w + "-vmwrite", Try.call(311, p, iov, 1, iov, 1, 0));
        }
        t("raw-socket", Try.call(41, 2, 3, 1));
        t("bpf", Try.call(321, 0, new byte[72], 72));
        // last: it cannot be taken back. An app that sets it itself has it, as on a device
        t("no-new-privs", Try.call(157, 38, 1, 0, 0, 0));
        NsProbe.log("privs after NoNewPrivs=" + NsProbe.field("/proc/thread-self/status", "NoNewPrivs"));
    }

    static void t(String what, long r) { NsProbe.log("privs try " + what + "=" + (r >= 0 ? "OPEN" : "e" + -r)); }
    static void open(String what, String path, int flags) {
        long fd = Try.call(257, -100, path, flags, 0);
        if (fd >= 0) Try.call(3, fd);
        t(what, fd);
    }
    static void run(String what, String... cmd) {
        try {
            java.lang.Process p = new ProcessBuilder(cmd).redirectErrorStream(true).start();
            StringBuilder b = new StringBuilder();
            List<String> l = new String(p.getInputStream().readAllBytes()).lines().collect(java.util.stream.Collectors.toList());
            for (String f : FIELDS) for (String x : l) if (x.startsWith(f + ":")) b.append(' ').append(f).append('=').append(x.substring(f.length() + 1).trim().replaceAll("\\s+", "/"));
            NsProbe.log("privs " + what + " rc " + p.waitFor() + (b.length() == 0 && !l.isEmpty() ? " " + l.get(0) : b));
        } catch (Exception e) { NsProbe.log("privs " + what + " FAILED " + e); }
    }
}

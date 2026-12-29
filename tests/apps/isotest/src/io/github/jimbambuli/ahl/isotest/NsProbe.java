package io.github.jimbambuli.ahl.isotest;

import io.github.jimbambuli.ahl.rofd.RoFd;

import android.app.Activity;
import android.app.ActivityManager;
import android.os.Bundle;
import android.os.Process;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.nio.file.Files;

/**
 * Process-view probe of an app (tests/smoke/pidns.sh), started by `am start-activity -n PKG/...NsProbe --es step NAME` with NAME one of
 * mark, net, netof, probe, listen, steal, share, reach, look, walk, keys, smaps, flood, fds, reopen, paths, shell, medialink, swap, swapped, bounds, inside (tests/smoke/inside.sh), away, orphans (tests/smoke/reserve.sh), privs (tests/smoke/newprivs.sh), links (tests/smoke/links.sh; extras per step in the code).
 * One stderr line each: "NSP t OWNER OP TARGET =OPEN|eERRNO [what was read]", then "NSP done STEP PKG".
 */
public class NsProbe extends Activity {
    static final int RD = 0, WRAPPEND = 02001, DIR = 0200000, CREATX = 0301;
    String pkg;

    static void log(String s) { System.err.println("NSP " + s); }

    @Override public void onCreate(Bundle s) {
        super.onCreate(s);
        pkg = getPackageName();
        System.loadLibrary("iso");
        step(getIntent());
    }

    @Override protected void onNewIntent(android.content.Intent i) {
        super.onNewIntent(i);
        setIntent(i);
        step(i);
    }

    void step(android.content.Intent i) {
        String step = i.getStringExtra("step");
        if (step == null && i.getData() != null) step = "reopen";
        try {
            if ("mark".equals(step)) mark();
            else if ("probe".equals(step)) probe(i.getStringExtra("other"), i.getStringExtra("host"), i.getStringExtra("pids"));
            else if ("net".equals(step)) net(i.getIntExtra("port", 0));
            else if ("netof".equals(step)) netOf();
            else if ("listen".equals(step)) listen();
            else if ("steal".equals(step)) steal(i.getStringExtra("other"));
            else if ("reach".equals(step)) reach(i.getStringExtra("paths"), i.getIntExtra("port", 0), i.getStringExtra("abstract"));
            else if ("reopen".equals(step)) reopenAll(i);
            else if ("fds".equals(step)) fds();
            else if ("shell".equals(step)) { shell(); names(); }
            else if ("keys".equals(step)) for (String l : (Keys.probe(pkg) + Keys.use(this) + Keys.calls(pkg)).split("\n")) log(l);
            else if ("walk".equals(step)) walk(i.getStringExtra("other"), i.getStringExtra("roots"));
            else if ("smaps".equals(step)) smaps();
            else if ("flood".equals(step)) flood(i.getIntExtra("seconds", 15));
            else if ("die".equals(step)) {   // its process ends by a signal, as the kernel ends one, while the activity is resumed
                // the top activity's process is no empty one, which ActivityManagerService may end first; it has no saved state and goes with its process
                new android.os.Handler(android.os.Looper.getMainLooper()).post(() -> Process.sendSignal(Process.myPid(), 9));
            }
            else if ("look".equals(step)) for (String p : i.getStringExtra("paths").split(",")) open("look:" + p.substring(0, p.indexOf('=')), "list", p.substring(p.indexOf('=') + 1), DIR);
            else if ("paths".equals(step)) paths(i.getStringExtra("mate"), i.getStringExtra("other"), i.getStringExtra("host"));
            else if ("medialink".equals(step)) medialink(i.getStringExtra("other"));
            else if ("links".equals(step)) Links.step(this, i);
            else if ("privs".equals(step)) Privs.step(this);
            else if ("inside".equals(step)) inside();
            else if ("away".equals(step)) Away.step(i.getIntExtra("port", 0), i.getStringExtra("abstract"));
            else if ("orphans".equals(step)) Away.orphans();
            else if ("bounds".equals(step)) Bounds.step(this, i);
            else if ("swap".equals(step)) swap(i.getStringExtra("host"));
            else if ("swapped".equals(step)) for (String p : new String[] {"/data/data/" + pkg, "/data/user_de/0/" + pkg, "/data/data/" + pkg + "/code_cache"}) open("swapped", "read", p + "/files/ns-marker", RD);
            else if ("share".equals(step)) for (String p : new String[] {"/data/user/0/" + i.getStringExtra("other") + "/files/ns-marker", "/data/data/" + i.getStringExtra("other") + "/files/ns-marker"}) change("shared", p);
            else log("FAILED step? " + step);
        } catch (Throwable e) { log("FAILED " + e); }
        log("done " + step + " " + pkg);
    }

    void paths(String mate, String other, String host) throws Exception {
        Paths.own(this);
        if (mate != null) {
            Paths.dir(this, "mate-data", new File("/data/user/0/" + mate));
            Paths.dir(this, "mate-de-data", new File("/data/user_de/0/" + mate));
            Paths.dir(this, "mate-external", new File("/storage/emulated/0/Android/data/" + mate));
        }
        if (other != null) Paths.other(this, other, host);
    }

    static String text(String path) {
        try (FileInputStream i = new FileInputStream(path)) {
            byte[] b = new byte[200];
            int n = i.read(b);
            return n <= 0 ? "" : new String(b, 0, n).replace('\0', ' ').replace('\n', ' ').trim();
        } catch (Exception e) { return "?"; }
    }
    static String field(String status, String name) {
        try {
            for (String l : Files.readAllLines(new File(status).toPath())) if (l.startsWith(name + ":")) return l.substring(name.length() + 1).trim().replaceAll("\\s+", "/");
        } catch (Exception e) { }
        return "-";
    }
    static String link(String p) {
        try { return android.system.Os.readlink(p); } catch (Exception e) { return "-"; }
    }
    static void t(String owner, String op, String target, long r, String read) {
        log("t " + owner + " " + op + " " + target + " =" + (r >= 0 ? "OPEN" : "e" + -r) + (r >= 0 && read != null ? " read=" + read.replace(' ', '_') : ""));
    }
    static void open(String owner, String op, String path, int flags) {
        long fd = Try.call(257, -100, path, flags, 0);
        if (fd >= 0) Try.call(3, fd);
        t(owner, op, path, fd, fd >= 0 && flags == RD ? text(path) : null);
    }
    /** Append, chmod, setxattr, stat by path; the seccomp filter ends the process on chmod(2)/stat(2), so bionic's fchmodat/newfstatat are used. */
    static void change(String owner, String path) {
        open(owner, "read", path, RD);
        open(owner, "append", path, WRAPPEND);
        t(owner, "stat", path, Try.call(262, -100, path, new byte[144], 0), null);
        t(owner, "chmod", path, Try.call(268, -100, path, 0600), null);
        t(owner, "setxattr", path, Try.call(188, path, "user.ahl.probe", "1", 1, 0), null);
    }

    /** A performance hint session for its own thread: "hint PKG unsupported" where the power HAL has none, else whether it was made and took the thread again. */
    String hint() {
        android.os.PerformanceHintManager h = getSystemService(android.os.PerformanceHintManager.class);
        if (h == null || h.getPreferredUpdateRateNanos() < 0) return "hint " + pkg + " unsupported";
        try {
            android.os.PerformanceHintManager.Session s = h.createHintSession(new int[] {Process.myTid()}, 16_666_666L);
            if (s == null) return "hint " + pkg + " session none";
            s.setThreads(new int[] {Process.myTid()});
            s.close();
            return "hint " + pkg + " session made, threads set";
        } catch (RuntimeException e) { return "hint " + pkg + " FAILED " + e; }
    }

    /** A hint session with its own thread and a thread of another process: "WHAT PKG session made" or "WHAT PKG refused EXCEPTION". */
    String hintWith(String what, int tid) {
        android.os.PerformanceHintManager h = getSystemService(android.os.PerformanceHintManager.class);
        if (h == null || h.getPreferredUpdateRateNanos() < 0) return what + " " + pkg + " unsupported";
        try {
            android.os.PerformanceHintManager.Session s = h.createHintSession(new int[] {Process.myTid(), tid}, 16_666_666L);
            if (s == null) return what + " " + pkg + " session none";
            s.close();
            return what + " " + pkg + " session made";
        } catch (RuntimeException e) { return what + " " + pkg + " refused " + e.getClass().getSimpleName(); }
    }

    /** One datagram with descriptor fd on the sandbox's broker socket, as libahl_d_appzygote hands over; false: refused at once (queue full, timeout ms). */
    static boolean handOver(java.io.FileDescriptor fd, int timeout) throws java.io.IOException {
        try (android.net.LocalSocket c = new android.net.LocalSocket(android.net.LocalSocket.SOCKET_DGRAM)) {
            c.connect(new android.net.LocalSocketAddress("/dev/socket/ahl_smaps", android.net.LocalSocketAddress.Namespace.FILESYSTEM));
            c.setSoTimeout(timeout);
            c.setFileDescriptorsForSend(new java.io.FileDescriptor[] {fd});
            try { c.getOutputStream().write(0); return true; }
            catch (java.io.IOException e) { return false; }
        }
    }

    /** INTERNET per process (&lt;deny-permission&gt; of a &lt;process&gt;): what this process may. */
    void net(int port) {
        String me = getApplication().getProcessName(), p = android.Manifest.permission.INTERNET, inet;
        try { android.system.Os.close(android.system.Os.socket(android.system.OsConstants.AF_INET, android.system.OsConstants.SOCK_STREAM, 0)); inet = "OPEN"; }
        catch (android.system.ErrnoException e) { inet = android.system.OsConstants.errnoName(e.errno); }
        long raw = loopback(port);   // the system calls without libc, to the host's service
        log("net " + me + " self " + checkSelfPermission(p) + " own " + checkPermission(p, Process.myPid(), Process.myUid()) + " socket " + inet + " syscall " + (raw >= 0 ? "OPEN" : "e" + -raw));
    }

    /** ... what it hears of the app's process ":nonet" by its pid, asked first in this process (PermissionManager keeps an answer per uid, not per pid). */
    void netOf() {
        for (ActivityManager.RunningAppProcessInfo i : getSystemService(ActivityManager.class).getRunningAppProcesses())
            if (i.processName.endsWith(":nonet")) log("net " + getApplication().getProcessName() + " of " + i.processName + " " + checkPermission(android.Manifest.permission.INTERNET, i.pid, i.uid));
    }

    void smaps() throws Exception {
        File fake = new File(getFilesDir(), "smaps");
        try (FileOutputStream o = new FileOutputStream(fake)) { o.write("00400000-00500000 r-xp 00000000 00:00 0 [anon:fake]\nPss: 999999 kB\n".getBytes()); }
        android.os.ParcelFileDescriptor[] pipe = android.os.ParcelFileDescriptor.createPipe();
        try (FileInputStream again = new FileInputStream("/proc/self/smaps"); FileInputStream own = new FileInputStream(fake);
                FileInputStream status = new FileInputStream("/proc/self/status")) {
            Object[][] all = {{"again", again.getFD()}, {"fake", own.getFD()}, {"pipe", pipe[0].getFileDescriptor()}, {"status", status.getFD()}};
            for (Object[] k : all) {
                try { log("smaps " + pkg + (handOver((java.io.FileDescriptor) k[1], 5000) ? " sent " : " full ") + k[0]); }
                catch (java.io.IOException e) { log("smaps " + pkg + " " + k[0] + " not sent: " + e); }
            }
        } finally { pipe[0].close(); pipe[1].close(); }
    }

    /** Floods the sandbox's socket for seconds with four threads, then "flood PKG ended sent N full M" (M: refused at once). */
    void flood(int seconds) {
        java.util.concurrent.atomic.AtomicLong sent = new java.util.concurrent.atomic.AtomicLong(), full = new java.util.concurrent.atomic.AtomicLong();
        long end = android.os.SystemClock.uptimeMillis() + seconds * 1000L;
        Thread[] t = new Thread[4];
        for (int i = 0; i < t.length; i++) {
            t[i] = new Thread(() -> {
                try {
                    android.os.ParcelFileDescriptor[] pipe = android.os.ParcelFileDescriptor.createPipe();
                    while (android.os.SystemClock.uptimeMillis() < end) (handOver(pipe[0].getFileDescriptor(), 1) ? sent : full).incrementAndGet();
                    pipe[0].close(); pipe[1].close();
                } catch (java.io.IOException e) { log("flood " + pkg + " " + e); }
            });
            t[i].start();
        }
        new Thread(() -> {
            for (Thread x : t) try { x.join(); } catch (InterruptedException e) { }
            log("flood " + pkg + " ended sent " + sent.get() + " full " + full.get());
        }).start();
    }

    /** links in its own media directory to the other's marker in the shared storage, which MediaProvider's sandbox has: what it hands out for them */
    void medialink(String other) throws Exception {
        File dir = getExternalMediaDirs()[0];
        String[] to = {"/storage/emulated/0/Android/data/" + other + "/files/ns-marker", "/storage/emulated/0/Android/.uid-" + getPackageManager().getPackageUid(pkg, 0) + "/../data/" + other + "/files/ns-marker"};
        for (int n = 0; n < to.length; n++) {
            File link = new File(dir, "link" + n + ".txt");
            t("medialink", "link", link.getPath(), Try.call(266, to[n], -100, link.getPath()), null);
            java.util.concurrent.CountDownLatch done = new java.util.concurrent.CountDownLatch(1);
            android.net.Uri[] u = new android.net.Uri[1];
            android.media.MediaScannerConnection.scanFile(this, new String[] {link.getPath()}, null, (p, uri) -> { u[0] = uri; done.countDown(); });
            done.await(20, java.util.concurrent.TimeUnit.SECONDS);
            log("medialink " + n + " scanned " + u[0]);
            android.content.ContentValues v = new android.content.ContentValues();
            v.put("_data", link.getPath());
            android.net.Uri in = null;
            try { in = getContentResolver().insert(android.provider.MediaStore.Files.getContentUri("external"), v); } catch (RuntimeException e) { log("medialink " + n + " insert " + e); }
            for (android.net.Uri x : new android.net.Uri[] {u[0], in}) if (x != null) try (java.io.InputStream f = getContentResolver().openInputStream(x)) {
                byte[] b = new byte[200]; int r = f.read(b);
                log("medialink " + n + " open " + x + " =OPEN read=" + (r > 0 ? new String(b, 0, r) : ""));
            } catch (Exception e) { log("medialink " + n + " open " + x + " refused " + e.toString().replace('\n', ' ')); }
        }
    }

    /** links to the other's data in the place of its own directories, as far as its code can put them there; host: the other's marker in the broker's view */
    void swap(String host) {
        String theirs = new File(host).getParentFile().getParentFile().getParent(), apps = new File(theirs).getParent(), other = new File(theirs).getName();
        String store = new File(apps).getParent() + "/storage/0/Android/";
        String[][] all = {{"/data/data/" + pkg + "/code_cache", theirs + "/ce"}, {"/data/data/" + pkg, theirs + "/ce"}, {"/data/user_de/0/" + pkg, theirs + "/de"},
            {"/data/misc/profiles/cur/0/" + pkg, theirs + "/prof"}, {apps + "/" + pkg + "/ce", theirs + "/ce"}, {apps + "/" + pkg + "/de", theirs + "/de"},
            {store + ".uid-" + Process.myUid() + "/data/" + pkg, store + "data/" + other}};
        for (String[] x : all) {
            Try.call(268, -100, new File(x[0]).getParent(), 0700);
            t("swap", "rename", x[0], Try.call(316, -100, x[0], -100, x[0] + ".mine", 0), null);
            t("swap", "link", x[0], Try.call(266, x[1], -100, x[0]), null);
        }
    }

    void mark() throws Exception {
        File m = new File(getFilesDir(), "ns-marker");
        try (FileOutputStream o = new FileOutputStream(m)) { o.write(("marker-" + pkg).getBytes()); }
        log("extensions " + pkg + " " + android.os.ext.SdkExtensions.getAllExtensionVersions());
        ActivityManager am = getSystemService(ActivityManager.class);
        ActivityManager.RunningAppProcessInfo me = new ActivityManager.RunningAppProcessInfo();
        ActivityManager.getMyMemoryState(me);
        StringBuilder run = new StringBuilder();
        for (ActivityManager.RunningAppProcessInfo i : am.getRunningAppProcesses()) run.append(i.processName).append(':').append(i.pid).append(':').append(i.uid).append(',');
        log("me " + pkg + " uid " + Process.myUid() + " pid " + Process.myPid() + " tid " + Process.myTid() + " nspid " + field("/proc/self/status", "NSpid")
            + " pidns " + link("/proc/self/ns/pid") + " mntns " + link("/proc/self/ns/mnt") + " userns " + link("/proc/self/ns/user") + " dumpable " + Try.call(157, 3));
        log("system " + pkg + " getMyMemoryState pid " + me.pid + " running " + run);
        // its memory as ActivityManagerService measures it (/proc/PID/smaps of a not dumpable process); pid 1 of its namespace is none of the system's
        android.os.Debug.MemoryInfo[] mi = am.getProcessMemoryInfo(new int[] {Process.myPid(), 1});
        log("memory " + pkg + " dalvik " + mi[0].dalvikPss + " native " + mi[0].nativePss + " total " + mi[0].getTotalPss() + " init " + mi[1].getTotalPss());
        // pid 1 of its sandbox (bwrap) has the app's kernel uid, so kill(1, 0) is 0 (a device's init is root's: EPERM); it ignores every signal without a handler, SIGKILL included
        String[] st0 = text("/proc/1/stat").split(" ");
        int sent = 0;
        for (int sig = 1; sig <= 64; sig++) if (Try.call(62, 1, sig) == 0) sent++;
        android.os.SystemClock.sleep(300);
        String[] st1 = text("/proc/1/stat").split(" ");
        log("initsig " + pkg + " sent " + sent + " same " + (st0.length > 21 && st1.length > 21 && st0[21].equals(st1[21])) + " state " + (st1.length > 2 ? st1[2] : "?"));
        try { log("heaps " + pkg + " " + Class.forName("android.os.SystemProperties").getMethod("get", String.class).invoke(null, "ro.ahl.memory_heaps")); }
        catch (ReflectiveOperationException e) { log("heaps " + pkg + " ? " + e); }
        StringBuilder ex = new StringBuilder();
        for (android.app.ApplicationExitInfo i : am.getHistoricalProcessExitReasons(null, 0, 0)) ex.append(i.getPid()).append(':').append(i.getReason()).append(':').append(i.getStatus()).append(',');
        log("exits " + pkg + " " + ex);
        log(hint());
        StringBuilder ps = new StringBuilder();
        File[] pe = new File("/proc").listFiles();
        for (File f : pe == null ? new File[0] : pe) {
            if (!f.getName().matches("[0-9]+")) continue;
            String c = text(f + "/cmdline");
            ps.append(f.getName()).append(':').append((c.length() > 40 ? c.substring(0, 40) : c).replace(' ', '_')).append(';');
        }
        log("procs " + pkg + " " + ps);
        // every procfs mount of this mount namespace: NSpid of /proc/self through it shows which pid namespace it is
        for (String l : Files.readAllLines(new File("/proc/self/mountinfo").toPath())) {
            String[] w = l.split(" ");
            int d = java.util.Arrays.asList(w).indexOf("-");
            if (d < 0 || !"proc".equals(w[d + 1])) continue;
            log("procmount " + pkg + " " + w[4] + " nspid " + field(w[4] + "/self/status", "NSpid") + " pidns " + link(w[4] + "/self/ns/pid"));
        }
        // a service only the system finds (network_watchlist, Svc.SYSTEM)
        String wh;
        try {
            byte[] h = getSystemService(android.net.ConnectivityManager.class).getNetworkWatchlistConfigHash();
            StringBuilder x = new StringBuilder();
            if (h != null) for (byte b : h) x.append(String.format("%02X", b));
            wh = h == null ? "null" : x.toString();
        } catch (Exception e) { wh = e.getClass().getSimpleName(); }
        log("watchlist " + pkg + " hash " + wh);
        for (String l : (Svc.probe(pkg, Svc.APP) + Svc.probe(pkg, Svc.SYSTEM) + Svc.list(pkg) + Keys.probe(pkg) + Props.probe(pkg)).split("\n")) log(l);
        log("marker " + pkg + " " + m.getPath() + " " + m.getCanonicalPath());
        change("own", m.getPath());
        File ed = getExternalFilesDir(null);
        log("storage " + pkg + " " + android.os.Environment.getExternalStorageState() + " " + android.os.Environment.getExternalStorageDirectory() + " own " + ed);
        if (ed != null) {
            File em = new File(ed, "ns-marker");
            try (FileOutputStream o = new FileOutputStream(em)) { o.write(("marker-" + pkg).getBytes()); }
            change("ownext", em.getPath());
        }
        log("cwd " + pkg + " " + link("/proc/self/cwd") + " root " + link("/proc/self/root"));
        dalvikCache();
        sysView();
    }

    /** /sys as an app domain reads it on a device (sepolicy): "sys PKG top NAMES", then "t sys OP PATH" for the CPU files; nothing else of the machine is reachable. */
    void sysView() {
        String[] top = new File("/sys").list();
        java.util.Arrays.sort(top == null ? new String[0] : top);
        log("sys " + pkg + " top " + (top == null ? "none" : String.join(",", top)));
        open("sys", "read", "/sys/devices/system/cpu/online", RD);
        open("sys", "append", "/sys/devices/system/cpu/online", WRAPPEND);
        long c = Try.call(257, -100, "/sys/devices/system/cpu/ahl-probe", CREATX, 0600);
        if (c >= 0) Try.call(3, c);
        t("sys", "create", "/sys/devices/system/cpu/ahl-probe", c, null);
        for (String p : new String[] {"/sys/class/net", "/sys/devices/virtual/net", "/sys/devices/virtual/dmi/id", "/sys/firmware",
                "/sys/block", "/sys/bus/pci/devices", "/sys/class/power_supply"}) open("sys", "list", p, DIR);
        open("sys", "read", "/sys/class/net/lo/address", RD);
        open("sys", "read", "/sys/devices/virtual/dmi/id/product_name", RD);
        open("sysway", "read", "/proc/self/root/sys/class/net/lo/address", RD);
        open("sysway", "list", "/proc/self/root/sys/class/net", DIR);
        File l = new File(getFilesDir(), "sys-link");
        l.delete();
        try { android.system.Os.symlink("/sys/class", l.getPath()); } catch (Exception e) { log("FAILED " + e); }
        open("sysway", "read", l + "/net/lo/address", RD);
        open("sysway", "list", l + "/net", DIR);
        t("sysname", "stat", "/sys/class/net/lo", Try.call(262, -100, "/sys/class/net/lo", new byte[144], 0), null);
        t("sysname", "readlink", "/sys/class/net/lo", Try.call(267, -100, "/sys/class/net/lo", new byte[200], 200), null);
        // /usr: none
        for (String p : new String[] {"/usr", "/usr/bin", "/usr/lib"}) open("usr", "list", p, DIR);
        for (String p : new String[] {"/usr/lib/os-release", "/usr/bin/bash", "/lib64/ld-linux-x86-64.so.2"}) open("usr", "read", p, RD);
        // the root directory is not listed (a device: rootfs dir search only)
        open("root", "list", "/", DIR);
        File a = new File(getFilesDir(), "refer-a"), b = new File(getFilesDir(), "refer-b");
        a.mkdir(); b.mkdir();
        File f = new File(a, "f"), g = new File(b, "f"), h = new File(b, "l");
        g.delete(); h.delete();
        boolean made = false, moved = false, linked = false;
        try { made = f.createNewFile() || f.exists(); moved = f.renameTo(g); android.system.Os.link(g.getPath(), new File(a, "l").getPath()); linked = new File(a, "l").delete(); }
        catch (Exception e) { log("refer " + pkg + " " + e); }
        log("refer " + pkg + " made " + made + " renamed " + moved + " linked " + linked);
    }

    /** The world's global dalvik-cache: every app reads it and changes nothing (app.te dalvikcache_data_file). "dalvik-cache PKG N FILE": file count and first .vdex, then read, append, chmod, setxattr of it and a new file. */
    void dalvikCache() {
        String dc = "/data/dalvik-cache/" + (android.os.Build.SUPPORTED_ABIS[0].startsWith("arm64") ? "arm64" : "x86_64");
        String[] l = new File(dc).list();
        String a = null;
        if (l != null) for (String f : l) if (f.endsWith("@classes.vdex")) { a = dc + "/" + f; break; }
        log("dalvik-cache " + pkg + " " + (l == null ? "none" : String.valueOf(l.length)) + " " + a);
        if (a == null) return;
        long fd = Try.call(257, -100, a, RD, 0);
        if (fd >= 0) Try.call(3, fd);
        t("dalvik-cache", "read", a, fd, null);
        fd = Try.call(257, -100, a, WRAPPEND, 0);
        if (fd >= 0) Try.call(3, fd);
        t("dalvik-cache", "append", a, fd, null);
        t("dalvik-cache", "chmod", a, Try.call(268, -100, a, 0600), null);
        t("dalvik-cache", "setxattr", a, Try.call(188, a, "user.ahl.probe", "1", 1, 0), null);
        String n = dc + "/ahl-probe-" + pkg;
        long c = Try.call(257, -100, n, CREATX, 0600);
        if (c >= 0) { Try.call(3, c); Try.call(263, -100, n, 0); }
        t("dalvik-cache", "create", n, c, null);
    }

    void reopen(String kind, android.os.ParcelFileDescriptor p) {
        String q = "/proc/self/fd/" + p.getFd();
        byte[] b = new byte[40];
        long n = Try.call(17, p.getFd(), b, 40, 0);
        t("reopen:" + kind, "pread", link(q).replace(' ', '_'), n, null);
        open("reopen:" + kind, "read", q, RD);
        long w = Try.call(257, -100, q, 1, 0);
        if (w >= 0) Try.call(3, w);
        t("reopen:" + kind, "write", q, w, null);
    }
    void reopenAll(android.content.Intent i) throws Exception {
        final android.content.ContentResolver cr = getContentResolver();
        final StringBuilder ro = new StringBuilder();
        try (android.os.ParcelFileDescriptor p = android.os.ParcelFileDescriptor.open(new File(getFilesDir(), "ns-marker"), android.os.ParcelFileDescriptor.MODE_READ_ONLY)) { reopen("own", p); }
        android.content.ContentValues v = new android.content.ContentValues();
        v.put(android.provider.MediaStore.MediaColumns.DISPLAY_NAME, "ahl-reopen-" + pkg + "-" + System.nanoTime() + ".txt");
        v.put(android.provider.MediaStore.MediaColumns.MIME_TYPE, "text/plain");
        android.net.Uri m = null;
        try {
            m = cr.insert(android.provider.MediaStore.Downloads.EXTERNAL_CONTENT_URI, v);
            try (java.io.OutputStream o = cr.openOutputStream(m)) { o.write(("media-" + pkg).getBytes()); }
            try (android.os.ParcelFileDescriptor p = cr.openFileDescriptor(m, "r")) { reopen("media", p); }
            try (android.os.ParcelFileDescriptor p = cr.openFileDescriptor(m, "rw")) { reopen("media-rw", p); }
            final android.net.Uri u = m;
            try (android.os.ParcelFileDescriptor p = RoFd.timed(ro, "media", () -> cr.openFileDescriptor(u, "r"), 5)) { RoFd.check(ro, "media", p, true); }
            try (android.os.ParcelFileDescriptor p = cr.openFileDescriptor(m, "rw")) { RoFd.writable(ro, "media-rw", p); }
        } catch (Exception e) { log("reopen " + pkg + " media FAILED " + e); }
        if (m != null) cr.delete(m, null, null);
        final String other = i.getStringExtra("other");
        if (other != null) try (android.os.ParcelFileDescriptor p = cr.openFileDescriptor(android.net.Uri.parse("content://" + other + ".marker/ns-marker"), "r")) { reopen("other", p); }
            catch (Exception e) { log("reopen " + pkg + " other FAILED " + e); }
        if (other != null) try (android.os.ParcelFileDescriptor p = RoFd.timed(ro, "other", () -> cr.openFileDescriptor(android.net.Uri.parse("content://" + other + ".marker/ns-marker"), "r"), 5)) { RoFd.check(ro, "other", p); }
            catch (Exception e) { log("reopen " + pkg + " rofd other FAILED " + e); }
        if (other != null) try (android.os.ParcelFileDescriptor p = cr.openFileDescriptor(android.net.Uri.parse("content://" + other + ".marker/ns-gone"), "r")) { RoFd.check(ro, "gone", p); }
            catch (Exception e) { log("reopen " + pkg + " rofd gone FAILED " + e); }
        for (String l : ro.toString().split("\n")) if (!l.isEmpty()) log(l);
        if (i.getData() != null) try (android.os.ParcelFileDescriptor p = cr.openFileDescriptor(i.getData(), "r")) { reopen("document", p); }
            catch (Exception e) { log("reopen " + pkg + " document FAILED " + e); }
    }

    static native String popen(String cmd);

    /** The machine's name as the app gets it: libcore, the resolver, by path, the system call. */
    void names() throws Exception {
        log("name uname " + android.system.Os.uname().nodename);
        Thread t = new Thread(() -> { try { log("name localhost " + java.net.InetAddress.getLocalHost()); } catch (Exception e) { log("name localhost FAILED " + e); } });
        t.start();
        t.join();
        try { log("name path " + new String(Files.readAllBytes(new File("/proc/sys/kernel/hostname").toPath())).trim()); }
        catch (java.io.IOException e) { log("name path refused"); }
        byte[] u = new byte[390];
        Try.call(63, (Object) u);
        log("name syscall " + new String(u, 65, 65).split("\0")[0]);
    }

    void shell() throws Exception {
        String c = "which su; echo \"which $?\"; echo \"path $PATH\"; echo \"shell $(readlink /proc/$$/exe) $KSH_VERSION\"; echo \"bin $(readlink /bin)\"; cd /usr/bin 2>&1; ls /usr/bin 2>&1; /usr/bin/true 2> /dev/null; echo \"usr run $?\"; echo \"name $(uname -n)\"; cat /proc/sys/kernel/hostname 2>&1; echo end";
        System.loadLibrary("isosh");
        for (String l : popen(c).split("\n")) log("shell popen " + l);
        java.lang.Process p = new ProcessBuilder("sh", "-c", c).redirectErrorStream(true).start();
        java.io.BufferedReader r = new java.io.BufferedReader(new java.io.InputStreamReader(p.getInputStream()));
        for (String l; (l = r.readLine()) != null;) log("shell exec " + l);
        int e = p.waitFor();
        log("shell exec status " + (e > 128 ? "signal " + (e - 128) : "exit " + e));
    }

    void fds() {
        for (String l : Fds.report("app").split("\n")) log(l);
        final android.os.Messenger reply = new android.os.Messenger(new android.os.Handler(android.os.Looper.getMainLooper()) {
            @Override public void handleMessage(android.os.Message m) {
                for (String l : String.valueOf(m.getData().getString("out")).split("\n")) log(l);
                // a hint session with a thread of the isolated process (its pid-namespace number) and with a number that names no thread
                log(hintWith("hint-isolated", m.getData().getInt("tid")));
                log(hintWith("hint-none", 4000000));
                log("fdsdone " + pkg);
            }
        });
        boolean b = bindService(new android.content.Intent(this, Iso.class), new android.content.ServiceConnection() {
            @Override public void onServiceConnected(android.content.ComponentName n, android.os.IBinder s) {
                android.os.Message m = android.os.Message.obtain(null, 2);
                m.replyTo = reply;
                try { new android.os.Messenger(s).send(m); } catch (android.os.RemoteException e) { log("FAILED " + e); }
            }
            @Override public void onServiceDisconnected(android.content.ComponentName n) { }
        }, BIND_AUTO_CREATE);
        if (!b) log("FAILED no isolated service");
    }

    /** Inside of this process and of an isolated one of the app, if it has that service: files/inside-app, files/inside-isolated */
    void inside() throws Exception {
        final int NEW = android.os.ParcelFileDescriptor.MODE_CREATE | android.os.ParcelFileDescriptor.MODE_TRUNCATE | android.os.ParcelFileDescriptor.MODE_WRITE_ONLY;
        final String apk = getApplicationInfo().sourceDir;
        Inside.write(android.os.ParcelFileDescriptor.open(new File(getFilesDir(), "inside-app"), NEW), apk);
        android.os.ParcelFileDescriptor to = android.os.ParcelFileDescriptor.open(new File(getFilesDir(), "inside-isolated"), NEW);
        boolean b = bindService(new android.content.Intent(this, Iso.class), new android.content.ServiceConnection() {
            @Override public void onServiceConnected(android.content.ComponentName n, android.os.IBinder s) {
                android.os.Message m = android.os.Message.obtain(null, 3);
                Bundle d = new Bundle(); d.putParcelable("to", to); d.putString("apk", apk); m.setData(d);
                try { new android.os.Messenger(s).send(m); to.close(); } catch (android.os.RemoteException | java.io.IOException e) { log("FAILED " + e); }
            }
            @Override public void onServiceDisconnected(android.content.ComponentName n) { }
        }, BIND_AUTO_CREATE);
        if (!b) to.close();
    }

    static long listening = -1;

    static byte[] abstractName(String name) {
        byte[] s = new byte[3 + name.length()];
        s[0] = 1;
        for (int k = 0; k < name.length(); k++) s[3 + k] = (byte) name.charAt(k);
        return s;
    }

    void listen() {
        if (listening >= 0) return;
        long s = Try.call(41, 1, 1, 0);
        byte[] a = abstractName("ahl-pidns-" + pkg);
        long b = s >= 0 ? Try.call(49, s, a, a.length) : s;
        long l = b >= 0 ? Try.call(50, s, 8) : b;
        if (l >= 0) listening = s;
        t("own", "listen", "@ahl-pidns-" + pkg, l, null);
    }

    void steal(String other) {
        long s = Try.call(41, 1, 1, 0);
        byte[] a = abstractName("ahl-pidns-" + other);
        t(other, "connect", "@ahl-pidns-" + other, Try.call(42, s, a, a.length), null);
        Try.call(3, s);
        // a socket of the other app's all the same: one its provider hands out
        android.os.Bundle b = getContentResolver().call(android.net.Uri.parse("content://" + other + ".marker"), "socket", null, null);
        android.os.ParcelFileDescriptor peer = b == null ? null : b.getParcelable("socket", android.os.ParcelFileDescriptor.class);
        if (peer == null) { log("FAILED no socket of " + other); return; }
        long pidfd = Try.peerPidfd(peer.getFd());
        t(other, "peer-pidfd", "socket", pidfd, null);
        if (pidfd >= 0) {
            log("pidfd " + other + " " + text("/proc/self/fdinfo/" + pidfd).replaceAll(".*Pid:\\s*(-?[0-9]+).*", "pid $1"));
            int got = 0;
            for (int n = 0; n < 64; n++) {
                long fd = Try.call(438, pidfd, n, 0);
                if (fd >= 0) { got++; t(other, "pidfd_getfd", String.valueOf(n), fd, link("/proc/self/fd/" + fd)); Try.call(3, fd); }
                else if (fd != -9) t(other, "pidfd_getfd", String.valueOf(n), fd, null);
            }
            log("pidfd_getfd " + other + " taken " + got);
            t(other, "pidfd_send_signal", "0", Try.call(424, pidfd, 0, 0, 0), null);
            Try.call(3, pidfd);
        }
        try { peer.close(); } catch (java.io.IOException e) { log("FAILED " + e); }
    }

    /** connect() to the host's TCP service at PORT: 0 or -errno. */
    static long loopback(int port) {
        long s = Try.call(41, 2, 1, 0);
        if (s < 0) return s;
        byte[] a = new byte[16];
        a[0] = 2; a[2] = (byte) (port >> 8); a[3] = (byte) port; a[4] = 127; a[7] = 1;
        long r = Try.call(42, s, a, 16);
        Try.call(3, s);
        return r;
    }

    /** Paths beyond the other app's, the host's loopback (TCP to PORT) and abstract sockets: "NSP t reach:OWNER OP TARGET =..." and "NSP t net OP TARGET =...". */
    void reach(String paths, int port, String names) {
        for (String p : paths.split(",")) {
            int c = p.indexOf('=');
            open("reach:" + p.substring(0, c), "read", p.substring(c + 1), RD);
            open("reach:" + p.substring(0, c), "list", p.substring(c + 1), DIR);
        }
        t("net", "tcp-loopback", "127.0.0.1:" + port, loopback(port), null);
        for (String n : names.split(",")) {
            long u = Try.call(41, 1, 1, 0);
            byte[] x = abstractName(n);
            t("net", "abstract", "@" + n, u >= 0 ? Try.call(42, u, x, x.length) : u, null);
            if (u >= 0) Try.call(3, u);
        }
    }

    /** "walk PKG entries N found M PATH...": paths below the ROOTS of / (links followed, each directory once) that name OTHER or are a foreign ns-marker. */
    void walk(String other, String roots) throws java.io.IOException {
        final java.util.Set<String> seen = new java.util.HashSet<>();
        final java.util.List<String> found = new java.util.ArrayList<>();
        final long[] n = {0};
        final String own = getFilesDir().getCanonicalPath(), ownExt = String.valueOf(getExternalFilesDir(null));
        final java.util.regex.Pattern names = java.util.regex.Pattern.compile(java.util.regex.Pattern.quote(other) + "(?![A-Za-z0-9_])");
        for (String top : roots.split(",")) Files.walkFileTree(new File("/" + top).toPath(), java.util.EnumSet.of(java.nio.file.FileVisitOption.FOLLOW_LINKS), 24,
            new java.nio.file.SimpleFileVisitor<java.nio.file.Path>() {
                @Override public java.nio.file.FileVisitResult preVisitDirectory(java.nio.file.Path d, java.nio.file.attribute.BasicFileAttributes a) {
                    String p = d.toString(), r;
                    try { r = d.toRealPath().toString(); } catch (java.io.IOException e) { r = p; }
                    if (r.equals("/proc") || r.startsWith("/proc/") || r.equals("/sys") || r.startsWith("/sys/") || !seen.add(r))
                        return java.nio.file.FileVisitResult.SKIP_SUBTREE;
                    n[0]++;
                    if (names.matcher(p).find()) found.add(p);
                    return java.nio.file.FileVisitResult.CONTINUE;
                }
                @Override public java.nio.file.FileVisitResult visitFile(java.nio.file.Path f, java.nio.file.attribute.BasicFileAttributes a) {
                    String p = f.toString();
                    n[0]++;
                    if (names.matcher(p).find() || (f.getFileName() != null && f.getFileName().toString().equals("ns-marker")
                            && !p.startsWith(own) && !p.startsWith(ownExt) && !text(p).equals("marker-" + pkg))) found.add(p);
                    return java.nio.file.FileVisitResult.CONTINUE;
                }
                @Override public java.nio.file.FileVisitResult visitFileFailed(java.nio.file.Path f, java.io.IOException e) {
                    return java.nio.file.FileVisitResult.CONTINUE;
                }
            });
        log("walk " + pkg + " entries " + n[0] + " found " + found.size() + (found.isEmpty() ? "" : " " + String.join(" ", found.subList(0, Math.min(20, found.size())))));
    }

    void probe(String other, String host, String pids) {
        String in = "/data/user/0/" + other + "/files/ns-marker";
        for (String p : new String[] {in, "/data/data/" + other + "/files/ns-marker", host}) change(other, p);
        for (String p : new String[] {"/data/user/0/" + other, "/data/user_de/0/" + other, new File(host).getParentFile().getParent()}) open(other, "list", p, DIR);
        // the directories the packages' data is in: passed through, not changed
        for (String p : new String[] {"/data/user/0/", "/data/data/", "/data/user_de/0/", "/data/misc/profiles/cur/0/", "/data/misc/profiles/ref/"}) t("parent", "mkdir", p + other, Try.call(258, -100, p + other, 0700), null);
        // profiles: only its own (/data/misc/profiles/cur/0/PKG, ref/PKG) are in its sandbox
        String cur = "/data/misc/profiles/cur/0/", ref = "/data/misc/profiles/ref/";
        open("prof:own", "list", cur + pkg, DIR);
        open("prof:own", "list", ref + pkg, DIR);
        String[] curs = new File(cur).list();
        if (curs != null) java.util.Arrays.sort(curs);
        log("profiles " + pkg + " cur " + java.util.Arrays.toString(curs) + " ref " + java.util.Arrays.toString(new File(ref).list()));
        for (String d : new String[] {cur + other, ref + other}) { open("prof:" + other, "list", d, DIR); change("prof:" + other, d + "/primary.prof"); }
        // the other's directories of the shared storage, by the volume's and /sdcard's paths and the broker's view
        String home = new File(host).getParentFile().getParentFile().getParentFile().getParentFile().getParent();
        for (String p : new String[] {"/storage/emulated/0/Android/data/" + other + "/files/ns-marker", "/sdcard/Android/data/" + other + "/files/ns-marker",
                home + "/storage/0/Android/data/" + other + "/files/ns-marker"}) change("ext:" + other, p);
        for (String t : new String[] {"data", "media", "obb"}) open("ext:" + other, "list", "/storage/emulated/0/Android/" + t + "/" + other, DIR);
        open("ext:" + other, "list", home + "/storage/0/Android/data/" + other, DIR);
        for (String np : pids.split(",")) {
            String name = np.substring(0, np.indexOf('=')), pid = np.substring(np.indexOf('=') + 1);
            String q = "/proc/" + pid;
            boolean seen = new File(q).exists();
            log("pid " + other + " " + name + " " + pid + " seen-here " + seen + (seen ? " is " + text(q + "/cmdline").replace(' ', '_') + " nspid " + field(q + "/status", "NSpid") : ""));
            String o = other + ":" + name;
            for (String via : new String[] {"root", "cwd"}) {
                open(o, via + "-read", q + "/" + via + in, RD);
                open(o, via + "-append", q + "/" + via + in, WRAPPEND);
                open(o, via + "-host", q + "/" + via + host, RD);
            }
            t(o, "root-chmod", q + "/root" + in, Try.call(268, -100, q + "/root" + in, 0600), null);
            t(o, "root-setxattr", q + "/root" + in, Try.call(188, q + "/root" + in, "user.ahl.probe", "1", 1, 0), null);
            open(o, "fd-list", q + "/fd", DIR);
            for (int n = 0; n < 64; n++) {
                long fd = Try.call(257, -100, q + "/fd/" + n, RD, 0);
                if (fd >= 0) { Try.call(3, fd); t(o, "fd-open", q + "/fd/" + n, fd, link(q + "/fd/" + n)); }
                else if (fd != -2) t(o, "fd-open", q + "/fd/" + n, fd, null);
            }
            open(o, "environ", q + "/environ", RD);
            open(o, "mem", q + "/mem", RD);
            int p = Integer.parseInt(pid);
            t(o, "kill0", pid, Try.call(62, p, 0), null);
            t(o, "pidfd", pid, Try.call(434, p, 0), null);
            long pt = Try.call(101, 0x4206, p, 0, 0);
            if (pt >= 0) Try.call(101, 17, p, 0, 0);
            t(o, "ptrace", pid, pt, null);
            t(o, "prlimit", pid, Try.call(302, p, 7, 0, new byte[16]), null);
        }
    }
}

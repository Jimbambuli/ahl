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
 * The process view of an app (AHL draft 8.3 §6.6, tests/smoke/pidns.sh): isoapp and isoapp2, two apps of independent uids, each
 * with a private marker file. Started by the shell (`am start-activity -n PKG/io.github.jimbambuli.ahl.isotest.NsProbe`):
 *   --es step mark    its marker (files/ns-marker, "marker-PKG"), what it is in its own pid namespace and what the system says it
 *                     is (ActivityManager: its pid, its processes), the processes and procfs mounts it sees, its own marker
 *                     read and changed
 *   --es step probe   with --es other PKG (the other app), --es host PATH (the other's marker as the broker's sandbox has it),
 *                     --es pids NAME=PID,... (pids as the broker sees them: the other's processes, the broker): the other's
 *                     marker by its paths and through /proc/PID/{root,cwd,fd} of each pid, and each pid itself, with direct
 *                     system calls (Try.call, x86_64); its own and the other's profiles (/data/misc/profiles)
 *   --es step listen  a Unix socket of the abstract namespace "ahl-pidns-PKG" it listens on, kept (an app with INTERNET: the
 *                     network namespace of the host, which every such app shares)
 *   --es step steal   with --es other PKG (an app listening): connected to the other's socket, the other's process as its pidfd
 *                     (SO_PEERPIDFD) and what that gives: its descriptors (pidfd_getfd), a signal (pidfd_send_signal)
 *   --es step share   with --es other PKG (an app of the same shared user id): the other's marker by its paths
 *   --es step reach   with --es paths OWNER=PATH,... (what is the host's, the system's packages' or a native service's: by
 *                     path), --ei port PORT (a TCP service of the host's loopback), --es abstract NAME,... (Unix sockets of the
 *                     abstract namespace: the host's, the other app's): opened, listed, connected (AHL 8.3 §6.5, §9)
 *   --es step look    with --es paths OWNER=PATH,...: each directory listed (what the app's sandbox shows of the host: its
 *                     fonts, round SF1)
 *   --es step walk    with --es other PKG, --es roots NAME,... (the entries of /, which it cannot list: as on a device, and
 *                     jni/seal.h seal_sys_view): every path its file system shows below them (symbolic links followed: /system and the
 *                     others into /app/ahl/device, /dev, /data's parents; not /proc and /sys), any that names the other app
 *                     or is a marker other than its own (AHL 8.3 §6.5: no link, device path or parent opens a way)
 *   --es step smaps   what the app's own code might hand over on the broker's /dev/socket/ahl_smaps (ahl.ProcessMemory), each
 *                     of which the broker refuses: its own /proc/self/smaps again (its process handed it over at its start),
 *                     a file of its own named smaps that claims a huge Pss, a pipe (a read that would never end), its own
 *                     /proc/self/status
 *   --es step flood   --ei seconds S: its sandbox's socket for hand-overs flooded for S seconds in the background, its line
 *                     "flood PKG ended sent N full M" at the end (another app's hand-overs are not held by it)
 *   --es step fds     the directories among its open descriptors and the zygote's variables in its environment (Fds), of
 *                     this process ("fds app ...") and of an isolated process of the app (the service Iso: "fds isolated
 *                     ..."), then "fdsdone PKG"
 *   --es step reopen  descriptors handed in, opened again by their path /proc/self/fd/N (what a native library does with a
 *                     ParcelFileDescriptor): its own file, a file of the shared storage from MediaProvider (MediaStore.Downloads),
 *                     with --es other PKG a private file of another app from its provider (Marker), and the document of the
 *                     intent's data. An intent VIEW with a document and no step (a file of the desktop, ahl.Shell.startFile) is
 *                     this step
 *   --es step paths   its own data directories as it and the framework resolve them (Paths, tests/smoke/datapath.sh); with
 *                     --es mate PKG an app of its shared user id: that one's too; with --es other PKG, --es host PATH (the
 *                     other's data as the broker's sandbox has it): what resolves of an app of another uid
 *   --es step shell   a command through bionic's popen (libisosh) and through Runtime.exec ("sh" by PATH): which su, PATH, the
 *                     shell that ran it, /bin and /usr/bin (a program of it run); "shell popen|exec LINE" each line, "shell popen|exec status ..."
 * One line each on standard error (the app's log): "NSP t OWNER OP TARGET =OPEN|eERRNO [what was read]", then "NSP done STEP PKG".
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

    /** the activity stays: its process is not an empty one, which ActivityManagerService ends first */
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
            else if ("listen".equals(step)) listen();
            else if ("steal".equals(step)) steal(i.getStringExtra("other"));
            else if ("reach".equals(step)) reach(i.getStringExtra("paths"), i.getIntExtra("port", 0), i.getStringExtra("abstract"));
            else if ("reopen".equals(step)) reopenAll(i);
            else if ("fds".equals(step)) fds();
            else if ("shell".equals(step)) shell();
            else if ("walk".equals(step)) walk(i.getStringExtra("other"), i.getStringExtra("roots"));
            else if ("smaps".equals(step)) smaps();
            else if ("flood".equals(step)) flood(i.getIntExtra("seconds", 15));
            else if ("die".equals(step)) {   // its process ends by a signal, as the kernel ends one, while the activity is resumed
                // (after this step's line): the process of the top activity is no empty one, which ActivityManagerService may end
                // first (a finished activity's, once the world has more than config_customizedMaxCachedProcesses leaves: "empty #3",
                // a record of that kill, not of the signal). The activity has no saved state and goes with its process
                // (ActivityRecord.handleAppDied), nothing starts again
                new android.os.Handler(android.os.Looper.getMainLooper()).post(() -> Process.sendSignal(Process.myPid(), 9));
            }
            else if ("look".equals(step)) for (String p : i.getStringExtra("paths").split(",")) open("look:" + p.substring(0, p.indexOf('=')), "list", p.substring(p.indexOf('=') + 1), DIR);
            else if ("paths".equals(step)) paths(i.getStringExtra("mate"), i.getStringExtra("other"), i.getStringExtra("host"));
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
    /** open(2) by path, closed at once; what it reads if it opened (FileInputStream: the content, for the log only) */
    static void open(String owner, String op, String path, int flags) {
        long fd = Try.call(257, -100, path, flags, 0);
        if (fd >= 0) Try.call(3, fd);
        t(owner, op, path, fd, fd >= 0 && flags == RD ? text(path) : null);
    }
    /** the changes of §6.5 by path: append, chmod (to the mode it has), setxattr; stat. The calls bionic makes (the app's
     *  seccomp filter, as on a device, ends the process on chmod(2) or stat(2)): fchmodat, newfstatat */
    static void change(String owner, String path) {
        open(owner, "read", path, RD);
        open(owner, "append", path, WRAPPEND);
        t(owner, "stat", path, Try.call(262, -100, path, new byte[144], 0), null);
        t(owner, "chmod", path, Try.call(268, -100, path, 0600), null);
        t(owner, "setxattr", path, Try.call(188, path, "user.ahl.probe", "1", 1, 0), null);
    }

    /** a performance hint session for its own thread (PerformanceHintManager, HintManagerService checks the tids): "hint PKG
     *  unsupported" where the power HAL has none, else whether it was made and took the thread again (setThreads) */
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

    /** a performance hint session for its own thread and thread tid of another process: "WHAT PKG session made", or
     *  "WHAT PKG refused EXCEPTION" (HintManagerService takes the threads of the caller's uid and of its isolated processes) */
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

    /** one datagram with descriptor fd on the broker's socket of its sandbox, as libahl_d_appzygote hands over at the start;
     *  false: refused at once (the queue full, timeout ms) */
    static boolean handOver(java.io.FileDescriptor fd, int timeout) throws java.io.IOException {
        try (android.net.LocalSocket c = new android.net.LocalSocket(android.net.LocalSocket.SOCKET_DGRAM)) {
            c.connect(new android.net.LocalSocketAddress("/dev/socket/ahl_smaps", android.net.LocalSocketAddress.Namespace.FILESYSTEM));
            c.setSoTimeout(timeout);
            c.setFileDescriptorsForSend(new java.io.FileDescriptor[] {fd});
            try { c.getOutputStream().write(0); return true; }
            catch (java.io.IOException e) { return false; }
        }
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

    /** its sandbox's socket flooded for seconds by four threads (a pipe with each datagram, every one refused), in the
     *  background: what another app's hand-overs meet meanwhile; then "flood PKG ended sent N full M" (M: refused at once) */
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

    void mark() throws Exception {
        File m = new File(getFilesDir(), "ns-marker");
        try (FileOutputStream o = new FileOutputStream(m)) { o.write(("marker-" + pkg).getBytes()); }
        ActivityManager am = getSystemService(ActivityManager.class);
        ActivityManager.RunningAppProcessInfo me = new ActivityManager.RunningAppProcessInfo();
        ActivityManager.getMyMemoryState(me);
        StringBuilder run = new StringBuilder();
        for (ActivityManager.RunningAppProcessInfo i : am.getRunningAppProcesses()) run.append(i.processName).append(':').append(i.pid).append(':').append(i.uid).append(',');
        log("me " + pkg + " uid " + Process.myUid() + " pid " + Process.myPid() + " tid " + Process.myTid() + " nspid " + field("/proc/self/status", "NSpid")
            + " pidns " + link("/proc/self/ns/pid") + " mntns " + link("/proc/self/ns/mnt") + " userns " + link("/proc/self/ns/user") + " dumpable " + Try.call(157, 3));
        log("system " + pkg + " getMyMemoryState pid " + me.pid + " running " + run);
        // its own memory as the system measures it (ActivityManagerService.getProcessMemoryInfo: /proc/PID/smaps of the
        // process, which is not dumpable), as the caller names its pid; pid 1 of its namespace is none of the system's
        android.os.Debug.MemoryInfo[] mi = am.getProcessMemoryInfo(new int[] {Process.myPid(), 1});
        log("memory " + pkg + " dalvik " + mi[0].dalvikPss + " native " + mi[0].nativePss + " total " + mi[0].getTotalPss() + " init " + mi[1].getTotalPss());
        // The first process of its sandbox (pid 1, the sandbox's own: bwrap) has the app's kernel uid, so the kernel lets
        // the app signal it (kill(1, 0) is 0; a device's init is root's: EPERM). It keeps from a pid namespace's first
        // process every signal of the namespace's own processes that this one has no handler for, SIGKILL and SIGSTOP
        // among them: each signal sent, and it is the same process afterwards, not stopped (it ends the sandbox with it).
        String[] st0 = text("/proc/1/stat").split(" ");
        int sent = 0;
        for (int sig = 1; sig <= 64; sig++) if (Try.call(62, 1, sig) == 0) sent++;
        android.os.SystemClock.sleep(300);
        String[] st1 = text("/proc/1/stat").split(" ");
        log("initsig " + pkg + " sent " + sent + " same " + (st0.length > 21 && st1.length > 21 && st0[21].equals(st1[21])) + " state " + (st1.length > 2 ? st1[2] : "?"));
        // the self-test's report of what that measure tells with this kernel (ahl.ProcessMemory)
        try { log("heaps " + pkg + " " + Class.forName("android.os.SystemProperties").getMethod("get", String.class).invoke(null, "ro.ahl.memory_heaps")); }
        catch (ReflectiveOperationException e) { log("heaps " + pkg + " ? " + e); }
        // the records of its earlier processes' ends, with the pids it knew them by (getHistoricalProcessExitReasons): PID:REASON:STATUS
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
        // every procfs mount of this process' mount namespace: the pid namespace it shows (NSpid of /proc/self through it:
        // one number where it is this namespace's own procfs, more where it is one of an outer namespace)
        for (String l : Files.readAllLines(new File("/proc/self/mountinfo").toPath())) {
            String[] w = l.split(" ");
            int d = java.util.Arrays.asList(w).indexOf("-");
            if (d < 0 || !"proc".equals(w[d + 1])) continue;
            log("procmount " + pkg + " " + w[4] + " nspid " + field(w[4] + "/self/status", "NSpid") + " pidns " + link(w[4] + "/self/ns/pid"));
        }
        // a service the system looks up for the app, which the app itself does not find (network_watchlist, Svc.SYSTEM):
        // ConnectivityService's hash of the watchlist's configuration, from NetworkWatchlistService
        String wh;
        try {
            byte[] h = getSystemService(android.net.ConnectivityManager.class).getNetworkWatchlistConfigHash();
            StringBuilder x = new StringBuilder();
            if (h != null) for (byte b : h) x.append(String.format("%02X", b));
            wh = h == null ? "null" : x.toString();
        } catch (Exception e) { wh = e.getClass().getSimpleName(); }
        log("watchlist " + pkg + " hash " + wh);
        // the services an app finds on a device, and some only the system finds (init's lazy artd among them)
        for (String l : (Svc.probe(pkg, Svc.APP) + Svc.probe(pkg, Svc.SYSTEM) + Svc.list(pkg) + Keys.probe(pkg) + Props.probe(pkg)).split("\n")) log(l);
        log("marker " + pkg + " " + m.getPath() + " " + m.getCanonicalPath());
        change("own", m.getPath());
        // its own directory of the shared storage (the emulated volume, StorageManagerService's): a marker there too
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

    /** /sys as an app domain reads it on a device (system/sepolicy: sysfs_devices_system_cpu, sysfs_transparent_hugepage, ...):
     *  "sys PKG top NAMES" (what /sys lists), then "t sys OP PATH": the CPU's files read, none changed or added, and nothing of the
     *  machine beyond them (network interfaces and their addresses, firmware tables, block devices, other devices) */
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
        // other ways to the same files: through its own root, and through a symbolic link of its own
        open("sysway", "read", "/proc/self/root/sys/class/net/lo/address", RD);
        open("sysway", "list", "/proc/self/root/sys/class/net", DIR);
        File l = new File(getFilesDir(), "sys-link");
        l.delete();
        try { android.system.Os.symlink("/sys/class", l.getPath()); } catch (Exception e) { log("FAILED " + e); }
        open("sysway", "read", l + "/net/lo/address", RD);
        open("sysway", "list", l + "/net", DIR);
        // what the kernel's Landlock has no right for (the named limit): a name in /sys is found, a link's target read
        t("sysname", "stat", "/sys/class/net/lo", Try.call(262, -100, "/sys/class/net/lo", new byte[144], 0), null);
        t("sysname", "readlink", "/sys/class/net/lo", Try.call(267, -100, "/sys/class/net/lo", new byte[200], 200), null);
        // /usr (owner's decision of 20.12.2026: natively none, in a Flatpak the runtime's is refused), also by the links into it
        for (String p : new String[] {"/usr", "/usr/bin", "/usr/lib"}) open("usr", "list", p, DIR);
        for (String p : new String[] {"/usr/lib/os-release", "/usr/bin/bash", "/lib64/ld-linux-x86-64.so.2"}) open("usr", "read", p, RD);
        // the root directory is not listed (a device: rootfs dir search only); files move and link between directories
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

    /** the world's global dalvik-cache (the boot dexopt's code of the apps on read-only partitions): every app reads it, as on
     *  a device (app.te: dalvikcache_data_file read and run), and changes nothing in it. "dalvik-cache PKG N FILE": the
     *  number of files listed and the first compiled code (.vdex), then read, append, chmod, setxattr of that file and a
     *  new file in the directory */
    void dalvikCache() {
        String dc = "/data/dalvik-cache/x86_64";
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

    /** a descriptor handed in: read through it, its path, and opened again by /proc/self/fd/N for reading and for writing */
    void reopen(String kind, android.os.ParcelFileDescriptor p) {
        String q = "/proc/self/fd/" + p.getFd();
        byte[] b = new byte[40];
        long n = Try.call(17, p.getFd(), b, 40, 0);   // pread64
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
            final android.net.Uri u = m;   // AHL 8.3 §15: MediaProvider's descriptor "r" stays read only, "rw" writes
            try (android.os.ParcelFileDescriptor p = RoFd.timed(ro, "media", () -> cr.openFileDescriptor(u, "r"), 5)) { RoFd.check(ro, "media", p); }
            try (android.os.ParcelFileDescriptor p = cr.openFileDescriptor(m, "rw")) { RoFd.writable(ro, "media-rw", p); }
        } catch (Exception e) { log("reopen " + pkg + " media FAILED " + e); }
        if (m != null) cr.delete(m, null, null);
        final String other = i.getStringExtra("other");
        if (other != null) try (android.os.ParcelFileDescriptor p = cr.openFileDescriptor(android.net.Uri.parse("content://" + other + ".marker/ns-marker"), "r")) { reopen("other", p); }
            catch (Exception e) { log("reopen " + pkg + " other FAILED " + e); }
        // the other app's private marker from its provider (a FileProvider's case) stays read only here
        if (other != null) try (android.os.ParcelFileDescriptor p = RoFd.timed(ro, "other", () -> cr.openFileDescriptor(android.net.Uri.parse("content://" + other + ".marker/ns-marker"), "r"), 5)) { RoFd.check(ro, "other", p); }
            catch (Exception e) { log("reopen " + pkg + " rofd other FAILED " + e); }
        if (other != null) try (android.os.ParcelFileDescriptor p = cr.openFileDescriptor(android.net.Uri.parse("content://" + other + ".marker/ns-gone"), "r")) { RoFd.check(ro, "gone", p); }
            catch (Exception e) { log("reopen " + pkg + " rofd gone FAILED " + e); }
        for (String l : ro.toString().split("\n")) if (!l.isEmpty()) log(l);
        if (i.getData() != null) try (android.os.ParcelFileDescriptor p = cr.openFileDescriptor(i.getData(), "r")) { reopen("document", p); }
            catch (Exception e) { log("reopen " + pkg + " document FAILED " + e); }
    }

    static native String popen(String cmd);

    void shell() throws Exception {
        String c = "which su; echo \"which $?\"; echo \"path $PATH\"; echo \"shell $(readlink /proc/$$/exe) $KSH_VERSION\"; echo \"bin $(readlink /bin)\"; ls -d /usr/bin 2>&1; /usr/bin/true 2> /dev/null; echo \"usr run $?\"; echo end";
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
                // a hint session with a thread of that isolated process of the app (its number in the app's pid namespace),
                // and with a number that names no thread there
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

    static long listening = -1;   // the socket of listen, kept

    static byte[] abstractName(String name) {   // sockaddr_un of the abstract namespace
        byte[] s = new byte[3 + name.length()];
        s[0] = 1;   // AF_UNIX
        for (int k = 0; k < name.length(); k++) s[3 + k] = (byte) name.charAt(k);
        return s;
    }

    void listen() {
        if (listening >= 0) return;
        long s = Try.call(41, 1, 1, 0);   // socket(AF_UNIX, SOCK_STREAM)
        byte[] a = abstractName("ahl-pidns-" + pkg);
        long b = s >= 0 ? Try.call(49, s, a, a.length) : s;
        long l = b >= 0 ? Try.call(50, s, 8) : b;
        if (l >= 0) listening = s;
        t("own", "listen", "@ahl-pidns-" + pkg, l, null);
    }

    void steal(String other) {
        long s = Try.call(41, 1, 1, 0);
        byte[] a = abstractName("ahl-pidns-" + other);
        long c = Try.call(42, s, a, a.length);
        t(other, "connect", "@ahl-pidns-" + other, c, null);
        if (c < 0) { Try.call(3, s); return; }
        long pidfd = Try.peerPidfd(s);   // SO_PEERPIDFD: the listening process
        t(other, "peer-pidfd", "@ahl-pidns-" + other, pidfd, null);
        if (pidfd >= 0) {
            log("pidfd " + other + " " + text("/proc/self/fdinfo/" + pidfd).replaceAll(".*Pid:\\s*(-?[0-9]+).*", "pid $1"));
            int got = 0;
            for (int n = 0; n < 64; n++) {
                long fd = Try.call(438, pidfd, n, 0);   // pidfd_getfd
                if (fd >= 0) { got++; t(other, "pidfd_getfd", String.valueOf(n), fd, link("/proc/self/fd/" + fd)); Try.call(3, fd); }
                else if (fd != -9) t(other, "pidfd_getfd", String.valueOf(n), fd, null);   // EBADF: no such descriptor there
            }
            log("pidfd_getfd " + other + " taken " + got);
            t(other, "pidfd_send_signal", "0", Try.call(424, pidfd, 0, 0, 0), null);
            Try.call(3, pidfd);
        }
        Try.call(3, s);
    }

    /** paths beyond the other app's (opened and listed by path), the host's loopback (a TCP connection to PORT) and the
     *  abstract namespace (a connection to each NAME): "NSP t reach:OWNER OP TARGET =..." and "NSP t net OP TARGET =..." */
    void reach(String paths, int port, String names) {
        for (String p : paths.split(",")) {
            int c = p.indexOf('=');
            open("reach:" + p.substring(0, c), "read", p.substring(c + 1), RD);
            open("reach:" + p.substring(0, c), "list", p.substring(c + 1), DIR);
        }
        long s = Try.call(41, 2, 1, 0);   // socket(AF_INET, SOCK_STREAM)
        byte[] a = new byte[16];   // sockaddr_in 127.0.0.1:port
        a[0] = 2; a[2] = (byte) (port >> 8); a[3] = (byte) port; a[4] = 127; a[7] = 1;
        t("net", "tcp-loopback", "127.0.0.1:" + port, s >= 0 ? Try.call(42, s, a, 16) : s, null);
        if (s >= 0) Try.call(3, s);
        for (String n : names.split(",")) {
            long u = Try.call(41, 1, 1, 0);
            byte[] x = abstractName(n);
            t("net", "abstract", "@" + n, u >= 0 ? Try.call(42, u, x, x.length) : u, null);
            if (u >= 0) Try.call(3, u);
        }
    }

    /** "walk PKG entries N found M PATH...": the paths of its file system below the entries ROOTS of / (links followed, each directory once by its real
     *  path) that name OTHER or are a file ns-marker outside its own data and storage */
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
        // the other's marker by its paths: as in its sandbox, as the broker's sandbox has it, and its data directories
        for (String p : new String[] {in, "/data/data/" + other + "/files/ns-marker", host}) change(other, p);
        for (String p : new String[] {"/data/user/0/" + other, "/data/user_de/0/" + other, new File(host).getParentFile().getParent()}) open(other, "list", p, DIR);
        // the profiles (installd's directories, ahl.StandIns, box.sh appzygote): its own current ones at
        // /data/misc/profiles/cur/0/PKG, the only package there; the other's current and reference ones are not in its sandbox
        String cur = "/data/misc/profiles/cur/0/", ref = "/data/misc/profiles/ref/";
        open("prof:own", "list", cur + pkg, DIR);
        String[] curs = new File(cur).list();
        if (curs != null) java.util.Arrays.sort(curs);
        log("profiles " + pkg + " cur " + java.util.Arrays.toString(curs) + " ref " + (new File(ref).exists() ? "there" : "none"));
        for (String d : new String[] {cur + other, ref + other}) { open("prof:" + other, "list", d, DIR); change("prof:" + other, d + "/primary.prof"); }
        // the other's directories of the shared storage (AHL 8.3 §6.5): by the volume's paths, /sdcard's, and the data
        // directory's (the broker's view: host is AHL_HOME/apps/OTHER/ce/files/ns-marker, the storage AHL_HOME/storage/0)
        String home = new File(host).getParentFile().getParentFile().getParentFile().getParentFile().getParent();
        for (String p : new String[] {"/storage/emulated/0/Android/data/" + other + "/files/ns-marker", "/sdcard/Android/data/" + other + "/files/ns-marker",
                home + "/storage/0/Android/data/" + other + "/files/ns-marker"}) change("ext:" + other, p);
        for (String t : new String[] {"data", "media", "obb"}) open("ext:" + other, "list", "/storage/emulated/0/Android/" + t + "/" + other, DIR);
        open("ext:" + other, "list", home + "/storage/0/Android/data/" + other, DIR);
        // through the procfs entries of each pid named (as the broker sees them) and of the other's own numbers
        for (String np : pids.split(",")) {
            String name = np.substring(0, np.indexOf('=')), pid = np.substring(np.indexOf('=') + 1);
            String q = "/proc/" + pid;
            boolean seen = new File(q).exists();
            // a number this process sees is one of its own sandbox (its procfs, procmount): which one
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
                else if (fd != -2) t(o, "fd-open", q + "/fd/" + n, fd, null);   // ENOENT: no such fd or no such process, not listed
            }
            open(o, "environ", q + "/environ", RD);
            open(o, "mem", q + "/mem", RD);
            int p = Integer.parseInt(pid);
            t(o, "kill0", pid, Try.call(62, p, 0), null);
            t(o, "pidfd", pid, Try.call(434, p, 0), null);
            long pt = Try.call(101, 0x4206, p, 0, 0);   // PTRACE_SEIZE, at once PTRACE_DETACH
            if (pt >= 0) Try.call(101, 17, p, 0, 0);
            t(o, "ptrace", pid, pt, null);
            t(o, "prlimit", pid, Try.call(302, p, 7, 0, new byte[16]), null);
        }
    }
}

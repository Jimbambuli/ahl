package io.github.jimbambuli.ahl.isotest;

import android.content.Context;
import android.content.Intent;
import android.net.LocalSocket;
import android.net.LocalSocketAddress;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.system.Os;
import android.system.OsConstants;
import java.io.File;
import java.io.FileOutputStream;
import java.util.ArrayList;
import java.util.List;

/** What one app does must not keep the system from serving the others (tests/smoke/bounds.sh), step bounds, extra what; lines "NSP bounds WHAT ...". */
final class Bounds {
    private static final int SYMLINKAT = 266, MKNODAT = 259, KILL = 62, OPENAT = 257;
    private static final List<Object> held = new java.util.concurrent.CopyOnWriteArrayList<>();   // connect() may still add

    private static volatile int round;   // of connect: ended by release

    static void step(NsProbe a, Intent i) throws Exception {
        String what = i.getStringExtra("what"), other = i.getStringExtra("other");
        switch (what) {
            case "link": NsProbe.log("bounds link " + Try.call(SYMLINKAT, i.getStringExtra("to"), -100, "/data/root")); break;
            case "take": take(a, other, i.getStringExtra("file")); break;
            case "copies": copies(a, other); break;
            case "connect": connect(i.getStringExtra("socket"), i.getIntExtra("n", 0), i.getBooleanExtra("header", false)); break;
            case "release": round++; for (Object o : held) ((java.io.Closeable) o).close(); held.clear(); break;
            case "fwmark": fwmark(); break;
            case "dns": dns(); break;
            case "shrink": shrink(); break;
            case "give": give(a, other, i.getIntExtra("n", 0)); break;
            case "deaf": deaf(a); break;
            case "tempo": tempo(); break;
            case "cast": cast(a, other, i.getIntExtra("n", 0)); break;
            case "userns": NsProbe.log("bounds userns " + run("/system/bin/unshare", "-U", "/system/bin/true")); break;
            case "stop": {   // the zygote, its sandbox' first process, does not hear it
                long r = Try.call(KILL, Os.getppid(), 19); Thread.sleep(300);
                NsProbe.log("bounds stop " + r + " state " + NsProbe.field("/proc/" + Os.getppid() + "/status", "State")); break;
            }
            case "second": second(a); NsProbe.log("bounds asked"); break;
            case "rename":
                NsProbe.log("bounds rename " + new File("/dev/socket/zygote").delete() + " " + Try.call(SYMLINKAT, "/dev/socket/zygote", -100, "/dev/socket/zygote"));
                second(a); break;
            default: throw new IllegalArgumentException(what);
        }
        NsProbe.log("done bounds-" + what + " " + a.getPackageName());
    }

    /** its isolated service: another process of its zygote */
    private static void second(NsProbe a) {
        a.bindService(new Intent(a, Iso.class), new android.content.ServiceConnection() {
            public void onServiceConnected(android.content.ComponentName n, android.os.IBinder b) { NsProbe.log("bounds second " + a.getPackageName()); }
            public void onServiceDisconnected(android.content.ComponentName n) { }
        }, Context.BIND_AUTO_CREATE);
    }

    private static ParcelFileDescriptor open(NsProbe a, String other, String file) throws Exception {
        ParcelFileDescriptor p = a.getContentResolver().openFileDescriptor(Uri.parse("content://" + other + ".marker/" + file), "r");
        if (p == null) throw new java.io.FileNotFoundException("none");
        return p;
    }

    /** a file of the other app: the time, its size and blocks, whether it is the reader's (a read-only mount), what is above a directory */
    private static void take(NsProbe a, String other, String file) {
        long t = System.nanoTime();
        String r;
        try (ParcelFileDescriptor p = open(a, other, file)) {
            android.system.StructStat s = Os.fstat(p.getFileDescriptor());
            r = "size " + s.st_size + " blocks " + s.st_blocks + " rdonly " + ((Os.fstatvfs(p.getFileDescriptor()).f_flag & OsConstants.ST_RDONLY) != 0)
                    + " flags " + Integer.toOctalString(Os.fcntlInt(p.getFileDescriptor(), OsConstants.F_GETFL, 0) & OsConstants.O_NONBLOCK)
                    + " above " + Try.call(OPENAT, p.getFd(), "../..", 0200000, 0);
        } catch (Exception e) { r = "refused " + e.getClass().getSimpleName(); }
        NsProbe.log("bounds take " + file + " ms " + (System.nanoTime() - t) / 1000000 + " " + r);
    }

    /** copies of the other app's removed file of 1 MB, kept: how many until it is refused, and whether there are some again once they are closed */
    private static void copies(NsProbe a, String other) throws Exception {
        for (int round = 0; round < 2; round++) {
            List<ParcelFileDescriptor> l = new ArrayList<>();
            try { while (l.size() < 200) l.add(open(a, other, "ns-gone-1m")); } catch (Exception e) { }
            NsProbe.log("bounds copies " + l.size());
            for (ParcelFileDescriptor p : l) p.close();
            Thread.sleep(2000);
        }
    }

    /** n connections to the socket, nothing sent or with the header a new RPC session starts with, kept until the step release */
    private static void connect(String socket, int n, boolean header) {
        Thread t = new Thread(() -> {
            int k = 0, mine = round;
            try { for (; k < n; k++) { LocalSocket s = to(socket); if (mine != round) { s.close(); return; } held.add(s); if (header) s.getOutputStream().write(new byte[] {2, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}); } } catch (java.io.IOException e) { NsProbe.log("bounds connect " + socket + " " + k + " " + e); }
        });
        t.setDaemon(true); t.start();   // connect() waits while the socket's queue is full
        try { t.join(10000); } catch (InterruptedException e) { }
        NsProbe.log("bounds connect " + socket + " " + held.size());
    }

    private static LocalSocket to(String socket) throws java.io.IOException {
        LocalSocket s = new LocalSocket(LocalSocket.SOCKET_STREAM);
        s.connect(new LocalSocketAddress(socket, LocalSocketAddress.Namespace.FILESYSTEM));
        return s;
    }

    /** a command of netd's client (FwmarkCommand: four ints and an address, 44 bytes) that asks for nothing: its answer within 5 s */
    private static void fwmark() {
        String r;
        try (LocalSocket s = to("/dev/socket/fwmarkd")) {
            s.setSoTimeout(5000);
            s.getOutputStream().write(java.nio.ByteBuffer.allocate(44).order(java.nio.ByteOrder.nativeOrder()).putInt(99).array());
            r = "answered " + new java.io.DataInputStream(s.getInputStream()).readInt();
        } catch (java.io.IOException e) { r = "none " + e; }
        NsProbe.log("bounds fwmark " + r);
    }

    /** a query of the app's own at its dnsproxyd: answered within 5 s */
    private static void dns() {
        String r;
        try (LocalSocket s = to("/dev/socket/dnsproxyd")) {
            s.setSoTimeout(5000);
            s.getOutputStream().write("getdnsnetid 0\0".getBytes());
            r = s.getInputStream().read() >= 0 ? "answered" : "closed";
        } catch (java.io.IOException e) { r = "none " + e; }
        NsProbe.log("bounds dns " + r);
    }

    /** shared memory of another process's making: taken only if its size is fixed */
    private static void shrink() throws Exception {
        java.io.FileDescriptor f = Os.memfd_create("shrink", 2);   // MFD_ALLOW_SEALING
        Os.ftruncate(f, 4096);
        String open = shared(f);
        Os.fcntlInt(f, 1033, 6);   // F_ADD_SEALS, F_SEAL_SHRINK | F_SEAL_GROW
        android.os.SharedMemory own = android.os.SharedMemory.create("own", 4096);
        NsProbe.log("bounds shrink open " + open + " sealed " + shared(f) + " own " + own.getSize());
    }

    static String shared(java.io.FileDescriptor f) throws Exception {
        try (ParcelFileDescriptor p = ParcelFileDescriptor.dup(f); android.os.SharedMemory m = android.os.SharedMemory.fromFileDescriptor(p)) { return "taken"; }
        catch (IllegalArgumentException e) { return "refused"; }
    }

    /** n binders of this process for the other app, which keeps them (hold) */
    private static void give(NsProbe a, String other, int n) {
        int kept = 0;
        for (int at = 0; at < n; at += 500) {
            android.os.Bundle b = new android.os.Bundle();
            for (int k = at; k < Math.min(n, at + 500); k++) { android.os.Binder x = new android.os.Binder(); given.add(x); b.putBinder("b" + k, x); }
            kept = a.getContentResolver().call(Uri.parse("content://" + other + ".marker"), "hold", null, b).getInt("kept");
        }
        NsProbe.log("bounds give " + kept);
    }

    private static final List<Object> given = new ArrayList<>();
    private static final java.util.concurrent.atomic.AtomicInteger dead = new java.util.concurrent.atomic.AtomicInteger();

    /** the provider's side (Marker) of give: how many it keeps; says when all of them have died */
    static android.os.Bundle hold(android.os.Bundle b) throws android.os.RemoteException {
        for (String k : b.keySet()) {
            android.os.IBinder x = b.getBinder(k);
            synchronized (given) { given.add(x); }
            x.linkToDeath(() -> { if (dead.incrementAndGet() == given.size()) NsProbe.log("bounds deaths " + dead.get()); }, 0);
        }
        android.os.Bundle r = new android.os.Bundle();
        r.putInt("kept", given.size());
        return r;
    }

    /** microseconds a call of the system's takes: with a reply, oneway (500, then one with a reply), oneway of 16 KB (10), with a reply from 4 threads at once; the best of 5 */
    private static void tempo() throws Exception {
        android.os.IBinder x = (android.os.IBinder) Class.forName("android.os.ServiceManager").getMethod("getService", String.class).invoke(null, "activity");
        StringBuilder r = new StringBuilder();
        for (int kind = 0; kind < 4; kind++) {
            int k = kind, n = kind == 2 ? 10 : 500, threads = kind == 3 ? 4 : 1;
            long best = Long.MAX_VALUE;
            for (int round = 0; round < 5; round++) {
                Thread[] t = new Thread[threads];
                long from = System.nanoTime();
                for (int j = 0; j < threads; j++) {
                    t[j] = new Thread(() -> { try { for (int i = 0; i < 2000; i++) if (k == 0 || k == 3 || i % n == n - 1) x.pingBinder(); else oneway(x, k == 2 ? 16384 : 16); } catch (Exception e) { NsProbe.log("bounds tempo " + e); } });
                    t[j].start();
                }
                for (Thread j : t) j.join();
                best = Math.min(best, (System.nanoTime() - from) / 2000);
            }
            r.append(k == 0 ? "" : " ").append(best / 1000.0);
        }
        NsProbe.log("bounds tempo " + r);
    }

    private static void oneway(android.os.IBinder x, int size) throws android.os.RemoteException {
        android.os.Parcel p = android.os.Parcel.obtain();
        p.writeByteArray(new byte[size]);
        for (;;) try { x.transact(android.os.IBinder.PING_TRANSACTION, p, null, android.os.IBinder.FLAG_ONEWAY); break; }
            catch (android.os.DeadObjectException e) { android.os.SystemClock.sleep(1); }   // too many wait, as on a device
        p.recycle();
    }

    /** receives broadcasts, then its process stops and reads nothing any more */
    private static void deaf(NsProbe a) {
        a.getApplicationContext().registerReceiver(new android.content.BroadcastReceiver() {
            public void onReceive(Context c, Intent i) { }
        }, new android.content.IntentFilter("io.github.jimbambuli.ahl.BOUNDS"), Context.RECEIVER_EXPORTED);
        new android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(() -> Try.call(KILL, android.os.Process.myPid(), 19), 2000);
    }

    /** n broadcasts of 400 KB to the other app */
    private static void cast(NsProbe a, String other, int n) {
        for (int k = 0; k < n; k++) a.sendBroadcast(new Intent("io.github.jimbambuli.ahl.BOUNDS").setPackage(other).putExtra("b", new byte[400 << 10]));
        NsProbe.log("bounds cast " + n);
    }

    private static String run(String... cmd) throws Exception {
        Process p = new ProcessBuilder(cmd).redirectErrorStream(true).start();
        String out = new String(p.getInputStream().readAllBytes()).trim().replace('\n', ' ');
        return "rc " + p.waitFor() + " " + out;
    }

    /** the provider's side (Marker): its files that are more than a file */
    static ParcelFileDescriptor provide(File dir, String name) throws Exception {
        File f = new File(dir, "bounds-" + name);
        if (name.equals("ns-dir")) return ParcelFileDescriptor.adoptFd((int) Try.call(OPENAT, -100, dir.getPath(), 0200000, 0));
        try (FileOutputStream o = new FileOutputStream(f)) {
            if (name.equals("ns-hole")) o.getChannel().position((6L << 30) - 1).write(java.nio.ByteBuffer.allocate(1));
            else o.write(new byte[1 << 20]);
        }
        ParcelFileDescriptor p = ParcelFileDescriptor.open(f, ParcelFileDescriptor.MODE_READ_ONLY);
        f.delete();
        if (name.equals("ns-pipe")) Try.call(MKNODAT, -100, f.getPath() + " (deleted)", 0010600, 0);
        return p;
    }
}

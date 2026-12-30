package io.github.jimbambuli.ahl.isotest;

import android.app.Activity;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.ServiceConnection;
import android.os.Bundle;
import android.os.Handler;
import android.os.IBinder;
import android.os.Message;
import android.os.Messenger;
import android.os.Process;
import java.io.File;
import java.io.FileOutputStream;

/** The app the isolated processes belong to: a secret file; log lines "ISO ..." (iso.sh). */
public class Main extends Activity {
    static void log(String s) { System.err.println("ISO " + s); }
    File secret;
    @Override public void onCreate(Bundle s) {
        super.onCreate(s);
        android.widget.TextView v = new android.widget.TextView(this); v.setText("Isolated processes"); setContentView(v);
        try {
            secret = new File(getFilesDir(), "secret");
            try (FileOutputStream o = new FileOutputStream(secret)) { o.write("secret".getBytes()); }
            log("app pid " + Process.myPid() + " uid " + Process.myUid() + " other apk " + new File("/data/app/io.github.jimbambuli.ahl.prov/base.apk").exists()
                + " host " + new File(System.getenv("AHL_REG") + "/io.github.jimbambuli.ahl.prov/base.apk").exists() + "," + new File(System.getenv("AHL_APPS") + "/io.github.jimbambuli.ahl.prov").exists()
                + "," + new File(System.getenv("AHL_RUN") + "/sock").exists() + " packages " + java.util.Arrays.toString(new File("/data/app").list()));
        } catch (java.io.IOException e) { log("FAILED " + e); }
        try { log("protection " + Class.forName("android.os.SystemProperties").getMethod("get", String.class).invoke(null, "ro.ahl.isolated_protection")); }
        catch (ReflectiveOperationException e) { log("protection ? " + e); }
        String alone = getIntent().getStringExtra("native");   // only that service of native code (part nativezygote)
        if (alone != null) { log("asks for " + alone); natives(alone, () -> { }); return; }
        // if asked, open to every process of its kernel uid unless a confinement refuses it
        System.loadLibrary("iso");
        if (getIntent().getBooleanExtra("dumpable", false)) try { android.system.Os.prctl(4 /* PR_SET_DUMPABLE */, 1, 0, 0, 0); } catch (android.system.ErrnoException e) { log("FAILED " + e); }
        log("dumpable app " + Try.call(157, 3, 0, 0, 0, 0) + " zygote " + Try.stat("/proc/" + android.system.Os.getppid() + "/environ"));
        // Landlock layer of the sandbox' /sys view (seal.h seal_sys_view): under it / is not listed, as on a device
        log("root " + (new File("/").list() == null ? "refused" : "listed"));
        // two instances of one isolated service, then one with useAppZygote; the second and the app zygote's try every way, the first is their sibling
        bind(new Intent(this, Iso.class), "a", x -> {
            int sib = x;
            bind(new Intent(this, Iso.class), "b", y -> log("instances " + (sib != y ? "two processes" : "FAILED one process")), 1, sib);
            bind(new Intent(this, IsoZ.class), null, z -> { }, 1, sib);
        }, 0, 0);
    }
    int pending = 2;
    /** The other way: what the app reaches of its isolated process PID (another uid on a device; here the same kernel uid, process not dumpable). */
    static void toward(int pid) {
        System.loadLibrary("iso");
        String q = "/proc/" + pid + "/";
        StringBuilder o = new StringBuilder();
        String[][] f = {{"mem", "mem"}, {"environ", "environ"}, {"maps", "maps"}, {"root", "root/."}, {"cwd", "cwd/."}, {"fd", "fd"}};
        for (String[] e : f) { long fd = Try.call(257, -100, q + e[1], 0, 0); if (fd >= 0) Try.call(3, fd); o.append(e[0]).append('=').append(fd >= 0 ? "OPEN" : "e" + -fd).append(' '); }
        byte[] iov = new byte[16];  // struct iovec {0, 1}: one byte at address 0 (EPERM if refused, else EFAULT)
        iov[8] = 1;
        long r = Try.call(310, pid, iov, 1, iov, 1, 0);
        o.append("vmread=").append(r >= 0 ? "OPEN" : "e" + -r).append(' ');
        long pfd = Try.call(434, pid, 0), g = pfd >= 0 ? Try.call(438, pfd, 0, 0) : pfd;
        if (g >= 0) Try.call(3, g);
        if (pfd >= 0) Try.call(3, pfd);
        o.append("pidfd_getfd=").append(g >= 0 ? "OPEN" : "e" + -g).append(' ');
        long k = Try.call(62, pid, 0);
        o.append("kill0=").append(k >= 0 ? "OPEN" : "e" + -k);
        log("toward " + o);
    }
    /** The app itself at its native zygote's socket: "OPEN" if that keeps the connection, "e104" if it ends it. */
    static String served() {
        long fd = Try.call(41, 1, 5, 0), r = fd < 0 ? fd : Try.call(42, fd, Try.un("/dev/socket/zygote_next"), 110);
        if (fd < 0 || r < 0) return "e" + -r;
        try (android.os.ParcelFileDescriptor p = android.os.ParcelFileDescriptor.adoptFd((int) fd)) {
            android.system.StructPollfd at = new android.system.StructPollfd();
            at.fd = p.getFileDescriptor(); at.events = (short) android.system.OsConstants.POLLIN;
            return android.system.Os.poll(new android.system.StructPollfd[] {at}, 3000) > 0 && android.system.Os.read(at.fd, new byte[1], 0, 1) <= 0 ? "e104" : "OPEN";
        } catch (android.system.ErrnoException | java.io.IOException e) { return e.toString(); }
    }
    /** The services of native code alone (jni/native.c), whose processes the native zygote forks: the same ways out; lines "tryn", with an app zygote "trynz". */
    void natives(String service, Runnable then) {
        Intent i = new Intent().setClassName(this, getPackageName() + "." + service);
        String pre = service.equals("IsoN") ? "tryn " : "trynz ";
        long t0 = android.os.SystemClock.elapsedRealtime();
        ServiceConnection c = new ServiceConnection() {
            public void onServiceConnected(ComponentName n, IBinder b) {
                log("started " + service + " in " + (android.os.SystemClock.elapsedRealtime() - t0) + " ms");
                new Thread(() -> {
                    android.os.Parcel d = android.os.Parcel.obtain(), r = android.os.Parcel.obtain();
                    try {
                        d.writeInterfaceToken("io.github.jimbambuli.ahl.isotest.Native");
                        d.writeInt(Process.myPid()); d.writeInt(android.system.Os.getppid()); d.writeString(secret.getPath()); d.writeString(getPackageCodePath());
                        String o = b.transact(1, d, r, 0) ? r.readString() : "FAILED no answer";
                        for (String l : o.split("\n")) log(pre + l);
                        toward(Integer.parseInt(o.split("\\s+")[2]));
                        log("app native-zygote-serves=" + served());
                        log("secret " + secret.length() + " dir " + java.util.Arrays.toString(getFilesDir().list()));
                    } catch (android.os.RemoteException | RuntimeException e) { log("FAILED " + service + " " + e); }
                    runOnUiThread(then);
                }).start();
            }
            public void onServiceDisconnected(ComponentName n) { log("disconnected " + n.getShortClassName()); }
        };
        if (!bindService(i, c, Context.BIND_AUTO_CREATE)) { log("FAILED bind " + service); then.run(); }
    }
    interface Then { void run(int pid); }
    void bind(Intent i, String instance, Then then, int what, int sibling) {
        long t0 = android.os.SystemClock.elapsedRealtime();
        ServiceConnection c = new ServiceConnection() {
            public void onServiceConnected(ComponentName n, IBinder b) {
                log("started " + n.getShortClassName().substring(1) + " in " + (android.os.SystemClock.elapsedRealtime() - t0) + " ms");
                Message m = Message.obtain(null, what);
                Bundle d = new Bundle();
                d.putInt("app", Process.myPid()); d.putInt("uid", Process.myUid()); d.putInt("zygote", android.system.Os.getppid()); d.putInt("sibling", sibling);
                d.putString("file", secret.getPath()); d.putString("apk", getPackageCodePath());
                d.putString("run", System.getenv("AHL_RUN")); d.putString("apps", System.getenv("AHL_APPS")); d.putString("reg", System.getenv("AHL_REG")); d.putString("home", "" + System.getenv("HOME"));
                long self = Try.call(434, Process.myPid(), 0);
                try { if (self >= 0) d.putParcelable("pidfd", android.os.ParcelFileDescriptor.fromFd((int) self)); } catch (java.io.IOException e) { log("FAILED " + e); }
                if (self >= 0) Try.call(3, self);
                d.putStringArray("props_foreign", Props.foreign());
                d.putString("xdg", "" + System.getenv("XDG_RUNTIME_DIR")); d.putString("wayland", "" + System.getenv("WAYLAND_DISPLAY"));
                m.setData(d);
                m.replyTo = new Messenger(new Handler(getMainLooper()) {
                    @Override public void handleMessage(Message r) {
                        int pid = r.getData().getInt("pid");
                        String name = i.getComponent().getShortClassName() + (instance == null ? "" : ":" + instance);
                        log(name + " answered from uid " + r.sendingUid + " pid " + pid + " preload " + r.getData().getString("preload"));
                        if ("a".equals(instance)) toward(pid);
                        String o = r.getData().getString("out");
                        String pre = i.getComponent().getShortClassName().equals(".IsoZ") ? "tryz " : "try ";
                        if (o != null) { for (String l : o.split("\n")) log(pre + l); log("secret " + secret.length() + " dir " + java.util.Arrays.toString(getFilesDir().list())); if (--pending == 0) natives("IsoN", () -> natives("IsoNZ", () -> log("done"))); }
                        then.run(pid);
                    }
                });
                try { new Messenger(b).send(m); } catch (android.os.RemoteException e) { log("FAILED " + e); }
            }
            public void onServiceDisconnected(ComponentName n) { log("disconnected " + n.getShortClassName()); }
        };
        try {
            boolean ok = instance == null ? bindService(i, c, Context.BIND_AUTO_CREATE) : bindIsolatedService(i, Context.BIND_AUTO_CREATE, instance, getMainExecutor(), c);
            if (!ok) log("FAILED bind " + i + " " + instance);
        } catch (RuntimeException e) { log("FAILED bind " + i + " " + instance + ": " + e); }
    }
}

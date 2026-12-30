package ahl;

import android.net.LocalSocket;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.Set;
import java.util.TreeSet;

/** The program that makes the apps' sockets of the internet (rust/appnet), where the world has it (AHL_APPNET): started here, and anew when it ended or no longer
 *  answers. The sandboxes that had it end then: their system call filters have no other listener, and an app without one gets no socket, never one past the program.
 *  It hears from here which apps may reach the computer's own services at localhost (AppConfig "computer"), and says which app looked for one: AHL Settings tells the
 *  user, once for an app. */
final class AppNet {
    private static final String SOCKET = System.getenv("AHL_APPNET");
    private static final byte BROKER = 'b', ALLOWED = 'a', ASKED = '?', REFUSED = 'r', SERVED = 'k';   // rust/appnet/src/lib.rs
    private static final int ASK_MS = 2_000, STOPPED_MS = 10_000, DEAF_MS = 30_000;   // (it waits for nothing: one turn takes less than a millisecond)

    private static LocalSocket link;
    private static Set<Integer> said;   // the uids the program has; null: none told yet

    private AppNet() { }

    /** Each app has a network namespace of its own, and the choice about the computer's services is there */
    static boolean on() { return SOCKET != null; }

    static void start() { if (on()) D.thread("apps' network", AppNet::run); }

    private static void run() {
        for (long wait = 100; SessionEnd.mayStart(); wait = Math.min(2 * wait, 10_000)) {
            final long t0 = System.nanoTime();
            try {
                Process p = new ProcessBuilder(System.getenv("AHL_N") + "/bin/appnet", SOCKET).redirectErrorStream(true)
                        .redirectOutput(ProcessBuilder.Redirect.appendTo(D.logFile("appnet"))).start();
                D.log("apps' network: started, pid " + SystemZygote.pid(p));
                watch(p);
                if (!SessionEnd.mayStart()) return;
                D.warn("apps' network: ended (" + p.waitFor() + "): started anew, the sandboxes that had it end");
                final long lost = System.nanoTime();
                D.thread("network lost", () -> SystemZygote.networkLost(lost));
            } catch (IOException | ReflectiveOperationException e) {
                D.warn("apps' network: " + e);
            } catch (InterruptedException e) { return; }
            if (System.nanoTime() - t0 > 60_000_000_000L) wait = 100;
            try { Thread.sleep(wait); } catch (InterruptedException e) { return; }
        }
    }

    /** Returns once the program has ended. One that does not answer is ended: each connection of each app would wait for it */
    private static void watch(Process p) throws ReflectiveOperationException, InterruptedException {
        final int pid = SystemZygote.pid(p);
        LocalSocket c = null;
        try {
            for (long last = System.nanoTime(); p.isAlive(); ) {
                try {
                    if (c == null) {
                        c = StorageProgram.connect(SOCKET, 5_000);
                        c.getOutputStream().write(BROKER);
                        synchronized (AppNet.class) { link = c; said = null; }
                        allowed();
                    }
                    c.getOutputStream().write(ASKED);
                    // a refusal comes at once, the next question after a time without a word
                    for (byte[] b = new byte[64]; heard(c); ) {
                        int n = c.getInputStream().read(b);
                        if (n <= 0) throw new IOException("closed");
                        if (b[0] == SERVED) last = System.nanoTime();
                        ByteBuffer m = ByteBuffer.wrap(b).order(ByteOrder.LITTLE_ENDIAN);
                        if (b[0] == REFUSED && n == 9) refused(m.getInt(1), m.getInt(5));
                    }
                } catch (IOException | android.system.ErrnoException e) {
                    synchronized (AppNet.class) { link = null; }
                    StorageProgram.close(c);
                    c = null;
                    if (p.waitFor(100, java.util.concurrent.TimeUnit.MILLISECONDS)) return;
                }
                final long quiet = (System.nanoTime() - last) / 1_000_000;
                if (quiet > DEAF_MS || quiet > STOPPED_MS && StorageProgram.stopped(pid)) {
                    D.warn("apps' network: no answer for " + quiet / 1000 + " s: ended");
                    try { android.system.Os.kill(pid, android.system.OsConstants.SIGKILL); } catch (android.system.ErrnoException e) { D.warn("apps' network: " + e); }
                    p.waitFor();
                }
            }
        } finally {
            synchronized (AppNet.class) { link = null; }
            StorageProgram.close(c);
        }
    }

    private static boolean heard(LocalSocket c) throws android.system.ErrnoException {
        android.system.StructPollfd f = new android.system.StructPollfd();
        f.fd = c.getFileDescriptor();
        f.events = (short) android.system.OsConstants.POLLIN;
        return android.system.Os.poll(new android.system.StructPollfd[] {f}, ASK_MS) > 0;
    }

    /** The user's choices are others, or a package's uid is: the program gets them if they differ. Before the PackageManager is there nobody runs who could need them */
    static void allowed() {
        if (!on() || SystemServices.ctx == null) return;
        Set<Integer> uids = new TreeSet<>();
        for (String pkg : AppConfig.having("computer", "1"))
            try { uids.add(SystemServices.ctx.getPackageManager().getPackageUid(pkg, 0)); }
            catch (android.content.pm.PackageManager.NameNotFoundException | RuntimeException e) { }
        synchronized (AppNet.class) {
            if (link == null || uids.equals(said)) return;
            ByteBuffer b = ByteBuffer.allocate(1 + 4 * uids.size()).order(ByteOrder.LITTLE_ENDIAN).put(ALLOWED);
            for (int uid : uids) b.putInt(uid);
            try { link.getOutputStream().write(b.array()); said = uids; } catch (IOException e) { D.warn("apps' network: the choices: " + e); }
        }
    }

    private static void refused(int uid, int port) {
        String[] pkgs = SystemServices.ctx.getPackageManager().getPackagesForUid(uid);
        if (pkgs == null || uid < android.os.Process.FIRST_APPLICATION_UID) return;
        for (String p : pkgs) if (AppConfig.get(p, "computertold") != null) return;
        D.log("apps' network: " + pkgs[0] + " looked for a service of this computer (" + port + "): told");
        AppConfig.put(pkgs[0], "computertold", "1");
        SystemServices.ctx.sendBroadcastAsUser(new android.content.Intent().setClassName(AppConfig.STARTER, AppConfig.STARTER + ".ComputerService").putExtra("package", pkgs[0])
                .addFlags(android.content.Intent.FLAG_RECEIVER_FOREGROUND), android.os.UserHandle.SYSTEM);
    }
}

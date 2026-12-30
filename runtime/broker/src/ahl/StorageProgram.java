package ahl;

import android.net.LocalSocket;
import android.net.LocalSocketAddress;
import java.io.FileDescriptor;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;

/** The shared storage's program (rust/storage), whose FUSE mounts the sandboxes have (ahl sandbox): started here, asked every 2 s whether it answers,
 *  and started anew when it ended. Its mounts end with it, so every sandbox that has one ends then, as vold ends the processes that use a volume it unmounts. */
final class StorageProgram {
    private static final int SESSION = 1, PROCESS = 3, STATE = 4, RECEIVER = 5, HOLD = 6;   // rust/storage/src/lib.rs
    private static final int ASK_MS = 2_000, STOPPED_MS = 10_000, DEAF_MS = 70_000;   // later than its own watcher's: this one is for when both are stopped
    private static final String SOCKET = System.getenv("AHL_STORAGE");

    private static volatile Process now;
    private static volatile Long ended;   // when the last one ended (nanoTime)

    private StorageProgram() { }

    /** whether a mount made at t (nanoTime) has ended with its program */
    static boolean endedAfter(long t) {
        Process p = now; Long e = ended;
        return p != null && !p.isAlive() || e != null && t - e < 0;
    }

    static void start() { D.thread("storage program", StorageProgram::run); }

    private static void run() {
        for (long wait = 100; SessionEnd.mayStart(); wait = Math.min(2 * wait, 10_000)) {
            final long t0 = System.nanoTime();
            try {
                Process p = new ProcessBuilder(System.getenv("AHL_N") + "/bin/storage", SOCKET).redirectErrorStream(true)
                        .redirectOutput(ProcessBuilder.Redirect.appendTo(D.logFile("storage"))).start();
                now = p;
                D.log("storage program: started, pid " + SystemZygote.pid(p));
                watch(p);
                if (!SessionEnd.mayStart()) return;
                D.warn("storage program: ended (" + p.waitFor() + "): started anew, the sandboxes with its mounts end");
                final long lost = System.nanoTime();
                ended = lost;
                D.thread("storage lost", () -> SystemZygote.storageLost(lost));
            } catch (IOException | ReflectiveOperationException e) {
                D.warn("storage program: " + e);
            } catch (InterruptedException e) { return; }
            if (System.nanoTime() - t0 > 60_000_000_000L) wait = 100;
            try { Thread.sleep(wait); } catch (InterruptedException e) { return; }
        }
    }

    /** returns once the program has ended. One that does not answer is ended: no caller at a mount waits for ever, whatever limit the kernel has */
    private static void watch(Process p) throws ReflectiveOperationException, InterruptedException {
        final int pid = SystemZygote.pid(p);
        LocalSocket c = null;
        try {
            for (long last = System.nanoTime(); p.isAlive(); ) {
                if (p.waitFor(ASK_MS, java.util.concurrent.TimeUnit.MILLISECONDS)) return;
                try {
                    if (c == null) { c = connect(0); c.setSoTimeout(ASK_MS); }
                    send(c, STATE, 0, 0, null, null);
                    answer(c);
                    last = System.nanoTime();
                    continue;
                } catch (IOException e) { close(c); c = null; }   // (an answer that comes late is another connection's)
                final long quiet = (System.nanoTime() - last) / 1_000_000;
                if (quiet > DEAF_MS || (quiet > STOPPED_MS && stopped(pid))) {
                    D.warn("storage program: " + (stopped(pid) ? "stopped" : "no answer") + " for " + quiet / 1000 + " s: ended");
                    // (Process.destroyForcibly is a SIGTERM here, which a stopped process does not get; what serves dies with its parent: rust/storage)
                    try { android.system.Os.kill(pid, android.system.OsConstants.SIGKILL); } catch (android.system.ErrnoException e) { D.warn("storage program: " + e); }
                    p.waitFor();
                }
            }
        } finally { close(c); }
    }

    /** whether the program or the process below it that serves is stopped */
    static boolean stopped(int pid) {
        for (String f : ("/proc/" + pid + "/stat " + children(pid)).trim().split(" ")) try {
            String s = new String(java.nio.file.Files.readAllBytes(java.nio.file.Paths.get(f)), StandardCharsets.ISO_8859_1);
            char state = s.charAt(s.lastIndexOf(')') + 2);
            if (state == 'T' || state == 't') return true;
        } catch (IOException | RuntimeException e) { }
        return false;
    }
    /** whether the process is there and no zombie */
    static boolean runs(long pid) {
        try {
            String s = new String(java.nio.file.Files.readAllBytes(java.nio.file.Paths.get("/proc/" + pid + "/stat")), StandardCharsets.ISO_8859_1);
            return s.charAt(s.lastIndexOf(')') + 2) != 'Z';
        } catch (IOException | RuntimeException e) { return false; }
    }
    private static String children(int pid) {
        try {
            StringBuilder r = new StringBuilder();
            for (String c : new String(java.nio.file.Files.readAllBytes(java.nio.file.Paths.get("/proc/" + pid + "/task/" + pid + "/children")), StandardCharsets.ISO_8859_1).trim().split(" "))
                if (!c.isEmpty()) r.append("/proc/").append(c).append("/stat ");
            return r.toString();
        } catch (IOException e) { return ""; }
    }

    /** A volume's FUSE session: k is the kernel's end of MediaProvider's. The program has sent INIT into it when this returns; ready() waits for the answer.
     *  The session ends with the connection. */
    static final class Session implements java.io.Closeable {
        private final LocalSocket c;
        private volatile boolean ended;
        Session(int user, FileDescriptor k) throws IOException {
            c = connect(5_000);
            try { send(c, SESSION, 0, 0, String.valueOf(user), k); } catch (IOException e) { StorageProgram.close(c); throw e; }
        }
        /** lost: run once it has ended, unless by close() */
        void ready(int user, Runnable lost) throws IOException {
            c.setSoTimeout(35_000);   // the program's own limit is 30 s
            answer(c);
            c.setSoTimeout(0);
            D.thread("fuse emulated;" + user, () -> {
                try { while (c.getInputStream().read(new byte[64]) > 0) { } } catch (IOException e) { }
                final boolean closed = ended;
                ended = true;
                if (!closed) lost.run();
            });
        }
        boolean ended() { return ended; }
        @Override public void close() { ended = true; StorageProgram.close(c); }
    }

    /** Process pid (inner in its own pid namespace) has uid. MediaProvider's alone reaches the mount of the system's packages; any other may there open
     *  again a file it was handed, if MediaProvider lets its uid; an isolated one reaches no mount */
    static void process(int pid, int inner, int uid, boolean mediaProvider) {
        try {
            LocalSocket c = connect(5_000);
            try { c.setSoTimeout(5_000); send(c, mediaProvider ? PROCESS : RECEIVER, uid, pid, String.valueOf(inner), null); answer(c); } finally { close(c); }
        } catch (IOException e) { D.warn("storage program: process " + pid + " uid " + uid + ": " + e); }
    }

    /** The machine is about to sleep: the apps' processes stop, so that none waits at a mount, where the kernel could not freeze it. They go on when the
     *  returned connection is closed, when this process ends, or by the program's own limit (STORAGE_HOLD_MS). Null: not stopped */
    static java.io.Closeable hold() {
        LocalSocket c = null;
        try {
            c = connect(0);
            c.setSoTimeout(3_000);   // the program's own limit is 2 s
            send(c, HOLD, 0, 0, null, null);
            byte[] b = new byte[256];
            int n = c.getInputStream().read(b);
            if (n < 4) throw new IOException("no answer");
            String text = new String(b, 4, n - 4, StandardCharsets.UTF_8);
            if (ByteBuffer.wrap(b).order(ByteOrder.LITTLE_ENDIAN).getInt() == 0) D.log("storage program: for the machine's sleep: " + text);
            else D.warn("storage program: the machine may not get to sleep: " + text);
            return c;
        } catch (IOException e) {
            D.warn("storage program: the apps run on into the machine's sleep: " + e);
            close(c);
            return null;
        }
    }

    /** whether a process of the system's packages is the one MediaProvider runs in */
    static boolean isMediaProvider(int uid, String process) {
        android.content.pm.ProviderInfo p = SystemServices.ctx.getPackageManager().resolveContentProvider(android.provider.MediaStore.AUTHORITY,
                android.content.pm.PackageManager.MATCH_DIRECT_BOOT_AWARE | android.content.pm.PackageManager.MATCH_DIRECT_BOOT_UNAWARE);
        return p != null && p.applicationInfo.uid == uid && p.processName.equals(process);
    }

    private static LocalSocket connect(int ms) throws IOException { return connect(SOCKET, ms); }
    static LocalSocket connect(String path, int ms) throws IOException {
        for (long end = System.nanoTime() + ms * 1_000_000L; ; ) {
            LocalSocket c = new LocalSocket(LocalSocket.SOCKET_SEQPACKET);
            try { c.connect(new LocalSocketAddress(path, LocalSocketAddress.Namespace.FILESYSTEM)); return c; }
            catch (IOException e) { close(c); if (System.nanoTime() >= end) throw e; }
            try { Thread.sleep(50); } catch (InterruptedException e) { throw new java.io.InterruptedIOException(); }
        }
    }
    private static void send(LocalSocket c, int what, int uid, int pid, String name, FileDescriptor fd) throws IOException {
        byte[] n = name == null ? new byte[0] : (name + '\0').getBytes(StandardCharsets.UTF_8);
        if (fd != null) c.setFileDescriptorsForSend(new FileDescriptor[] {fd});
        c.getOutputStream().write(ByteBuffer.allocate(12 + n.length).order(ByteOrder.LITTLE_ENDIAN).putInt(what).putInt(uid).putInt(pid).put(n).array());
        if (fd != null) c.setFileDescriptorsForSend(null);
    }
    private static String answer(LocalSocket c) throws IOException {
        byte[] b = new byte[4100];
        int n = c.getInputStream().read(b);
        if (n < 4) throw new IOException("no answer");
        String text = new String(b, 4, n - 4, StandardCharsets.UTF_8);
        int err = ByteBuffer.wrap(b).order(ByteOrder.LITTLE_ENDIAN).getInt();
        if (err != 0) throw new IOException(text);
        return text;
    }
    static void close(LocalSocket c) { if (c != null) try { c.close(); } catch (IOException e) { } }
}

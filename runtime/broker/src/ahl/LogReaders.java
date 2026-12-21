package ahl;

/**
 * An app reads the log with its own logcat as on a device (owner's decision D1 of 20.12.2026): its own lines, never another
 * app's or the system's. logd filters a reader without log credentials by uid (SerializedLogBuffer FlushTo: the entry's
 * uid against the reader's); here logd knows every process of the world by the desktop user's uid (an app's sandbox maps
 * its uid only inside), so it cannot. Each sandbox has a logdr of its own instead, NAME.logdr in the broker's socket
 * directory (box.sh appzygote: AHL_APP_LOGDR, its /dev/socket/logdr), served here: a reader's command (liblog's
 * logd_reader) goes on to logd's logdr, and of what comes back the reader gets the entries of its own uid, as logd would
 * give them, with the pids and tids its sandbox names them by and its uid. Whose an entry is: the uid a process was
 * forked for (forked) and a process that descends from one (seen, from the world's log as it comes: ahl.AppLogs), by pid
 * and time. The reader's uid: that of the process it descends from, else the sandbox's. A reader with log credentials as
 * on a device (uid root, system or log, or READ_LOGS below the first app uid) gets every entry unchanged; one of an app's
 * uid with READ_LOGS gets its own (a device asks the user first, LogcatManagerService: NAMED DEVIATION, as declined).
 * No logd patch; logd's control socket (logcat -c, -g) stays the system's.
 */
final class LogReaders {
    /** a process' owner from a time on (ms of the epoch): its uid and its pid in its sandbox; forked: by its zygote */
    private static final class Owner {
        final long since; final int uid, inner; final boolean forked;
        Owner(long since, int uid, int inner, boolean forked) { this.since = since; this.uid = uid; this.inner = inner; this.forked = forked; }
    }
    private static final java.util.Map<Integer, java.util.List<Owner>> OWNERS = new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.Map<Integer, Boolean> NONE = new java.util.concurrent.ConcurrentHashMap<>();   // pids of no app
    private static final java.util.Map<Long, Integer> TIDS = new java.util.concurrent.ConcurrentHashMap<>();      // pid << 32 | tid -> its own
    private static final java.util.Map<String, android.net.LocalServerSocket> SERVED = new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.Map<String, android.net.LocalSocket> KEPT = new java.util.concurrent.ConcurrentHashMap<>();   // (as Jdwp)
    private static final int MAX = 5 * 1024;   // LOGGER_ENTRY_MAX_LEN
    private static final int ROOT = 0, SYSTEM = 1000, LOG = 1007, SECURITY = 6, EVENTS = 2;

    /** a process ahl.SystemZygote forked for uid: pid here, inner in its sandbox */
    static void forked(int pid, int uid, int inner) {
        java.util.List<Owner> l = OWNERS.computeIfAbsent(pid, p -> new java.util.concurrent.CopyOnWriteArrayList<>());
        l.add(new Owner(l.isEmpty() ? Long.MIN_VALUE : System.currentTimeMillis() - 2000, uid, inner, true));   // (a pid used again)
        NONE.remove(pid);
    }

    /** an entry's process (pid here) and thread, seen in the world's log as it comes: one that descends from an app's process
     *  is that app's, from now on; an app's thread gets its number in the sandbox while it lives */
    static void seen(int pid, int tid) {
        Owner o = owner(pid, System.currentTimeMillis());
        if (o != null && tid != pid) TIDS.computeIfAbsent(((long) pid << 32) | tid, k -> { int t = inner(pid + "/task/" + tid); return t > 0 ? t : -1; });
        if (TIDS.size() > 65536) TIDS.clear();   // (bounded: an entry of a thread that ended long ago keeps the world's number)
    }

    /** the owner of process pid at time ms (of the epoch), found among its ancestors while it lives; null: no app's */
    private static Owner owner(int pid, long ms) {
        java.util.List<Owner> l = OWNERS.get(pid);
        if (l != null) {
            Owner best = null;
            for (Owner o : l) if (o.since <= ms && (best == null || o.since >= best.since)) best = o;
            if (best != null) return best;
        }
        if (NONE.containsKey(pid)) return null;
        for (long p = parent(pid); p > 1; p = parent(p)) {
            java.util.List<Owner> a = OWNERS.get((int) p);
            if (a == null || a.isEmpty()) continue;
            int in = inner(String.valueOf(pid));
            Owner o = new Owner(Long.MIN_VALUE, a.get(a.size() - 1).uid, in > 0 ? in : pid, false);
            OWNERS.computeIfAbsent(pid, x -> new java.util.concurrent.CopyOnWriteArrayList<>()).add(o);
            return o;
        }
        if (new java.io.File("/proc/" + pid).exists()) NONE.put(pid, true);
        return null;
    }

    private static long parent(long pid) {
        try { for (String l : java.nio.file.Files.readAllLines(java.nio.file.Paths.get("/proc/" + pid + "/status")))
            if (l.startsWith("PPid:")) return Long.parseLong(l.substring(5).trim());
        } catch (java.io.IOException | RuntimeException e) { }
        return -1;
    }

    /** the innermost number of /proc/WHAT (a pid, or PID/task/TID): the one its sandbox names it by; -1 if it ended */
    private static int inner(String what) {
        try { for (String l : java.nio.file.Files.readAllLines(java.nio.file.Paths.get("/proc/" + what + "/status")))
            if (l.startsWith("NSpid:")) { String[] n = l.substring(6).trim().split("\\s+"); return Integer.parseInt(n[n.length - 1]); }
        } catch (java.io.IOException | RuntimeException e) { }
        return -1;
    }

    /** The logdr of the sandbox NAME, listening when this returns; uid: the sandbox's, -1 for the shared one (a reader of no
     *  process of it gets nothing); null if it cannot be (the sandbox then has none: logcat reads nothing, as before) */
    static String serve(String name, int uid) {
        String path = Broker.sockDir + "/" + name + ".logdr";
        try {
            new java.io.File(path).delete();
            android.net.LocalSocket l = new android.net.LocalSocket(android.net.LocalSocket.SOCKET_SEQPACKET);
            l.bind(new android.net.LocalSocketAddress(path, android.net.LocalSocketAddress.Namespace.FILESYSTEM));
            android.net.LocalServerSocket srv = new android.net.LocalServerSocket(l.getFileDescriptor());
            KEPT.put(path, l);
            SERVED.put(path, srv);
            daemon("logdr " + name, () -> {
                for (;;) try {
                    android.net.LocalSocket c = srv.accept();
                    daemon("logdr reader " + name, () -> reader(c, uid));
                } catch (java.io.IOException e) { return; }   // stopped
            });
            return path;
        } catch (java.io.IOException e) {
            D.log("log readers: no logdr " + path + ": " + e);
            return null;
        }
    }

    static void stop(String path) {
        android.net.LocalServerSocket srv = path == null ? null : SERVED.remove(path);
        if (srv == null) return;
        try { srv.close(); } catch (java.io.IOException e) { }
        android.net.LocalSocket l = KEPT.remove(path);
        try { if (l != null) l.close(); } catch (java.io.IOException e) { }
        new java.io.File(path).delete();
    }

    /** one reader: its command (one, as logd takes it), then the entries it may have, until either side ends */
    private static void reader(android.net.LocalSocket c, int sandboxUid) {
        try (android.net.LocalSocket s = c) {
            int peer = s.getPeerCredentials().getPid();   // here (0: not seen here)
            Owner me = peer > 0 ? owner(peer, System.currentTimeMillis()) : null;
            int uid = me != null ? me.uid : sandboxUid;
            byte[] b = new byte[255];
            int n = s.getInputStream().read(b);
            if (n <= 0 || uid < 0) return;
            String cmd = new String(b, 0, n, java.nio.charset.StandardCharsets.US_ASCII);
            int appId = android.os.UserHandle.getAppId(uid);
            int mask = lids(cmd);
            if (appId != SYSTEM) mask &= ~(1 << SECURITY);   // (CanReadSecurityLogs)
            boolean creds = appId == ROOT || appId == SYSTEM || appId == LOG || SystemServices.ctx.checkPermission(
                    android.Manifest.permission.READ_LOGS, -1, uid) == android.content.pm.PackageManager.PERMISSION_GRANTED;
            // (logd: a reader of an app's uid with credentials gets all after the user's consent, of the event log without)
            boolean all = creds && (appId < android.os.Process.FIRST_APPLICATION_UID || mask == 1 << EVENTS);
            boolean dump = cmd.startsWith("dumpAndClose");
            long tail = number(cmd, " tail=");
            int pid = (int) number(cmd, " pid=");   // as the reader's sandbox names it
            String start = word(cmd, " start="), timeout = word(cmd, " timeout=");
            String rest = (start != null ? " start=" + start : "") + (timeout != null ? " timeout=" + timeout : "");
            java.io.OutputStream out = s.getOutputStream();
            if (all) {   // as logd gives it, the pid filter by the pid here
                int here = pid > 0 ? outer(pid, peer) : 0;
                relay(mode(dump) + " lids=" + list(mask) + (tail > 0 ? " tail=" + tail : "") + rest + (pid > 0 ? " pid=" + (here > 0 ? here : pid) : ""),
                        out, null, 0, 0, 0, Long.MIN_VALUE);
                return;
            }
            if (tail <= 0 || start != null) { relay(mode(dump) + " lids=" + list(mask) + rest, out, null, 0, uid, pid, Long.MIN_VALUE); return; }
            // the last tail entries of its own (logd counts them after its uid filter): from a dump, then on from there
            java.util.ArrayDeque<byte[]> last = new java.util.ArrayDeque<>();
            long end = relay("dumpAndClose lids=" + list(mask), null, last, tail, uid, pid, Long.MIN_VALUE);
            for (byte[] e : last) out.write(e);
            if (!dump) relay("stream lids=" + list(mask) + (end != Long.MIN_VALUE ? " start=" + (end / 1000000000L) + "." + String.format("%09d", end % 1000000000L) : "")
                    + (timeout != null ? " timeout=" + timeout : ""), out, null, 0, uid, pid, end);
        } catch (java.io.IOException | RuntimeException e) { /* the reader went */ }
    }

    /** logd's entries for COMMAND: to out (or into keep, its last most ones), those of uid (0: every one, unchanged) of pid in
     *  the reader's sandbox (0: any), after time after (ns of the epoch); the time of the last entry from logd */
    private static long relay(String command, java.io.OutputStream out, java.util.ArrayDeque<byte[]> keep, long most, int uid, int pid,
            long after) throws java.io.IOException {
        long seen = after;
        try (android.net.LocalSocket l = new android.net.LocalSocket(android.net.LocalSocket.SOCKET_SEQPACKET)) {
            l.connect(new android.net.LocalSocketAddress("/dev/socket/logdr", android.net.LocalSocketAddress.Namespace.FILESYSTEM));
            l.getOutputStream().write(command.getBytes(java.nio.charset.StandardCharsets.US_ASCII));
            java.io.InputStream in = l.getInputStream();
            byte[] b = new byte[MAX];
            for (int n; (n = in.read(b)) > 0; ) {
                java.nio.ByteBuffer e = java.nio.ByteBuffer.wrap(b, 0, n).order(java.nio.ByteOrder.LITTLE_ENDIAN);
                int hdr = n >= 4 ? e.getShort(2) & 0xffff : 0;
                if (uid == 0) { out.write(b, 0, n); continue; }
                if (hdr < 28 || n < hdr) continue;   // (logger_entry: len, hdr_size, pid, tid, sec, nsec, lid, uid)
                long t = (e.getInt(12) & 0xffffffffL) * 1000000000L + (e.getInt(16) & 0xffffffffL);
                seen = Math.max(seen, t);
                if (t <= after) continue;
                int p = e.getInt(4), tid = e.getInt(8);
                Owner o = owner(p, t / 1000000);
                if (o == null || o.uid != uid || pid > 0 && o.inner != pid) continue;
                Integer it = tid == p ? Integer.valueOf(o.inner) : TIDS.get(((long) p << 32) | tid);
                if (it == null || it < 0) { int x = inner(p + "/task/" + tid); it = x > 0 ? x : tid; }
                e.putInt(4, o.inner).putInt(8, it).putInt(24, uid);
                if (keep == null) { out.write(b, 0, n); continue; }
                keep.addLast(java.util.Arrays.copyOf(b, n));
                if (keep.size() > most) keep.removeFirst();
            }
        }
        return seen;
    }

    /** the pid here of the process the reader's sandbox names inner (one of the processes its zygote forked); 0: none */
    private static int outer(int inner, int peer) {
        long z = zygote(peer);
        for (java.util.Map.Entry<Integer, java.util.List<Owner>> e : OWNERS.entrySet()) {
            java.util.List<Owner> l = e.getValue();
            if (!l.isEmpty() && l.get(l.size() - 1).inner == inner && z > 0 && zygote(e.getKey()) == z) return e.getKey();
        }
        return 0;
    }

    /** the zygote a process descends from: the parent of its first ancestor (or itself) that the zygote forked; -1: none */
    private static long zygote(long pid) {
        for (long p = pid; p > 1; p = parent(p)) {
            java.util.List<Owner> l = OWNERS.get((int) p);
            if (l != null && !l.isEmpty() && l.get(l.size() - 1).forked) return parent(p);
        }
        return -1;
    }

    private static String mode(boolean dump) { return dump ? "dumpAndClose" : "stream"; }

    /** the buffers of " lids=A,B" (logd: all without it) */
    private static int lids(String cmd) {
        String w = word(cmd, " lids=");
        if (w == null) return -1;
        int m = 0;
        for (String x : w.split(",")) try { m |= 1 << Integer.parseInt(x); } catch (NumberFormatException e) { }
        return m;
    }

    private static String list(int mask) {
        StringBuilder b = new StringBuilder();
        for (int i = 0; i < 8; i++) if ((mask & (1 << i)) != 0) b.append(b.length() > 0 ? "," : "").append(i);
        return b.toString();
    }

    private static String word(String cmd, String key) {
        int i = cmd.indexOf(key);
        if (i < 0) return null;
        int j = cmd.indexOf(' ', i + key.length());
        return cmd.substring(i + key.length(), j < 0 ? cmd.length() : j);
    }

    private static long number(String cmd, String key) {
        String w = word(cmd, key);
        try { return w == null ? 0 : Long.parseLong(w); } catch (NumberFormatException e) { return 0; }
    }

    private static void daemon(String name, Runnable r) {
        Thread t = new Thread(r, name);
        t.setDaemon(true);
        t.start();
    }
}

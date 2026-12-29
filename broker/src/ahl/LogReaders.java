package ahl;

/** An app reads the log with its own logcat as on a device: its own lines, never another app's or the system's. logd filters a reader without log credentials by uid, here by the owner of the entry's process, found among its ancestors. */
final class LogReaders {
    /** a process' owner from a time on until its end (ms of the epoch): its uid (-1: no app's) and its pid in its sandbox; forked: by its zygote; born: when the kernel started it (/proc/PID/stat) */
    private static final class Owner {
        final long since, born; final int uid, inner; final boolean forked;
        volatile long until = Long.MAX_VALUE, looked = android.os.SystemClock.uptimeMillis();
        Owner(long since, long born, int uid, int inner, boolean forked) { this.since = since; this.born = born; this.uid = uid; this.inner = inner; this.forked = forked; }
    }
    private static final java.util.Map<Integer, java.util.List<Owner>> OWNERS = new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.Map<Long, Integer> TIDS = new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.Map<String, Server> SERVED = new java.util.concurrent.ConcurrentHashMap<>();
    private static final int MAX = 5 * 1024;   // LOGGER_ENTRY_MAX_LEN
    private static final int MOST = 16;   // readers of one sandbox at a time
    private static final int ROOT = 0, SYSTEM = 1000, LOG = 1007, SECURITY = 6, EVENTS = 2;

    static void forked(int pid, int uid, int inner) {
        java.util.List<Owner> l = OWNERS.computeIfAbsent(pid, p -> new java.util.concurrent.CopyOnWriteArrayList<>());
        long born = born(pid);
        l.removeIf(o -> o.born == born);   // seen before this told whose it is
        for (Owner o : l) o.until = Math.min(o.until, System.currentTimeMillis() - 2000);
        l.add(new Owner(l.isEmpty() ? Long.MIN_VALUE : System.currentTimeMillis() - 2000, born, uid, inner, true));
        if (OWNERS.size() > MOST_OWNERS) forget();
    }

    private static final int MOST_OWNERS = 8192;
    /** the processes that ended longest ago, half of all: their lines are no longer in logd's buffers */
    private static void forget() {
        java.util.TreeMap<Long, java.util.List<Integer>> ended = new java.util.TreeMap<>();
        for (int pid : OWNERS.keySet()) {
            Owner o = last(pid);
            if (o != null && o.until != Long.MAX_VALUE) ended.computeIfAbsent(o.until, t -> new java.util.ArrayList<>()).add(pid);
        }
        int most = MOST_OWNERS / 2;
        for (java.util.List<Integer> l : ended.values()) for (int pid : l) if (most-- > 0) { OWNERS.remove(pid); AppLogs.forget(pid); }
    }

    /** when the kernel started the process, in its clock ticks since the machine's start; -1: there is none */
    private static long born(int pid) {
        try {
            String s = new String(java.nio.file.Files.readAllBytes(java.nio.file.Paths.get("/proc/" + pid + "/stat")), java.nio.charset.StandardCharsets.ISO_8859_1);
            return Long.parseLong(s.substring(s.lastIndexOf(')') + 2).split(" ")[19]);   // field 22; the name before it may have anything
        } catch (java.io.IOException | RuntimeException e) { return -1; }
    }

    /** of one state of the list: a start's thread empties it (forked) while the log's reads it */
    private static Owner newest(int pid) {
        java.util.List<Owner> l = OWNERS.get(pid);
        Owner[] all = l == null ? null : l.toArray(new Owner[0]);
        return all == null || all.length == 0 ? null : all[all.length - 1];
    }

    /** the last known owner of the number pid; its end is noted here (looked at once a second): the kernel gives the number to another process later */
    private static Owner last(int pid) {
        Owner o = newest(pid);
        long now = android.os.SystemClock.uptimeMillis();
        if (o == null || o.until != Long.MAX_VALUE || now - o.looked < 1000) return o;
        o.looked = now;
        long born = born(pid);
        if (born == o.born) return o;
        o.until = System.currentTimeMillis();
        if (born >= 0) {   // another process has it since then
            o.until -= Math.max(0, android.os.SystemClock.elapsedRealtime() - born * 1000 / HZ);
            AppLogs.forget(pid);
        }
        return o;
    }
    private static final long HZ = android.system.Os.sysconf(android.system.OsConstants._SC_CLK_TCK);

    static void seen(int pid, int tid) {
        Owner o = owner(pid, System.currentTimeMillis());
        if (o != null && tid != pid) TIDS.computeIfAbsent(((long) pid << 32) | tid, k -> { int t = inner(pid + "/task/" + tid); return t > 0 ? t : -1; });
        if (TIDS.size() > 65536) TIDS.clear();
    }

    private static Owner owner(int pid, long ms) {
        Owner last = last(pid);
        if (last != null) for (Owner o : OWNERS.getOrDefault(pid, java.util.List.of())) if (o.since <= ms && ms <= o.until) return o.uid < 0 ? null : o;
        long born = born(pid);
        if (born < 0 || last != null && (last.until == Long.MAX_VALUE || ms <= last.until)) return null;   // it has ended, or the line is of none known
        long since = last == null ? Long.MIN_VALUE : last.until + 1;
        for (long p = parent(pid); p > 1; p = parent(p)) {
            Owner a = newest((int) p);
            if (a == null || a.uid < 0) continue;
            int in = inner(String.valueOf(pid));
            Owner o = new Owner(since, born, a.uid, in > 0 ? in : pid, false);
            OWNERS.computeIfAbsent(pid, x -> new java.util.concurrent.CopyOnWriteArrayList<>()).add(o);
            return o;
        }
        OWNERS.computeIfAbsent(pid, x -> new java.util.concurrent.CopyOnWriteArrayList<>()).add(new Owner(since, born, -1, -1, false));
        return null;
    }

    private static long parent(long pid) {
        try { for (String l : java.nio.file.Files.readAllLines(java.nio.file.Paths.get("/proc/" + pid + "/status")))
            if (l.startsWith("PPid:")) return Long.parseLong(l.substring(5).trim());
        } catch (java.io.IOException | RuntimeException e) { }
        return -1;
    }

    private static int inner(String what) {
        try { for (String l : java.nio.file.Files.readAllLines(java.nio.file.Paths.get("/proc/" + what + "/status")))
            if (l.startsWith("NSpid:")) { String[] n = l.substring(6).trim().split("\\s+"); return Integer.parseInt(n[n.length - 1]); }
        } catch (java.io.IOException | RuntimeException e) { }
        return -1;
    }

    /** The logdr of the sandbox NAME, listening when this returns; uid: the sandbox's, -1 for the shared one (a reader of no process of it gets nothing); null if it cannot be (the sandbox then has none) */
    static String serve(String name, int uid) {
        String path = Broker.sockDir + "/" + name + ".logdr";
        stop(path);
        try {
            Server srv = new Server(path, android.net.LocalSocket.SOCKET_SEQPACKET);
            SERVED.put(path, srv);
            srv.serve("logdr " + name, MOST, c -> reader(c, uid));
            return path;
        } catch (java.io.IOException e) {
            D.log("log readers: no logdr " + path + ": " + e);
            return null;
        }
    }

    static void stop(String path) {
        Server srv = path == null ? null : SERVED.remove(path);
        if (srv != null) srv.closeAll();
    }

    private static void reader(android.net.LocalSocket c, int sandboxUid) {
        try (android.net.LocalSocket s = c) {
            int peer = s.getPeerCredentials().getPid();
            Owner me = peer > 0 ? owner(peer, System.currentTimeMillis()) : null;
            int uid = me != null ? me.uid : sandboxUid;
            byte[] b = new byte[255];
            int n = s.getInputStream().read(b);
            if (n <= 0 || uid < 0) return;
            String cmd = new String(b, 0, n, java.nio.charset.StandardCharsets.US_ASCII);
            int appId = android.os.UserHandle.getAppId(uid);
            int mask = lids(cmd);
            if (appId != SYSTEM) mask &= ~(1 << SECURITY);
            boolean creds = appId == ROOT || appId == SYSTEM || appId == LOG || SystemServices.ctx.checkPermission(
                    android.Manifest.permission.READ_LOGS, -1, uid) == android.content.pm.PackageManager.PERMISSION_GRANTED;
            boolean all = creds && (appId < android.os.Process.FIRST_APPLICATION_UID || mask == 1 << EVENTS);
            boolean dump = cmd.startsWith("dumpAndClose");
            long tail = number(cmd, " tail=");
            int pid = (int) number(cmd, " pid=");
            String start = word(cmd, " start="), timeout = word(cmd, " timeout=");
            String rest = (start != null ? " start=" + start : "") + (timeout != null ? " timeout=" + timeout : "");
            java.io.FileDescriptor reader = s.getFileDescriptor();
            java.io.OutputStream out = s.getOutputStream();
            if (all) {
                int here = pid > 0 ? outer(pid, peer) : 0;
                relay(mode(dump) + " lids=" + list(mask) + (tail > 0 ? " tail=" + tail : "") + rest + (pid > 0 ? " pid=" + (here > 0 ? here : pid) : ""),
                        reader, out, null, 0, 0, 0, Long.MIN_VALUE);
                return;
            }
            if (tail <= 0 || start != null) { relay(mode(dump) + " lids=" + list(mask) + rest, reader, out, null, 0, uid, pid, Long.MIN_VALUE); return; }
            java.util.ArrayDeque<byte[]> last = new java.util.ArrayDeque<>();
            long end = relay("dumpAndClose lids=" + list(mask), reader, null, last, tail, uid, pid, Long.MIN_VALUE);
            for (byte[] e : last) out.write(e);
            if (!dump) relay("stream lids=" + list(mask) + (end != Long.MIN_VALUE ? " start=" + (end / 1000000000L) + "." + String.format("%09d", end % 1000000000L) : "")
                    + (timeout != null ? " timeout=" + timeout : ""), reader, out, null, 0, uid, pid, end);
        } catch (java.io.IOException | android.system.ErrnoException | RuntimeException e) { }
    }

    /** logd's entries for COMMAND until reader's process closes it: to out (or into keep, the last most ones), those of uid (0: every one) of pid in the reader's sandbox (0: any), after time after (ns); returns the time of the last entry */
    private static long relay(String command, java.io.FileDescriptor reader, java.io.OutputStream out, java.util.ArrayDeque<byte[]> keep, long most, int uid, int pid,
            long after) throws java.io.IOException, android.system.ErrnoException {
        long seen = after;
        try (android.net.LocalSocket l = new android.net.LocalSocket(android.net.LocalSocket.SOCKET_SEQPACKET)) {
            l.connect(new android.net.LocalSocketAddress("/dev/socket/logdr", android.net.LocalSocketAddress.Namespace.FILESYSTEM));
            l.getOutputStream().write(command.getBytes(java.nio.charset.StandardCharsets.US_ASCII));
            java.io.InputStream in = l.getInputStream();
            byte[] b = new byte[MAX];
            android.system.StructPollfd logd = new android.system.StructPollfd(), gone = new android.system.StructPollfd();
            logd.fd = l.getFileDescriptor(); logd.events = (short) android.system.OsConstants.POLLIN;
            gone.fd = reader;   // no events: its end alone
            android.system.StructPollfd[] both = {logd, gone};
            for (int n; ; ) {
                android.system.Os.poll(both, -1);
                if (gone.revents != 0 || (n = in.read(b)) <= 0) break;
                java.nio.ByteBuffer e = java.nio.ByteBuffer.wrap(b, 0, n).order(java.nio.ByteOrder.LITTLE_ENDIAN);
                int hdr = n >= 4 ? e.getShort(2) & 0xffff : 0;
                if (uid == 0) { out.write(b, 0, n); continue; }
                if (hdr < 28 || n < hdr) continue;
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

    private static int outer(int inner, int peer) {
        long z = zygote(peer);
        for (int pid : OWNERS.keySet()) {
            Owner o = newest(pid);
            if (o != null && o.inner == inner && z > 0 && zygote(pid) == z) return pid;
        }
        return 0;
    }

    private static long zygote(long pid) {
        for (long p = pid; p > 1; p = parent(p)) {
            Owner o = newest((int) p);
            if (o != null && o.forked) return parent(p);
        }
        return -1;
    }

    private static String mode(boolean dump) { return dump ? "dumpAndClose" : "stream"; }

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
}

package ahl;

import android.os.Bundle;
import java.util.HashMap;
import java.util.Map;

/** What AHL Settings' page Performance shows of an app that only the world knows (AppConfig "perf"): the frames of its windows as the desktop showed them, and the memory and processor time of its processes; with it the machine's load (Machine). */
final class Performance {
    static final int KEEP = 1200, KEEP_INPUT = 64;
    static final long LEASE_MS = 5000, PSS_MS = 5000;

    private static final class Watched {
        final long[] shown = new long[KEEP], input = new long[KEEP_INPUT];
        int shownN, inputN;
        long discarded, until;
        void add(long[] ring, boolean shownRing, long v) {
            int n = shownRing ? shownN++ : inputN++;
            ring[n % ring.length] = v;
        }
        static long[] last(long[] ring, int n) {
            int k = Math.min(n, ring.length);
            long[] r = new long[k];
            for (int i = 0; i < k; i++) r[i] = ring[(n - k + i) % ring.length];
            return r;
        }
    }
    private static final Map<Integer, Watched> WATCHED = new HashMap<>();
    private static final java.util.concurrent.ScheduledExecutorService LEASES =
            java.util.concurrent.Executors.newSingleThreadScheduledExecutor(r -> { Thread t = new Thread(r, "performance"); t.setDaemon(true); return t; });

    static synchronized void frames(String line) {
        String[] w = line.split(" ");
        if (w.length < 3) return;
        Watched t = WATCHED.get(Integer.parseInt(w[1]));
        if (t == null) return;
        t.discarded += Long.parseLong(w[2]);
        boolean latency = false;
        for (int i = 3; i < w.length; i++) {
            if (w[i].equals("|")) latency = true;
            else if (latency) t.add(t.input, false, Long.parseLong(w[i]));
            else t.add(t.shown, true, Long.parseLong(w[i]));
        }
    }

    /** The processes' memory as last counted: the kernel walks all their pages for it, so not at each call. */
    private static final Map<Integer, long[]> PSS = new HashMap<>();   // pid: when, kB
    private static long pss(int pid) {
        long now = android.os.SystemClock.elapsedRealtime();
        synchronized (PSS) {
            PSS.values().removeIf(v -> now - v[0] > 10 * PSS_MS);
            long[] v = PSS.get(pid);
            if (v != null && now - v[0] < PSS_MS) return v[1];
        }
        long kb = android.os.Debug.getPss(pid, null, null);
        synchronized (PSS) { PSS.put(pid, new long[] {now, kb}); }
        return kb;
    }

    /** AppConfig "perf PACKAGE": its tasks' frames (watched for LEASE_MS more from now), its processes, the machine */
    static Bundle of(android.content.Context ctx, String pkg) {
        Bundle r = new Bundle();
        android.app.ActivityManager am = ctx.getSystemService(android.app.ActivityManager.class);
        java.util.List<Integer> ids = tasks(am, pkg);
        long now = System.nanoTime() / 1000;
        int uid = -1;
        try { uid = ctx.getPackageManager().getApplicationInfo(pkg, 0).uid; }
        catch (android.content.pm.PackageManager.NameNotFoundException e) { }   // (uninstalled meanwhile)
        r.putBundle("machine", Machine.read(uid));
        synchronized (Performance.class) {
            int[] tasks = new int[ids.size()];
            for (int i = 0; i < tasks.length; i++) {
                int id = tasks[i] = ids.get(i);
                Watched t = WATCHED.get(id);
                if (t == null) {
                    WATCHED.put(id, t = new Watched());
                    DesktopTasks.frames(id, true);
                    LEASES.schedule(() -> expire(id), LEASE_MS + 100, java.util.concurrent.TimeUnit.MILLISECONDS);
                }
                t.until = now + LEASE_MS * 1000;
                r.putLongArray("shown_" + id, Watched.last(t.shown, t.shownN));
                r.putLongArray("input_" + id, Watched.last(t.input, t.inputN));
                r.putInt("inputs_" + id, t.inputN);
                r.putLong("discarded_" + id, t.discarded);
            }
            r.putIntArray("tasks", tasks);
        }
        r.putLong("now", now);
        java.util.List<android.app.ActivityManager.RunningAppProcessInfo> ps = am.getRunningAppProcesses();
        java.util.ArrayList<String> names = new java.util.ArrayList<>();
        java.util.List<long[]> values = new java.util.ArrayList<>();
        long first = Long.MAX_VALUE;
        if (ps != null) for (android.app.ActivityManager.RunningAppProcessInfo p : ps) {
            if (p.pkgList == null || !java.util.Arrays.asList(p.pkgList).contains(pkg)) continue;
            names.add(p.processName);
            String[] f = stat(p.pid);
            values.add(new long[] {p.pid, pss(p.pid), f == null ? -1 : Long.parseLong(f[11]) + Long.parseLong(f[12])});   // utime, stime
            if (f != null) first = Math.min(first, Long.parseLong(f[19]));   // starttime
        }
        long hz = android.system.Os.sysconf(android.system.OsConstants._SC_CLK_TCK);
        if (first < Long.MAX_VALUE) r.putLong("started_ms", android.os.SystemClock.elapsedRealtime() - first * 1000 / hz);   // ago
        int[] pids = new int[values.size()];
        long[] pss = new long[pids.length], cpu = new long[pids.length];
        for (int i = 0; i < pids.length; i++) { pids[i] = (int) values.get(i)[0]; pss[i] = values.get(i)[1]; cpu[i] = values.get(i)[2]; }
        r.putStringArrayList("process_names", names);
        r.putIntArray("pids", pids);
        r.putLongArray("pss", pss);
        r.putLongArray("cpu_ticks", cpu);
        r.putLong("ticks_per_s", hz);
        r.putInt("cpus", Runtime.getRuntime().availableProcessors());
        return r;
    }

    /** AppConfig "perf PACKAGE" with "picture": its window now, as Android takes it for the recent apps (a window that forbids pictures is blank in it) */
    static Bundle picture(android.content.Context ctx, String pkg) {
        Bundle r = new Bundle();
        for (int id : tasks(ctx.getSystemService(android.app.ActivityManager.class), pkg)) {
            android.window.TaskSnapshot s;
            try { s = android.window.TaskSnapshotManager.getInstance().takeTaskSnapshot(id, false); }
            catch (android.os.RemoteException | RuntimeException e) { D.warn("performance: no picture of " + pkg + ": " + e); continue; }
            if (s != null && s.isRealSnapshot()) { r.putParcelable("picture", s.wrapToBitmap()); break; }
        }
        return r;
    }

    private static java.util.List<Integer> tasks(android.app.ActivityManager am, String pkg) {
        java.util.List<Integer> ids = new java.util.ArrayList<>();
        for (android.app.ActivityManager.RunningTaskInfo t : am.getRunningTasks(100)) {
            android.content.ComponentName c = t.baseActivity != null ? t.baseActivity : t.topActivity;
            if (c != null && c.getPackageName().equals(pkg)) ids.add(t.taskId);
        }
        return ids;
    }

    private static void expire(int id) {
        long now = System.nanoTime() / 1000;
        synchronized (Performance.class) {
            Watched t = WATCHED.get(id);
            if (t == null) return;
            if (t.until > now) {
                LEASES.schedule(() -> expire(id), (t.until - now) / 1000 + 100, java.util.concurrent.TimeUnit.MILLISECONDS);
                return;
            }
            WATCHED.remove(id);
        }
        DesktopTasks.frames(id, false);
    }

    /** /proc/PID/stat from its third field on; null: ended */
    private static String[] stat(int pid) {
        try {
            String s = new String(java.nio.file.Files.readAllBytes(java.nio.file.Paths.get("/proc/" + pid + "/stat")), java.nio.charset.StandardCharsets.UTF_8);
            return s.substring(s.lastIndexOf(')') + 2).split(" ");
        } catch (java.io.IOException | RuntimeException e) {
            return null;
        }
    }
}

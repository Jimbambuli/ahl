package ahl;

import android.os.Bundle;
import java.util.HashMap;
import java.util.Map;

/**
 * What AHL Settings' page Performance shows of an app that only the world knows (AppConfig "perf"): the frames of its windows
 * as the desktop showed them, and the memory and processor time of its processes.
 * Frames: the Wayland bridge tells, for a task the broker watches ("frames ID on", DesktopTasks), when the desktop showed each
 * frame of its window (wp_presentation), the frames it discarded, and the time from a key or button press on the window to
 * the next frame shown ("frames ID DISCARDED TIME... [| LATENCY...]", microseconds of CLOCK_MONOTONIC). A call watches the
 * app's tasks for LEASE_MS; then they are told "off", so nothing is counted while nobody looks.
 * Processes: PSS as ActivityManagerService measures it (Debug.getPss, ProcessMemory), the processor time from /proc/PID/stat
 * of this pid namespace, where the apps' processes are seen.
 */
final class Performance {
    static final int KEEP = 1200, KEEP_INPUT = 64;
    static final long LEASE_MS = 5000;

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

    /** a line "frames ..." of the bridge */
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

    /** AppConfig "perf PACKAGE": its tasks' frames (watched for LEASE_MS more from now), its processes */
    static Bundle of(android.content.Context ctx, String pkg) {
        Bundle r = new Bundle();
        android.app.ActivityManager am = ctx.getSystemService(android.app.ActivityManager.class);
        java.util.List<Integer> ids = new java.util.ArrayList<>();
        for (android.app.ActivityManager.RunningTaskInfo t : am.getRunningTasks(100)) {
            android.content.ComponentName c = t.baseActivity != null ? t.baseActivity : t.topActivity;
            if (c != null && c.getPackageName().equals(pkg)) ids.add(t.taskId);
        }
        long now = System.nanoTime() / 1000;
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
                r.putLong("discarded_" + id, t.discarded);
            }
            r.putIntArray("tasks", tasks);
        }
        r.putLong("now", now);
        java.util.List<android.app.ActivityManager.RunningAppProcessInfo> ps = am.getRunningAppProcesses();
        java.util.ArrayList<String> names = new java.util.ArrayList<>();
        java.util.List<long[]> values = new java.util.ArrayList<>();   // pid, pss kB, cpu ticks
        if (ps != null) for (android.app.ActivityManager.RunningAppProcessInfo p : ps) {
            if (p.pkgList == null || !java.util.Arrays.asList(p.pkgList).contains(pkg)) continue;
            names.add(p.processName);
            values.add(new long[] {p.pid, android.os.Debug.getPss(p.pid, null, null), ticks(p.pid)});
        }
        int[] pids = new int[values.size()];
        long[] pss = new long[pids.length], cpu = new long[pids.length];
        for (int i = 0; i < pids.length; i++) { pids[i] = (int) values.get(i)[0]; pss[i] = values.get(i)[1]; cpu[i] = values.get(i)[2]; }
        r.putStringArrayList("process_names", names);
        r.putIntArray("pids", pids);
        r.putLongArray("pss", pss);
        r.putLongArray("cpu_ticks", cpu);
        r.putLong("ticks_per_s", android.system.Os.sysconf(android.system.OsConstants._SC_CLK_TCK));
        r.putInt("cpus", Runtime.getRuntime().availableProcessors());
        return r;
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

    /** utime + stime of the process (/proc/PID/stat fields 14 and 15), -1 if it is gone */
    private static long ticks(int pid) {
        try {
            String s = new String(java.nio.file.Files.readAllBytes(java.nio.file.Paths.get("/proc/" + pid + "/stat")), java.nio.charset.StandardCharsets.UTF_8);
            String[] f = s.substring(s.lastIndexOf(')') + 2).split(" ");   // from field 3 (the state) on
            return Long.parseLong(f[11]) + Long.parseLong(f[12]);
        } catch (java.io.IOException | RuntimeException e) {
            return -1;
        }
    }
}

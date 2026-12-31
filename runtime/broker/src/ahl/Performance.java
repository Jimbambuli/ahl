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
        boolean held;   // by the overlay (Meter)
        final java.util.ArrayDeque<long[]> drops = new java.util.ArrayDeque<>();   // held: when told (us), how many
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
    static final java.util.concurrent.ScheduledExecutorService LEASES =
            java.util.concurrent.Executors.newSingleThreadScheduledExecutor(r -> { Thread t = new Thread(r, "performance"); t.setDaemon(true); return t; });

    static synchronized void frames(String line) {
        String[] w = line.split(" ");
        if (w.length < 3) return;
        Watched t = WATCHED.get(Integer.parseInt(w[1]));
        if (t == null) return;
        t.discarded += Long.parseLong(w[2]);
        if (t.held) {
            long now = System.nanoTime() / 1000;
            t.drops.add(new long[] {now, Long.parseLong(w[2])});
            while (now - t.drops.peek()[0] > SECOND) t.drops.poll();
        }
        boolean latency = false;
        for (int i = 3; i < w.length; i++) {
            if (w[i].equals("|")) latency = true;
            else if (latency) t.add(t.input, false, Long.parseLong(w[i]));
            else t.add(t.shown, true, Long.parseLong(w[i]));
        }
    }

    private static final long SECOND = 1000000;   // us

    /** The overlay of the task (Meter) needs its frames, or no longer */
    static void hold(int id, boolean on) {
        boolean ends;
        synchronized (Performance.class) {
            Watched t = WATCHED.get(id);
            if (on && t == null) WATCHED.put(id, t = new Watched());
            else if (t == null) return;
            t.held = on;
            t.drops.clear();
            ends = !on && t.until < System.nanoTime() / 1000;   // (else its lease ends it)
            if (ends) WATCHED.remove(id);
        }
        if (on || ends) DesktopTasks.frames(id, on);
    }

    static synchronized long[] shown(int id) {
        Watched t = WATCHED.get(id);
        return t == null ? new long[0] : Watched.last(t.shown, t.shownN);
    }

    /** The frames a second the app draws, also those the desktop did not show for a newer one: over the last second, 0 if it drew none in it */
    static synchronized double drawn(int id) {
        Watched t = WATCHED.get(id);
        long now = System.nanoTime() / 1000;
        if (t == null || t.shownN < 2) return 0;
        long last = t.shown[(t.shownN - 1) % KEEP], first = last;
        if (now - last > SECOND) return 0;
        int n = 0;
        for (int i = t.shownN - 2; i >= 0 && i >= t.shownN - KEEP && last - t.shown[i % KEEP] <= SECOND; i--, n++) first = t.shown[i % KEEP];
        long dropped = 0;
        for (long[] d : t.drops) if (now - d[0] <= SECOND) dropped += d[1];
        return n == 0 ? 0 : (double) n * SECOND / (last - first) + dropped;
    }

    /** kB (PSS) of the app's processes */
    static long memory(String pkg) {
        long kb = 0;
        for (android.app.ActivityManager.RunningAppProcessInfo p : processes(SystemServices.ctx.getSystemService(android.app.ActivityManager.class), pkg)) kb += pss(p.pid);
        return kb;
    }

    private static java.util.List<android.app.ActivityManager.RunningAppProcessInfo> processes(android.app.ActivityManager am, String pkg) {
        java.util.List<android.app.ActivityManager.RunningAppProcessInfo> all = am.getRunningAppProcesses(), r = new java.util.ArrayList<>();
        if (all != null) for (android.app.ActivityManager.RunningAppProcessInfo p : all) if (p.pkgList != null && java.util.Arrays.asList(p.pkgList).contains(pkg)) r.add(p);
        return r;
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

    private static volatile long begun = -1, ready;   // ms since boot: the first process of this AHL (rust/host), the broker serves
    static void ready() {
        ready = android.os.SystemClock.elapsedRealtime();
        String b = System.getenv("AHL_BEGUN");
        if (b != null) begun = Long.parseLong(b);
    }

    /** AppConfig "perf android": AHL and Android without the apps that the user installed */
    private static Bundle system() {
        Bundle r = new Bundle();
        r.putBundle("machine", Machine.read(-1, false));
        long[] u = ComputerCheck.usage(SystemZygote.AppZygote.ofUsersApps());
        r.putLong("now", System.nanoTime() / 1000);
        if (u != null) {
            r.putLongArray("pss", new long[] {u[0]});
            r.putLong("pss_with_apps", u[1]);
            r.putLongArray("cpu_ticks", new long[] {u[2]});
        }
        if (begun >= 0) {
            r.putLong("start_ms", ready - begun);
            r.putLong("started_ms", android.os.SystemClock.elapsedRealtime() - begun);
        }
        r.putLong("ticks_per_s", android.system.Os.sysconf(android.system.OsConstants._SC_CLK_TCK));
        r.putInt("cpus", Runtime.getRuntime().availableProcessors());
        return r;
    }

    /** AppConfig "perf PACKAGE": its tasks' frames (watched for LEASE_MS more from now), its processes, the machine */
    static Bundle of(android.content.Context ctx, String pkg) {
        if (pkg.equals("android")) return system();
        Bundle r = new Bundle();
        android.app.ActivityManager am = ctx.getSystemService(android.app.ActivityManager.class);
        java.util.List<Integer> ids = tasks(am, pkg);
        long now = System.nanoTime() / 1000;
        int uid = -1;
        try { uid = ctx.getPackageManager().getApplicationInfo(pkg, 0).uid; }
        catch (android.content.pm.PackageManager.NameNotFoundException e) { }   // (uninstalled meanwhile)
        r.putBundle("machine", Machine.read(uid, !ids.isEmpty() || pkg.equals(AppConfig.STARTER)));   // (AHL Settings': the page without an app)
        synchronized (Performance.class) {
            int[] tasks = new int[ids.size()];
            for (int i = 0; i < tasks.length; i++) {
                int id = tasks[i] = ids.get(i);
                Watched t = WATCHED.get(id);
                boolean leased = t != null && t.until > now;
                if (t == null) {
                    WATCHED.put(id, t = new Watched());
                    DesktopTasks.frames(id, true);
                }
                if (!leased) {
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
        java.util.ArrayList<String> names = new java.util.ArrayList<>();
        java.util.List<long[]> values = new java.util.ArrayList<>();
        long first = Long.MAX_VALUE;
        for (android.app.ActivityManager.RunningAppProcessInfo p : processes(am, pkg)) {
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
            if (t.held) return;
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

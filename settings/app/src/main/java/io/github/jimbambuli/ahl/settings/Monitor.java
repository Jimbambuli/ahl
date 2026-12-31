package io.github.jimbambuli.ahl.settings;

import android.content.Context;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * The last minute of an app and of the machine, asked of the broker once a second (AppConfig perf) while the page shows it or it is recorded, else not at all.
 * All of it lives on the main thread but the question itself.
 */
final class Monitor {
    static final long POLL_MS = 1000, SPAN_US = 60_000_000;
    private static final long LEASE_US = 5_000_000;   // the broker counts on for so long after a question (ahl.Performance)
    private static final int FRAMES = 1 << 16;   // a minute at 1000 FPS
    private static final ExecutorService ASK = Executors.newSingleThreadExecutor();
    private static final Map<String, Monitor> ALL = new HashMap<>();

    /** One second. NaN: not measured, or the machine does not tell. */
    static final class Sample {
        long at;
        float fps = Float.NaN, drawn = Float.NaN, gpu = Float.NaN, gpuNow = Float.NaN, cpu = Float.NaN, appGpu = Float.NaN, appCpu = Float.NaN, power = Float.NaN, powerMax = Float.NaN,
                temp = Float.NaN, tempMax = Float.NaN, cpuTemp = Float.NaN;
        long vram = -1, vramTotal = -1, vramApp = -1, lentApp = -1, pss = -1, pssWithApps = -1, gpuHz = -1, startedMs = -1, startMs = -1;
        int fan = -1, cpus = 1;
        boolean asleep, gpuOfApps, window;
        String card;   // the name of the graphics card the values are of; null: not known (yet)
        boolean processor;   // ... the processor's, which has the card in it
    }

    final String pkg;
    final ArrayDeque<Sample> samples = new ArrayDeque<>();
    final ArrayDeque<long[]> latencies = new ArrayDeque<>();   // when, µs
    private final long[] frames = new long[FRAMES];
    private int framesN;
    private long since;   // the first question after a pause: the broker counts from then on
    private long closed = Long.MAX_VALUE;   // since when it has no window
    private final Context context;
    private final AppSettingsStore settings;
    private final Handler ui = new Handler(Looper.getMainLooper());
    private Runnable watcher;
    Bundle answer;   // the broker's last
    Recording recording;
    private boolean polling, busy;
    private int task = -1, inputs = -1, gone;
    private long dropped = -1;   // of its window's frames, those the desktop did not show for a newer one
    private long lastCpuTicks = -1, lastBusy = -1, lastTotal = -1, lastEnergy = -1, lastAt;
    private final Map<String, long[]> lastEngines = new HashMap<>();

    private Monitor(Context c, String pkg) {
        context = c.getApplicationContext();
        settings = new AppSettingsStore(context.getContentResolver());
        this.pkg = pkg;
    }

    /** The app's (the machine's alone: AHL Settings' own package). */
    static Monitor of(Context c, String pkg) {
        ALL.values().removeIf(m -> !m.polling && !m.pkg.equals(pkg));
        return ALL.computeIfAbsent(pkg, p -> new Monitor(c, p));
    }

    /** The recording under way, or null. */
    static Monitor recorded() {
        for (Monitor m : ALL.values()) if (m.recording != null) return m;
        return null;
    }

    void watch(Runnable each) {
        watcher = each;
        poll();
    }

    void unwatch(Runnable each) {
        if (watcher == each) watcher = null;
    }

    void record() {
        recording = new Recording(pkg, System.currentTimeMillis());
        gone = 0;
        poll();
    }

    /** Ends the recording and keeps it; null: it holds no frame. */
    Recording stop() {
        Recording r = recording;
        recording = null;
        if (r == null || r.stats.count() == 0) return null;
        r.finish();
        Recording.keep(context, r);
        return r;
    }

    private void poll() {
        if (polling) return;
        polling = true;
        ui.post(this::ask);
    }

    private void ask() {
        if (watcher == null && recording == null) {
            polling = false;
            return;
        }
        ui.postDelayed(this::ask, POLL_MS);
        if (busy) return;
        busy = true;
        ASK.execute(() -> {
            Bundle b = settings.perf(pkg);
            ui.post(() -> {
                busy = false;
                answer = b;
                if (b != null) take(b);
                if (watcher != null) watcher.run();
            });
        });
    }

    private void take(Bundle p) {
        long now = p.getLong("now"), before = lastAt;
        lastAt = now;
        if (now - before > LEASE_US) {   // not asked meanwhile: no difference to form
            lastCpuTicks = lastBusy = lastEnergy = -1;
            lastEngines.clear();
            inputs = -1;
            dropped = -1;
            since = now;
        }
        Sample s = new Sample();
        s.at = now;
        boolean window = frames(p, now);
        s.window = window;
        long droppedBefore = dropped;
        dropped = window ? p.getLong("discarded_" + task) : -1;
        if (window) {
            s.fps = rate(now);
            if (droppedBefore >= 0 && dropped >= droppedBefore) s.drawn = s.fps + (dropped - droppedBefore) * 1e6f / (now - before);
        }
        closed = window ? Long.MAX_VALUE : Math.min(closed, now);
        processes(p, s, now - before);
        Bundle m = p.getBundle("machine");
        if (m != null) machine(m, s, now - before);
        samples.add(s);
        while (samples.peek().at < now - SPAN_US - 2_000_000) samples.poll();
        while (!latencies.isEmpty() && latencies.peek()[0] < now - SPAN_US) latencies.poll();
        if (recording != null) {
            recording.second(s, now);
            gone = p.getIntArray("pids") == null || p.getIntArray("pids").length == 0 ? gone + 1 : 0;
            if (gone >= 3 || recording.full()) RecordService.stop(context);
        }
    }

    /** Takes over the frames shown since the last call; false: the app has no window. */
    private boolean frames(Bundle p, long now) {
        int[] tasks = p.getIntArray("tasks");
        if (tasks == null || tasks.length == 0) return false;
        int best = tasks[0];
        long newest = -1;
        for (int t : tasks) {
            long[] s = p.getLongArray("shown_" + t);
            if (s != null && s.length > 0 && s[s.length - 1] > newest) {
                newest = s[s.length - 1];
                best = t;
            }
        }
        if (best != task) {   // another window: its own frames, no time between the two
            task = best;
            framesN = 0;
            dropped = -1;
            inputs = -1;
        }
        long[] shown = p.getLongArray("shown_" + best);
        if (shown != null) for (long t : shown) {
            long last = framesN == 0 ? 0 : frame(framesN - 1);
            if (t <= last) continue;
            if (recording != null && last > 0) recording.stats.add(t - last);
            frames[framesN++ & (FRAMES - 1)] = t;
            if (framesN == 1 << 30) framesN = 0;
        }
        long[] in = p.getLongArray("input_" + best);
        int n = p.getInt("inputs_" + best);
        if (in != null && inputs >= 0) {
            int fresh = Math.min(Math.max(0, n - inputs), in.length);
            for (int i = 0; i < fresh; i++) {
                long us = in[in.length - fresh + i];
                latencies.add(new long[]{now - 1_000_000 + 1_000_000L * (i + 1) / fresh, us});
                if (recording != null) recording.latencies.add((int) us);
            }
        }
        inputs = n;
        return true;
    }

    private long frame(int i) {
        return frames[i & (FRAMES - 1)];
    }

    /** The frames of the second before the newest one (the desktop tells them four times a second). */
    private float rate(long now) {
        long last = framesN == 0 ? 0 : frame(framesN - 1);
        if (last < since) return now - since < 2_000_000 ? Float.NaN : 0;   // none told yet
        if (now - last > 700_000) return 0;
        int n = 0;
        for (int i = framesN - 1; i > Math.max(0, framesN - FRAMES) && frame(i) > last - 1_000_000; i--) n++;
        long span = n == 0 ? 0 : last - frame(framesN - 1 - n);
        return span <= 0 ? 0 : span >= 2_000_000 ? 0 : n * 1e6f / span;
    }

    /** The first frame since then whose time (to the one before it) is known. */
    private int since(long t) {
        int from = Math.max(1, framesN - FRAMES + 1), i = framesN;
        while (i > from && frame(i - 1) > t) i--;
        return Math.max(from, i);
    }

    FrameStats minute() {
        FrameStats s = new FrameStats();
        for (int i = since(lastAt - SPAN_US); i < framesN; i++) s.add(frame(i) - frame(i - 1));
        return s;
    }

    /** The minute's frames in steps of stepUs as points (time, value): their rate, or with times their time in ms and the longest where it stands out. */
    float[] curve(long stepUs, boolean times) {
        List<float[]> points = new ArrayList<>();
        long from = (lastAt - SPAN_US) / stepUs * stepUs, end = Math.min(closed - POLL_MS * 1000, lastAt - 400_000);   // (the newest are still on their way)
        int i = since(from);
        for (long at = from; at + stepUs <= end; at += stepUs) {
            long sum = 0, longest = 0;
            int n = 0;
            for (; i < framesN && frame(i) <= at + stepUs; i++) {
                long d = frame(i) - frame(i - 1);
                if (d >= FrameStats.PAUSE_US) continue;
                sum += d;
                longest = Math.max(longest, d);
                n++;
            }
            float x = 1 - (lastAt - at - stepUs / 2f) / SPAN_US;
            if (framesN == 0 || at + stepUs < frame(Math.max(0, framesN - FRAMES))) continue;   // before its window
            if (!asked(at)) {
                points.add(new float[]{x, Float.NaN});
                continue;
            }
            if (!times) points.add(new float[]{x, n == 0 ? 0 : n * 1e6f / sum});
            else if (n == 0) points.add(new float[]{x, Float.NaN});
            else {
                points.add(new float[]{x, sum / 1000f / n});
                if (longest > 1.5 * sum / n) points.add(new float[]{x + 0.0005f, longest / 1000f});
            }
        }
        float[] r = new float[points.size() * 2];
        for (int k = 0; k < points.size(); k++) {
            r[2 * k] = points.get(k)[0];
            r[2 * k + 1] = points.get(k)[1];
        }
        return r;
    }

    /** Whether the broker was counting then: a time nobody asked about is a gap, not 0. */
    private boolean asked(long t) {
        long before = Long.MIN_VALUE / 2;
        for (Sample s : samples) {
            if (s.at >= t) return before < 0 || s.at - before <= LEASE_US;
            before = s.at;
        }
        return true;
    }

    private static float[] array(List<Float> l) {
        float[] r = new float[l.size()];
        for (int i = 0; i < r.length; i++) r[i] = l.get(i);
        return r;
    }

    /** A point; a gap before it where the last one is longer ago than that. */
    private void point(List<Float> l, long at, long before, long most, float v) {
        if (before > 0 && at - before > most) l.addAll(List.of(1 - (float) (lastAt - before) / SPAN_US, Float.NaN));
        l.addAll(List.of(1 - (float) (lastAt - at) / SPAN_US, v));
    }

    interface Value {
        float of(Sample s);
    }

    float[] curve(Value v) {
        List<Float> l = new ArrayList<>();
        long before = 0;
        for (Sample s : samples) {
            point(l, s.at, before, LEASE_US, v.of(s));
            before = s.at;
        }
        return array(l);
    }

    float[] latencyCurve() {
        List<Float> l = new ArrayList<>();
        long before = 0;
        for (long[] x : latencies) {
            point(l, x[0], before, 3_000_000, x[1] / 1000f);
            before = x[0];
        }
        return array(l);
    }

    /** The minute's median from a click or key to the next frame, ms; NaN: none. */
    float latency() {
        long[] l = latencies.stream().mapToLong(x -> x[1]).toArray();
        Arrays.sort(l);
        return l.length == 0 ? Float.NaN : l[l.length / 2] / 1000f;
    }

    Sample last() {
        return samples.peekLast();
    }

    private void processes(Bundle p, Sample s, long passed) {
        long[] pss = p.getLongArray("pss"), ticks = p.getLongArray("cpu_ticks");
        s.cpus = Math.max(1, p.getInt("cpus", 1));
        s.startedMs = p.getLong("started_ms", -1);
        s.startMs = p.getLong("start_ms", -1);   // (AHL itself: how long its start took)
        if (pss == null || pss.length == 0) {
            lastCpuTicks = -1;
            return;
        }
        s.pss = 0;
        for (long v : pss) s.pss += v * 1024;
        s.pssWithApps = p.getLong("pss_with_apps") * 1024;
        long sum = 0;
        for (long v : ticks) sum += Math.max(0, v);
        if (lastCpuTicks >= 0 && sum >= lastCpuTicks) s.appCpu = (sum - lastCpuTicks) * 1e8f / p.getLong("ticks_per_s", 100) / passed / s.cpus;
        lastCpuTicks = sum;
    }

    private void machine(Bundle m, Sample s, long passed) {
        long busy = m.getLong("cpu_busy", -1), total = m.getLong("cpu_total", -1);
        if (lastBusy >= 0 && total > lastTotal) s.cpu = (busy - lastBusy) * 100f / (total - lastTotal);
        lastBusy = busy;
        lastTotal = total;
        s.card = m.getString("gpu_name");
        s.processor = m.getBoolean("gpu_processor");
        s.asleep = m.getBoolean("gpu_asleep");
        s.gpuNow = value(m, "gpu_busy", 1);
        s.gpu = s.gpuNow;
        int n = 1;   // the driver's figure is that of a few ms: the mean of three
        for (java.util.Iterator<Sample> i = samples.descendingIterator(); i.hasNext() && n < 3; n++) {
            Sample b = i.next();
            if (Float.isNaN(b.gpuNow)) break;
            s.gpu += b.gpuNow;
        }
        s.gpu /= n;
        engines(m, s);
        s.vram = m.getLong("vram_used", -1);
        s.vramTotal = m.getLong("vram_total", -1);
        s.vramApp = m.getLong("vram_app", -1);
        s.lentApp = m.getLong("lent_app", -1);
        s.gpuHz = m.getLong("gpu_hz", -1);
        s.temp = value(m, "gpu_temp", 1000);
        s.tempMax = value(m, "gpu_temp_max", 1000);
        s.cpuTemp = value(m, "cpu_temp", 1000);
        s.fan = (int) m.getLong("gpu_fan", -1);
        s.power = value(m, "gpu_power", 1e6f);
        s.powerMax = value(m, "gpu_power_max", 1e6f);
        long energy = m.getLong("gpu_energy", -1);
        if (energy >= 0 && lastEnergy >= 0 && energy >= lastEnergy) s.power = (float) (energy - lastEnergy) / passed;   // µJ per µs
        lastEnergy = energy;
    }

    /** The share of the busiest engine (3D, compute, ...), the app's and, for a driver without a figure of its own, that of all Android apps. */
    private void engines(Bundle m, Sample s) {
        String[] names = m.getStringArray("engines");
        long[] app = m.getLongArray("engines_app"), all = m.getLongArray("engines_all"), total = m.getLongArray("engines_total");
        if (names == null || app == null || all == null || total == null) return;
        float ofApp = Float.NaN, ofAll = Float.NaN;
        for (int i = 0; i < names.length; i++) {
            long[] l = lastEngines.put(names[i], new long[]{app[i], all[i], total[i]});
            if (l == null || total[i] <= l[2] || app[i] < l[0] || all[i] < l[1]) continue;
            float t = total[i] - l[2], x = Math.min(100, (app[i] - l[0]) * 100f / t), y = Math.min(100, (all[i] - l[1]) * 100f / t);
            if (!(ofApp >= x)) ofApp = x;
            if (!(ofAll >= y)) ofAll = y;
        }
        if (s.vramApp >= 0 || m.containsKey("lent_app")) s.appGpu = ofApp;
        if (Float.isNaN(s.gpu) && !s.asleep && !Float.isNaN(ofAll)) {
            s.gpu = ofAll;
            s.gpuOfApps = true;
        }
    }

    private static float value(Bundle m, String key, float unit) {
        return m.containsKey(key) ? m.getLong(key) / unit : Float.NaN;
    }
}

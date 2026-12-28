package io.github.jimbambuli.ahl.settings;

import android.app.ActivityManager;
import android.app.ApplicationExitInfo;
import android.app.ApplicationStartInfo;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.BatteryManager;
import android.os.Bundle;
import android.provider.Settings;
import android.view.View;
import android.widget.LinearLayout;
import android.widget.TextView;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Locale;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** The page Performance, its single values of the app: what Android keeps is read as AOSP Settings does; the system's dumps for it are made only while they are shown. */
final class PerformanceDetails {
    private static final long DUMP_MS = 5000;

    private final MainActivity a;
    private final String pkg;
    private int uid = -1;
    private boolean busy;
    private long dumped = -DUMP_MS;
    private final List<TextView> values = new ArrayList<>();
    private TextView fps, frameTimes, discarded, inputLatency, androidFrames, pss, cpu, translated, sound, startCold,
            startWarm, graphics, window, storage, crashes, background, energy;
    private FrameGraph graph;

    PerformanceDetails(MainActivity a, String pkg) {
        this.a = a;
        this.pkg = pkg;
        try {
            uid = a.getPackageManager().getApplicationInfo(pkg, 0).uid;
        } catch (PackageManager.NameNotFoundException e) {
            // uninstalled meanwhile
        }
    }

    void create(LinearLayout column) {
        Ui.heading(column, R.string.perf_frames);
        LinearLayout f = Ui.card(column);
        fps = value(f, R.string.perf_fps);
        frameTimes = value(f, R.string.perf_frame_times);
        graph = new FrameGraph(a);
        LinearLayout.LayoutParams gl = new LinearLayout.LayoutParams(-1, Ui.dp(a, 140));
        gl.setMargins(Ui.dp(a, 16), Ui.dp(a, 4), Ui.dp(a, 16), Ui.dp(a, 8));
        graph.setId(R.id.perf_graph);
        f.addView(graph, gl);
        discarded = value(f, R.string.perf_discarded);
        inputLatency = value(f, R.string.perf_input_latency);
        androidFrames = value(f, R.string.perf_android_frames);
        Ui.note(f, a.getString(R.string.perf_frames_text));

        Ui.heading(column, R.string.perf_resources);
        LinearLayout m = Ui.card(column);
        pss = value(m, R.string.perf_pss);
        cpu = value(m, R.string.perf_cpu);
        translated = value(m, R.string.perf_architecture);
        sound = value(m, R.string.perf_sound);

        Ui.heading(column, R.string.perf_start_display);
        LinearLayout s = Ui.card(column);
        startCold = value(s, R.string.perf_start_cold);
        startWarm = value(s, R.string.perf_start_warm);
        graphics = value(s, R.string.perf_graphics);
        window = value(s, R.string.perf_window);

        Ui.heading(column, R.string.perf_more);
        LinearLayout o = Ui.card(column);
        Ui.fact(o, a.getString(R.string.perf_network), a.getString(R.string.perf_network_none));
        storage = value(o, R.string.perf_storage);
        Ui.android(a, o, R.id.perf_app_info, a.getString(R.string.app_info), null,
                new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", pkg, null)));
        crashes = value(o, R.string.perf_crashes);
        Ui.next(o, R.id.perf_to_troubleshooting, a.getString(R.string.page_troubleshooting), a.getString(R.string.perf_crashes_text),
                v -> a.open(MainActivity.Section.TROUBLESHOOTING, true));
        background = value(o, R.string.perf_background);
        energy = value(o, R.string.perf_energy);
    }

    /** A fact whose value is measured: «…» until then. Its value view is named (R.id.value_N) once it holds a value. */
    private TextView value(LinearLayout card, int name) {
        TextView v = Ui.fact(card, a.getString(name), "…");
        values.add(v);
        return v;
    }

    private void set(TextView v, String text) {
        if (v == null) return;
        v.setText(text == null ? "–" : text);
        int i = values.indexOf(v);
        v.setId(text != null && i >= 0 && i < VALUE_IDS.length ? VALUE_IDS[i] : View.NO_ID);
    }

    private void some(TextView v, String text, int why) {
        if (text != null) set(v, text); else none(v, why);
    }

    /** No value to show, and why. */
    private void none(TextView v, int why) {
        if (v == null) return;
        v.setText(why);
        v.setId(View.NO_ID);
    }

    // in the order made; the tests find them in the view dump
    private static final int[] VALUE_IDS = {R.id.value_fps, R.id.value_frame_times, R.id.value_discarded, R.id.value_input_latency,
            R.id.value_android_frames, R.id.value_pss, R.id.value_cpu, R.id.value_architecture, R.id.value_sound,
            R.id.value_start_cold, R.id.value_start_warm, R.id.value_graphics, R.id.value_window, R.id.value_storage,
            R.id.value_crashes, R.id.value_background, R.id.value_energy};

    /** Once a second: the broker's answer, the shares of the processor (all of it: 100), and now and then the system's dumps. */
    void second(Bundle perf, Monitor.Sample last) {
        if (perf != null) showPerf(perf, last);
        long now = android.os.SystemClock.elapsedRealtime();
        if (busy || now - dumped < DUMP_MS) return;
        busy = true;
        dumped = now;
        PerformancePage.measure.execute(() -> {
            Measured m = measure(pkg);
            a.ui.post(() -> {
                busy = false;
                if (!a.isDestroyed()) show(m);
            });
        });
    }

    /** What the dumps say. */
    private static final class Measured {
        String gfx, audio, gpu, jobs, power;
        List<ApplicationStartInfo> starts;
        List<ApplicationExitInfo> exits;
        int dropboxCrashes = -1, dropboxHangs = -1;
        android.app.usage.StorageStats storage;
    }

    private Measured measure(String p) {
        Measured m = new Measured();
        m.gfx = Diagnostics.dump("gfxinfo", p);
        m.audio = Diagnostics.dump("media.audio_flinger");
        m.gpu = Diagnostics.dump("gpu");
        m.jobs = Diagnostics.dump("jobscheduler");   // (with a package it asks for INTERACT_ACROSS_USERS)
        m.power = Diagnostics.dump("power");
        m.starts = Diagnostics.starts(a, p);
        m.exits = Diagnostics.exits(a, p);
        int c = 0, h = 0;
        for (Diagnostics.Crash x : Diagnostics.crashes(a, p)) if (x.hang()) h++; else c++;
        m.dropboxCrashes = c;
        m.dropboxHangs = h;
        m.storage = Apps.storage(a, p);
        return m;
    }

    private void show(Measured m) {
        if (m.gfx != null) some(androidFrames, gfxinfo(m.gfx), R.string.perf_no_frames);
        if (m.audio != null) some(sound, audio(m.audio), R.string.perf_no_sound);
        if (m.gfx != null) set(graphics, graphics(m.gfx, m.gpu));
        if (m.starts != null) {
            some(startCold, start(m.starts, ApplicationStartInfo.START_TYPE_COLD), R.string.perf_no_start);
            some(startWarm, start(m.starts, ApplicationStartInfo.START_TYPE_WARM), R.string.perf_no_start);
        }
        if (m.storage != null) set(storage, a.getString(R.string.perf_storage_value, size(m.storage.getAppBytes()),
                size(m.storage.getDataBytes() - m.storage.getCacheBytes()), size(m.storage.getCacheBytes())));
        if (m.exits != null) set(crashes, crashes(m));
        if (m.jobs != null) set(background, background(m.jobs, m.power));
        set(window, window());
        try {
            set(translated, Apps.architecture(a, a.getPackageManager().getApplicationInfo(pkg, 0)));
        } catch (PackageManager.NameNotFoundException e) {
            set(translated, null);
        }
    }

    private void showPerf(Bundle p, Monitor.Sample sample) {
        int[] tasks = p.getIntArray("tasks");
        long now = p.getLong("now");
        long[] shown = new long[0], input = new long[0];
        long dropped = 0;
        if (tasks != null) for (int t : tasks) {
            long[] s = p.getLongArray("shown_" + t);
            if (s != null && s.length > 0 && (shown.length == 0 || s[s.length - 1] > shown[shown.length - 1])) {
                shown = s;
                input = p.getLongArray("input_" + t);
                dropped = p.getLong("discarded_" + t);
            }
        }
        float period = a.getDisplay() != null ? 1000f / a.getDisplay().getRefreshRate() : 16.67f;
        if (shown.length >= 2) {
            long[] d = new long[shown.length - 1];
            for (int i = 1; i < shown.length; i++) d[i - 1] = shown[i] - shown[i - 1];
            int recent = 0;
            long last = shown[shown.length - 1];  // the second before the last frame (the bridge tells every 250 ms)
            if (now - last < 500_000) for (long s : shown) if (s > last - 1_000_000) recent++;
            double avg = (shown.length - 1) * 1e6 / (shown[shown.length - 1] - shown[0]);
            long[] sorted = d.clone();
            Arrays.sort(sorted);
            int k = Math.max(1, sorted.length / 100);
            double worst = 0;
            for (int i = sorted.length - k; i < sorted.length; i++) worst += sorted[i];
            double low = 1e6 / (worst / k);
            set(fps, a.getString(R.string.perf_fps_value, recent, fmt(avg), fmt(low)));
            set(frameTimes, a.getString(R.string.perf_frame_times_value, fmt(sorted[sorted.length / 2] / 1000.0),
                    fmt(sorted[sorted.length - 1] / 1000.0), d.length));
            graph.set(d, period);
        } else {
            none(fps, R.string.perf_no_frames);
            set(frameTimes, null);
        }
        set(discarded, String.valueOf(dropped));
        if (input != null && input.length > 0) {
            long[] s = input.clone();
            Arrays.sort(s);
            set(inputLatency, a.getString(R.string.perf_latency_value, fmt(s[s.length / 2] / 1000.0), fmt(input[input.length - 1] / 1000.0), s.length));
        } else {
            none(inputLatency, R.string.perf_no_input);
        }
        long[] pssKb = p.getLongArray("pss");
        if (pssKb != null && pssKb.length > 0) {
            long sum = 0;
            for (long v : pssKb) sum += v;
            set(pss, a.getString(R.string.perf_pss_value, size(sum * 1024), pssKb.length));
            if (!Float.isNaN(sample.appCpu)) {
                set(cpu, a.getString(R.string.perf_cpu_value, fmt(sample.appCpu * sample.cpus), fmt(sample.appCpu)));
                some(energy, energy(sample), R.string.perf_energy_none);
            }
        } else {
            none(pss, R.string.perf_not_running);
            none(cpu, R.string.perf_not_running);
        }
    }

    private static final Pattern GFX_TOTAL = Pattern.compile("(?m)^Total frames rendered: (\\d+)"),
            GFX_JANKY = Pattern.compile("(?m)^Janky frames: (\\d+) \\(([\\d.]+)%\\)"),
            GFX_P50 = Pattern.compile("(?m)^50th percentile: (\\d+)ms"), GFX_P99 = Pattern.compile("(?m)^99th percentile: (\\d+)ms"),
            GFX_PIPELINE = Pattern.compile("(?m)^Pipeline=(.+)$");

    /** gfxinfo: the frames the app drew (all its processes' summed), janky ones, its percentiles (the first process'). */
    private String gfxinfo(String d) {
        Matcher t = GFX_TOTAL.matcher(d), j = GFX_JANKY.matcher(d), p50 = GFX_P50.matcher(d), p99 = GFX_P99.matcher(d);
        long total = 0, janky = 0;
        while (t.find()) total += Long.parseLong(t.group(1));
        while (j.find()) janky += Long.parseLong(j.group(1));
        if (total == 0) return null;
        return a.getString(R.string.perf_android_frames_value, total, janky, fmt(janky * 100.0 / total),
                p50.find() ? p50.group(1) : "–", p99.find() ? p99.group(1) : "–");
    }

    private static final Pattern TRACK = Pattern.compile("^\\s+(?:\\S+\\s+)?\\d+\\s+(?:yes|no)\\s+\\d+/\\s*(\\d+)\\s.*$");

    /** AudioFlinger's tracks of the app's uid: its underruns and the latency AudioFlinger reports for each (ms). */
    private String audio(String d) {
        long underruns = 0;
        double latency = -1;
        int n = 0;
        for (String l : d.split("\n")) {
            Matcher m = TRACK.matcher(l);
            if (!m.matches() || Integer.parseInt(m.group(1)) != uid) continue;
            String[] f = l.trim().split("\\s+");
            // from the end: Underruns Flushed BitPerfect InternalMute Latency (number and its kind: t, k)
            if (f.length < 7) continue;
            try {
                underruns += Long.parseLong(f[f.length - 6]);
                latency = Math.max(latency, Double.parseDouble(f[f.length - 2]));
                n++;
            } catch (NumberFormatException e) {
                // a row of another layout
            }
        }
        if (n == 0) return null;
        return a.getString(R.string.perf_sound_value, n, underruns, latency < 0 ? "–" : fmt(latency));
    }

    /** The graphics interfaces the app opened, by GpuService's dump. */
    static List<String> apis(String gpu, String pkg) {
        List<String> l = new ArrayList<>();
        int at = gpu == null ? -1 : gpu.indexOf("appPackageName = " + pkg + "\n");
        if (at < 0) return l;
        String s = gpu.substring(at);
        int next = s.indexOf("appPackageName = ", 1);
        if (next > 0) s = s.substring(0, next);
        if (s.contains("angleInUse = 1")) l.add("GLES (ANGLE)");
        if (s.contains("createdVulkanDevice = 1")) l.add("Vulkan");
        return l;
    }

    private static final Pattern SF_GLES = Pattern.compile("(?m)^GLES: (.+)$");

    /** The app's renderer, ANGLE and Vulkan use, and the GPU and driver (from SurfaceFlinger's GLES line). */
    private String graphics(String gfx, String gpu) {
        StringBuilder b = new StringBuilder();
        Matcher p = GFX_PIPELINE.matcher(gfx);
        if (p.find()) b.append(p.group(1));
        for (String api : apis(gpu, pkg)) b.append(b.length() > 0 ? " · " : "").append(api);
        String sf = renderer();
        if (sf != null) b.append(b.length() > 0 ? "\n" : "").append(sf);
        return b.length() == 0 ? null : b.toString();
    }

    private static String rendererLine;

    /** SurfaceFlinger's GLES line (it does not change while the world runs). */
    static String renderer() {
        if (rendererLine == null) {
            Matcher m = SF_GLES.matcher(Diagnostics.dump("SurfaceFlinger"));
            if (m.find()) rendererLine = m.group(1);
        }
        return rendererLine;
    }

    /** The newest start of that kind: launch to the first frame (ApplicationStartInfo). */
    private String start(List<ApplicationStartInfo> l, int type) {
        for (ApplicationStartInfo s : l) {
            if (s.getStartType() != type) continue;
            java.util.Map<Integer, Long> t = s.getStartupTimestamps();
            Long launch = t.get(ApplicationStartInfo.START_TIMESTAMP_LAUNCH), first = t.get(ApplicationStartInfo.START_TIMESTAMP_FIRST_FRAME);
            if (launch == null || first == null || first < launch) continue;
            return a.getString(R.string.perf_ms, fmt((first - launch) / 1e6));
        }
        return null;
    }

    /** The app's window on the display: its size (task bounds, px), the display's scale and refresh rate. */
    private String window() {
        android.view.Display d = a.getDisplay();
        if (d == null) return null;
        String size = "–";
        for (ActivityManager.RunningTaskInfo t : a.getSystemService(ActivityManager.class).getRunningTasks(50)) {
            android.content.ComponentName c = t.baseActivity != null ? t.baseActivity : t.topActivity;
            if (c == null || !c.getPackageName().equals(pkg)) continue;
            try {   // TaskInfo.configuration (hidden): the task's bounds as WindowManager has them
                Object conf = t.getClass().getField("configuration").get(t);
                Object wc = conf.getClass().getField("windowConfiguration").get(conf);
                android.graphics.Rect r = (android.graphics.Rect) wc.getClass().getMethod("getBounds").invoke(wc);
                size = r.width() + " × " + r.height();
            } catch (ReflectiveOperationException | RuntimeException e) {
                // another Android
            }
            break;
        }
        float scale = a.getResources().getDisplayMetrics().densityDpi / 160f;
        return a.getString(R.string.perf_window_value, size, fmt(scale), fmt(d.getRefreshRate()));
    }

    private String crashes(Measured m) {
        int c = 0, n = 0, h = 0;
        for (ApplicationExitInfo e : m.exits) {
            if (e.getReason() == ApplicationExitInfo.REASON_CRASH) c++;
            else if (e.getReason() == ApplicationExitInfo.REASON_CRASH_NATIVE) n++;
            else if (e.getReason() == ApplicationExitInfo.REASON_ANR) h++;
        }
        return a.getString(R.string.perf_crashes_value, c, n, h);
    }

    /** The app's jobs and the wake locks held for its uid (its own and those of the system it is in the work source of). */
    private String background(String jobs, String power) {
        int j = 0, w = 0;
        for (String l : jobs.split("\n")) if (l.trim().startsWith("JOB #") && l.contains(" " + pkg + "/")) j++;
        boolean in = false;
        for (String l : power.split("\n")) {
            if (l.startsWith("Wake Locks:")) {
                in = true;
                continue;
            }
            if (in && !l.startsWith("  ")) break;
            if (in && (l.contains("(uid=" + uid + " ") || l.contains("(" + uid + ")"))) w++;
        }
        return a.getString(R.string.perf_background_value, j, w);
    }

    /** On a laptop on battery: the app's share of the processor's busy time times the battery's power now. An estimate. */
    private String energy(Monitor.Sample last) {
        Intent b = a.registerReceiver(null, new android.content.IntentFilter(Intent.ACTION_BATTERY_CHANGED));
        if (b == null || !b.getBooleanExtra(BatteryManager.EXTRA_PRESENT, false) || b.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) != 0)
            return null;
        long current = a.getSystemService(BatteryManager.class).getLongProperty(BatteryManager.BATTERY_PROPERTY_CURRENT_NOW);
        int mv = b.getIntExtra(BatteryManager.EXTRA_VOLTAGE, 0);
        if (current == Long.MIN_VALUE || current == 0 || mv <= 0 || Float.isNaN(last.cpu))
            return null;
        double watts = Math.abs(current) / 1e6 * mv / 1e3;
        double share = last.cpu > 0 ? Math.min(1, last.appCpu / last.cpu) : 0;
        return a.getString(R.string.perf_energy_value, fmt(watts * share), fmt(watts));
    }

    static String fmt(double v) {
        return v >= 100 ? String.format(Locale.getDefault(), "%.0f", v) : String.format(Locale.getDefault(), "%.1f", v);
    }

    private String size(long bytes) {
        return android.text.format.Formatter.formatShortFileSize(a, Math.max(0, bytes));
    }
}

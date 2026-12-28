package io.github.jimbambuli.ahl.settings;

import android.content.Context;
import android.util.AtomicFile;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/** A recording of an app's frames, kept in AHL Settings' own data (files/recordings.json, the newest first). */
final class Recording {
    private static final int KEEP = 100, POINTS = 240;
    private static final long MOST_US = 4 * 3600 * 1_000_000L;

    final String pkg;
    final long begun;   // wall clock, ms
    long seconds;
    float average = Float.NaN, low = Float.NaN, latency = Float.NaN, gpu = Float.NaN, cpu = Float.NaN, temp = Float.NaN, power = Float.NaN;
    float[] fps = new float[0];

    // while it runs
    final FrameStats stats = new FrameStats();
    final List<Integer> latencies = new ArrayList<>();
    private final List<Float> rates = new ArrayList<>();
    private final float[] sums = new float[3];
    private final int[] counts = new int[3];
    private long from = -1, to;

    Recording(String pkg, long begun) {
        this.pkg = pkg;
        this.begun = begun;
    }

    void second(Monitor.Sample s, long now) {
        if (from < 0) from = now;
        to = now;
        if (!Float.isNaN(s.fps)) rates.add(s.fps);
        float[] v = {s.gpu, s.cpu, s.power};
        for (int i = 0; i < 3; i++) if (!Float.isNaN(v[i])) {
            sums[i] += v[i];
            counts[i]++;
        }
        if (!Float.isNaN(s.temp) && !(temp >= s.temp)) temp = s.temp;
    }

    long runningS() {
        return from < 0 ? 0 : (to - from) / 1_000_000;
    }

    boolean full() {
        return to - from > MOST_US;
    }

    void finish() {
        seconds = runningS();
        average = stats.average();
        low = stats.low();
        Collections.sort(latencies);
        if (!latencies.isEmpty()) latency = latencies.get(latencies.size() / 2) / 1000f;
        gpu = counts[0] == 0 ? Float.NaN : sums[0] / counts[0];
        cpu = counts[1] == 0 ? Float.NaN : sums[1] / counts[1];
        power = counts[2] == 0 ? Float.NaN : sums[2] / counts[2];
        // a long one in fewer points, each the lowest of its stretch: a drop stays visible
        int n = Math.min(POINTS, rates.size());
        fps = new float[n];
        for (int i = 0; i < n; i++) {
            float least = Float.MAX_VALUE;
            for (int k = i * rates.size() / n; k < (i + 1) * rates.size() / n; k++) least = Math.min(least, rates.get(k));
            fps[i] = least;
        }
    }

    private static AtomicFile file(Context c) {
        return new AtomicFile(new File(c.getFilesDir(), "recordings.json"));
    }

    static synchronized List<Recording> all(Context c) {
        List<Recording> l = new ArrayList<>();
        AtomicFile f = file(c);
        if (!f.getBaseFile().exists()) return l;
        try {
            JSONArray a = new JSONArray(new String(f.readFully(), StandardCharsets.UTF_8));
            for (int i = 0; i < a.length(); i++) l.add(read(a.getJSONObject(i)));
        } catch (IOException | JSONException e) {
            android.util.Log.w("AhlSettings", "recordings: " + e);
        }
        return l;
    }

    static void keep(Context c, Recording r) {
        List<Recording> l = all(c);
        l.add(0, r);
        write(c, l.subList(0, Math.min(KEEP, l.size())));
    }

    static void delete(Context c, Recording r) {
        List<Recording> l = all(c);
        l.removeIf(x -> x.begun == r.begun && x.pkg.equals(r.pkg));
        write(c, l);
    }

    private static synchronized void write(Context c, List<Recording> l) {
        AtomicFile f = file(c);
        FileOutputStream o = null;
        try {
            JSONArray a = new JSONArray();
            for (Recording r : l) a.put(r.json());
            o = f.startWrite();
            o.write(a.toString().getBytes(StandardCharsets.UTF_8));
            f.finishWrite(o);
        } catch (IOException | JSONException e) {
            f.failWrite(o);
            android.util.Log.w("AhlSettings", "recordings: " + e);
        }
    }

    private JSONObject json() throws JSONException {
        JSONObject o = new JSONObject().put("package", pkg).put("begun", begun).put("seconds", seconds);
        String[] names = {"average", "low", "latency_ms", "gpu", "cpu", "gpu_temp", "gpu_power"};
        float[] v = {average, low, latency, gpu, cpu, temp, power};
        for (int i = 0; i < v.length; i++) if (!Float.isNaN(v[i])) o.put(names[i], v[i]);
        JSONArray a = new JSONArray();
        for (float x : fps) a.put(Math.round(x * 10) / 10.0);
        return o.put("fps", a);
    }

    private static Recording read(JSONObject o) throws JSONException {
        Recording r = new Recording(o.getString("package"), o.getLong("begun"));
        r.seconds = o.getLong("seconds");
        r.average = (float) o.optDouble("average");
        r.low = (float) o.optDouble("low");
        r.latency = (float) o.optDouble("latency_ms");
        r.gpu = (float) o.optDouble("gpu");
        r.cpu = (float) o.optDouble("cpu");
        r.temp = (float) o.optDouble("gpu_temp");
        r.power = (float) o.optDouble("gpu_power");
        JSONArray a = o.getJSONArray("fps");
        r.fps = new float[a.length()];
        for (int i = 0; i < r.fps.length; i++) r.fps[i] = (float) a.getDouble(i);
        return r;
    }
}

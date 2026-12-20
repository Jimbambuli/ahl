package io.github.jimbambuli.ahl.settings;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.net.http.HttpResponseCache;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.util.LruCache;

import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** OpenStreetMap's standard tiles for WorldMapView, as its tile usage policy (operations.osmfoundation.org/policies/tiles)
 *  asks: a User-Agent with the app's name and version; only the tiles of the part the user looks at, while it is shown, no
 *  prefetching or bulk download, at most two requests at a time; kept in a cache on the disk as the servers' HTTP
 *  headers allow (HttpResponseCache, at most 50 MB) and in memory; a tile that failed is asked for again a minute later
 *  at the earliest. The attribution «© OpenStreetMap contributors» is on the map while tiles are shown (LocationPage). */
final class MapTiles {
    static final String URL = "https://tile.openstreetmap.org/%d/%d/%d.png";
    static final String COPYRIGHT = "https://www.openstreetmap.org/copyright";
    static final int SIZE = 256, MAX_LEVEL = 19;
    private static final int TIMEOUT_MS = 15000, RETRY_MS = 60000;
    private static MapTiles instance;

    private final String userAgent;
    private final LruCache<String, Bitmap> memory = new LruCache<>(48);
    private final ExecutorService fetch = Executors.newFixedThreadPool(2);
    private final Handler main = new Handler(Looper.getMainLooper());
    private final Set<String> wanted = new HashSet<>();      // the tiles shown now (the last draw's)
    private final Set<String> running = new HashSet<>();
    private final Map<String, Long> failed = new HashMap<>();   // when a tile failed (elapsedRealtime)
    private final Map<String, List<Runnable>> waiting = new HashMap<>();

    private MapTiles(Context c, String userAgent) {
        this.userAgent = userAgent;
        if (HttpResponseCache.getInstalled() == null) {
            try {
                HttpResponseCache.install(new File(c.getCacheDir(), "http"), 50L << 20);
            } catch (IOException e) {
                android.util.Log.w("MapTiles", "no cache on the disk: " + e);
            }
        }
    }

    /** The process' tiles (one cache, one limit of requests for all maps). */
    static synchronized MapTiles get(Context c, String userAgent) {
        if (instance == null) instance = new MapTiles(c.getApplicationContext(), userAgent);
        return instance;
    }

    private static String key(int z, int x, int y) {
        return z + "/" + x + "/" + y;
    }

    /** The tiles of level z from x0, y0 to x1, y1 are the ones shown: a request for another one not yet begun is dropped. */
    synchronized void shown(int z, int x0, int y0, int x1, int y1) {
        wanted.clear();
        for (int y = y0; y <= y1; y++) for (int x = x0; x <= x1; x++) wanted.add(key(z, x, y));
    }

    /** The tile from memory, or null. */
    Bitmap cached(int z, int x, int y) {
        return memory.get(key(z, x, y));
    }

    /** The tile, or null: then it is asked for (once), and loaded runs on the main thread when it is there. */
    synchronized Bitmap tile(int z, int x, int y, Runnable loaded) {
        String k = key(z, x, y);
        Bitmap b = memory.get(k);
        if (b != null) return b;
        Long f = failed.get(k);
        if (f != null && SystemClock.elapsedRealtime() - f < RETRY_MS) return null;
        List<Runnable> w = waiting.computeIfAbsent(k, n -> new ArrayList<>());
        if (!w.contains(loaded)) w.add(loaded);
        if (running.add(k)) fetch.execute(() -> load(k, z, x, y));
        return null;
    }

    private void load(String k, int z, int x, int y) {
        synchronized (this) {
            if (!wanted.contains(k)) {       // no more shown: not asked for
                running.remove(k);
                waiting.remove(k);
                return;
            }
        }
        Bitmap b = null;
        try {
            HttpURLConnection c = (HttpURLConnection) new URL(String.format(java.util.Locale.ROOT, URL, z, x, y)).openConnection();
            c.setConnectTimeout(TIMEOUT_MS);
            c.setReadTimeout(TIMEOUT_MS);
            c.setUseCaches(true);
            c.setRequestProperty("User-Agent", userAgent);
            try {
                if (c.getResponseCode() == HttpURLConnection.HTTP_OK) {
                    try (InputStream in = c.getInputStream()) {
                        b = BitmapFactory.decodeStream(in);
                    }
                }
            } finally {
                c.disconnect();
            }
        } catch (IOException | RuntimeException e) {
            android.util.Log.i("MapTiles", "tile " + k + ": " + e);
        }
        List<Runnable> w;
        synchronized (this) {
            running.remove(k);
            w = waiting.remove(k);
            if (b != null) memory.put(k, b);
            else failed.put(k, SystemClock.elapsedRealtime());
        }
        if (b != null && w != null) for (Runnable r : w) main.post(r);
    }
}

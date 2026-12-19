package io.github.jimbambuli.ahl.settings;

import android.os.SystemClock;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.IOException;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;

/** Places by name from OpenStreetMap's Nominatim (https://nominatim.openstreetmap.org), as its usage policy asks: only when
 *  the user searches, an identifying User-Agent, at most one request per second. Blocks; one search at a time. */
final class PlaceSearch {
    private static final String URL = "https://nominatim.openstreetmap.org/search?format=jsonv2&limit=5&q=";
    private static final int TIMEOUT_MS = 15000;
    private static long last = -1000;       // SystemClock.elapsedRealtime() of the last request

    record Place(String name, double latitude, double longitude) {}

    /** userAgent: the app's name and version; languages: Accept-Language (the user's locales). */
    static synchronized List<Place> search(String query, String userAgent, String languages) throws IOException {
        long wait = last + 1000 - SystemClock.elapsedRealtime();
        if (wait > 0) SystemClock.sleep(wait);
        last = SystemClock.elapsedRealtime();
        HttpURLConnection c = (HttpURLConnection) new URL(URL + URLEncoder.encode(query, StandardCharsets.UTF_8)).openConnection();
        c.setConnectTimeout(TIMEOUT_MS);
        c.setReadTimeout(TIMEOUT_MS);
        c.setRequestProperty("User-Agent", userAgent);
        c.setRequestProperty("Accept-Language", languages);
        try {
            if (c.getResponseCode() != HttpURLConnection.HTTP_OK) throw new IOException("HTTP " + c.getResponseCode());
            String body;
            try (InputStream in = c.getInputStream()) {
                body = new String(in.readAllBytes(), StandardCharsets.UTF_8);
            }
            JSONArray a = new JSONArray(body);
            List<Place> places = new ArrayList<>();
            for (int i = 0; i < a.length(); i++) {
                JSONObject o = a.getJSONObject(i);
                places.add(new Place(o.getString("display_name"), Double.parseDouble(o.getString("lat")),
                        Double.parseDouble(o.getString("lon"))));
            }
            return places;
        } catch (JSONException | NumberFormatException e) {
            throw new IOException("unexpected answer", e);
        } finally {
            c.disconnect();
        }
    }
}

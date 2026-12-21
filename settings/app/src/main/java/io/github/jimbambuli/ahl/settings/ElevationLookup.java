package io.github.jimbambuli.ahl.settings;

import org.json.JSONException;
import org.json.JSONObject;

import java.io.IOException;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.Locale;

/** The altitude of a place from OpenTopoData's public service (https://api.opentopodata.org, dataset mapzen: elevation data of
 *  the whole earth), only when the user asks for it: the place's coordinates go to the service (its usage rules: an identifying
 *  User-Agent, at most one request per second, which the one button keeps). Blocks. */
final class ElevationLookup {
    static final String HOST = "api.opentopodata.org", DATASET = "mapzen", SOURCE = "OpenTopoData (" + DATASET + ")";
    private static final int TIMEOUT_MS = 15000;

    /** meters: null where the service has no value for the place. */
    record Elevation(Double meters) {}

    static Elevation lookup(double latitude, double longitude, String userAgent) throws IOException {
        String url = String.format(Locale.ROOT, "https://%s/v1/%s?locations=%.5f,%.5f", HOST, DATASET, latitude, longitude);
        HttpURLConnection c = (HttpURLConnection) new URL(url).openConnection();
        c.setConnectTimeout(TIMEOUT_MS);
        c.setReadTimeout(TIMEOUT_MS);
        c.setRequestProperty("User-Agent", userAgent);
        try {
            if (c.getResponseCode() != HttpURLConnection.HTTP_OK) throw new IOException("HTTP " + c.getResponseCode());
            String body;
            try (InputStream in = c.getInputStream()) {
                body = new String(in.readAllBytes(), StandardCharsets.UTF_8);
            }
            return parse(body);
        } finally {
            c.disconnect();
        }
    }

    static Elevation parse(String body) throws IOException {
        try {
            JSONObject o = new JSONObject(body);
            if (!"OK".equals(o.optString("status"))) throw new IOException("status " + o.optString("status"));
            JSONObject r = o.getJSONArray("results").getJSONObject(0);
            return new Elevation(r.isNull("elevation") ? null : r.getDouble("elevation"));
        } catch (JSONException e) {
            throw new IOException("unexpected answer", e);
        }
    }
}

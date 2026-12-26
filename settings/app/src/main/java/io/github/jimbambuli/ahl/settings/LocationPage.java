package io.github.jimbambuli.ahl.settings;

import android.content.Intent;
import android.net.Uri;
import android.os.Bundle;
import android.view.Gravity;
import android.view.LayoutInflater;
import android.view.View;
import android.view.ViewGroup;
import android.view.inputmethod.EditorInfo;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.RadioGroup;
import android.widget.TextView;

import com.google.android.material.button.MaterialButton;
import com.google.android.material.materialswitch.MaterialSwitch;
import com.google.android.material.snackbar.Snackbar;
import com.google.android.material.textfield.TextInputLayout;

import java.io.IOException;
import java.util.List;
import java.util.Locale;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** The page Location; OpenStreetMap's tiles only when the user switches the detailed map on. */
final class LocationPage extends Page {
    private static final ExecutorService searches = Executors.newSingleThreadExecutor();  // Nominatim, one at a time
    private static final float ZOOM_STEP = 2;
    static final String PREF_TILES = "osm_tiles", PREF_ALTITUDE = "altitude_from_service";

    private AppSettingsStore broker;
    private LocationState state;        // null: not known yet, or not here
    private boolean applying;  // views are being set from the state: nothing to save
    private boolean alive;
    private View root;
    private TextView status, coordinates, searchMessage, nextStart, desktopHint, osm, altitudeSource;
    private LinearLayout page, results;
    private WorldMapView map;
    private EditText query, accuracy, altitude;
    private TextInputLayout accuracyBox, altitudeBox;
    private MaterialButton searchButton, remove, altitudeLookup;
    private RadioGroup modes;

    LocationPage(MainActivity activity) {
        super(activity);
    }

    @Override
    int id() {
        return R.id.shown_location;
    }

    @Override
    CharSequence title() {
        return a.getString(R.string.location);
    }

    /** The map gets the height the rest of the page leaves in the window: at least 360 dp, at most 70 % of it. */
    private void fitMap(int window) {
        View frame = (View) map.getParent();
        int rest = ((ViewGroup) root).getChildAt(0).getHeight() - frame.getHeight();
        int height = Math.max(Ui.dp(a, 360), Math.min(window - rest, window * 7 / 10));
        if (window <= 0 || rest <= 0 || frame.getLayoutParams().height == height) return;
        frame.getLayoutParams().height = height;
        frame.post(frame::requestLayout);
    }

    /** User-Agent for OpenStreetMap requests (their usage policy asks for app name and version). */
    static String userAgent(MainActivity a) {
        return "AHL-Settings/" + a.versionName() + " (" + a.getPackageName() + ")";
    }

    @Override
    void gone() {
        alive = false;
        if (map != null) map.setTiles(null);
    }

    @Override
    View create(ViewGroup parent) {
        alive = true;
        root = LayoutInflater.from(a).inflate(R.layout.page_location, parent, false);
        broker = a.settings;
        status = root.findViewById(R.id.location_status);
        page = root.findViewById(R.id.location_page);
        coordinates = root.findViewById(R.id.location_coordinates);
        searchMessage = root.findViewById(R.id.location_search_message);
        nextStart = root.findViewById(R.id.location_next_start);
        desktopHint = root.findViewById(R.id.location_mode_desktop_hint);
        results = root.findViewById(R.id.location_results);
        map = root.findViewById(R.id.location_map);
        query = root.findViewById(R.id.location_query);
        accuracy = root.findViewById(R.id.location_accuracy);
        altitude = root.findViewById(R.id.location_altitude);
        accuracyBox = root.findViewById(R.id.location_accuracy_box);
        altitudeBox = root.findViewById(R.id.location_altitude_box);
        searchButton = root.findViewById(R.id.location_search);
        remove = root.findViewById(R.id.location_remove);
        modes = root.findViewById(R.id.location_modes);
        osm = root.findViewById(R.id.location_osm_attribution);
        altitudeSource = root.findViewById(R.id.location_altitude_source);
        altitudeLookup = root.findViewById(R.id.location_altitude_lookup);
        altitudeLookup.setOnClickListener(v -> lookupAltitude());

        map.setOnChosen((lat, lon) -> choose(lat, lon));
        root.addOnLayoutChangeListener((v, l, t, r, b, ol, ot, or, ob) -> fitMap(b - t));
        page.addOnLayoutChangeListener((v, l, t, r, b, ol, ot, or, ob) -> fitMap(root.getHeight()));
        root.findViewById(R.id.location_zoom_in).setOnClickListener(v -> map.zoomBy(ZOOM_STEP));
        root.findViewById(R.id.location_zoom_out).setOnClickListener(v -> map.zoomBy(1 / ZOOM_STEP));
        // OSM tiles only when the user wants them: each one is a request to its servers
        MaterialSwitch detailed = root.findViewById(R.id.location_detailed_map);
        detailed.setChecked(a.remembered().getBoolean(PREF_TILES, false));
        tiles(detailed.isChecked());
        detailed.setOnCheckedChangeListener((x, on) -> {
            a.remembered().edit().putBoolean(PREF_TILES, on).apply();
            tiles(on);
        });
        osm.setOnClickListener(v -> a.openSystemPage(new Intent(Intent.ACTION_VIEW, Uri.parse(MapTiles.COPYRIGHT))));
        searchButton.setOnClickListener(v -> search());
        query.setOnEditorActionListener((v, action, e) -> {
            if (action != EditorInfo.IME_ACTION_SEARCH) return false;
            search();
            return true;
        });
        entered(accuracy, this::saveAccuracy);
        entered(altitude, this::saveAltitude);
        modes.setOnCheckedChangeListener((g, id) -> {
            if (applying || state == null) return;
            String mode = id == R.id.location_mode_gps ? LocationState.MODE_GPS
                    : id == R.id.location_mode_manual ? LocationState.MODE_MANUAL : LocationState.MODE_DESKTOP;
            if (mode.equals(state.mode())) return;
            Bundle b = new Bundle();
            b.putString("mode", mode);
            put(b);
        });
        remove.setOnClickListener(v -> {
            Bundle b = new Bundle();
            b.putBoolean("clear", true);
            put(b);
        });

        enable(page, false);
        MainActivity.config.execute(() -> {
            LocationState s = broker.location();
            a.runOnUiThread(() -> {
                if (alive) show(s, true);
            });
        });
        return root;
    }

    private void tiles(boolean on) {
        map.setTiles(on ? MapTiles.get(a, userAgent(a)) : null);
        osm.setVisibility(on ? View.VISIBLE : View.GONE);
    }

    /** The views from the broker's state; null: the broker does not answer (not in AHL). */
    private void show(LocationState s, boolean center) {
        state = s;
        if (s == null) {
            status.setText(R.string.location_unavailable);
            enable(page, false);
            return;
        }
        applying = true;
        enable(page, true);
        status.setText(status(s));
        coordinates.setText(s.set() ? a.getString(R.string.location_coordinates, degrees(s.latitude()), degrees(s.longitude()))
                : a.getString(R.string.location_no_place));
        map.setMarker(s.set() ? s.latitude() : Double.NaN, s.set() ? s.longitude() : Double.NaN);
        if (center && s.set()) map.centerOn(s.latitude(), s.longitude(), map.placeZoom() / 4);
        if (!accuracy.hasFocus()) accuracy.setText(number(s.accuracy()));
        if (!altitude.hasFocus()) altitude.setText(number(s.altitude()));
        accuracyBox.setError(null);
        altitudeBox.setError(null);
        modes.check(s.mode().equals(LocationState.MODE_GPS) ? R.id.location_mode_gps
                : s.mode().equals(LocationState.MODE_MANUAL) ? R.id.location_mode_manual : R.id.location_mode_desktop);
        desktopHint.setText(s.gnss() ? a.getString(R.string.location_mode_desktop_hint) + "\n" + a.getString(R.string.location_gnss)
                : a.getString(R.string.location_mode_desktop_hint));
        // what needs a place set by hand
        accuracyBox.setEnabled(s.set());
        remove.setEnabled(s.set());
        root.findViewById(R.id.location_mode_manual).setEnabled(s.set());
        root.findViewById(R.id.location_mode_gps).setEnabled(s.set());
        altitudeBox.setEnabled(s.set() && s.mode().equals(LocationState.MODE_GPS));
        altitudeLookup.setEnabled(altitudeBox.isEnabled());
        showAltitudeSource(s);
        nextStart.setVisibility(s.gpsFeature() != s.gpsWorld() ? View.VISIBLE : View.GONE);
        applying = false;
    }

    private int status(LocationState s) {
        if (!s.mode().equals(LocationState.MODE_DESKTOP)) return R.string.location_status_manual;
        switch (s.desktop()) {
            case LocationState.DESKTOP_LOCATED:
                return R.string.location_status_located;
            case LocationState.DESKTOP_NONE:
                return s.set() ? R.string.location_status_none_place : R.string.location_status_none;
            case LocationState.DESKTOP_REFUSED:
                return s.set() ? R.string.location_status_refused_place : R.string.location_status_refused;
            default:
                return R.string.location_status_unknown;
        }
    }

    /** Sets the place; a new place gets the accuracy in the field (or the default). */
    private void choose(double latitude, double longitude) {
        if (state == null) return;
        map.setMarker(latitude, longitude);
        Bundle b = new Bundle();
        b.putDouble("latitude", latitude);
        b.putDouble("longitude", longitude);
        if (!state.set()) {
            Double v = parse(accuracy, LocationState.ACCURACY_MIN, LocationState.ACCURACY_MAX);
            b.putFloat("accuracy", v != null ? v.floatValue() : LocationState.ACCURACY_DEFAULT);
        }
        put(b);
    }

    private void saveAccuracy() {
        if (state == null || applying || !state.set()) return;
        Double v = parse(accuracy, LocationState.ACCURACY_MIN, LocationState.ACCURACY_MAX);
        accuracyBox.setError(v == null ? a.getString(R.string.location_accuracy_invalid) : null);
        if (v == null || v.floatValue() == state.accuracy()) return;
        Bundle b = new Bundle();
        b.putFloat("accuracy", v.floatValue());
        put(b);
    }

    private void saveAltitude() {
        if (state == null || applying || !state.set()) return;
        Double v = parse(altitude, LocationState.ALTITUDE_MIN, LocationState.ALTITUDE_MAX);
        altitudeBox.setError(v == null ? a.getString(R.string.location_altitude_invalid) : null);
        if (v == null || v == state.altitude()) return;
        Bundle b = new Bundle();
        b.putDouble("altitude", v);
        put(b);
    }

    private void put(Bundle changes) {
        MainActivity.config.execute(() -> {
            LocationState s = broker.location(changes);
            LocationState now = s != null ? s : broker.location();
            a.runOnUiThread(() -> {
                if (!alive) return;
                if (s == null && now != null) Snackbar.make(page, R.string.location_save_failed, Snackbar.LENGTH_LONG).show();
                show(now, false);
            });
        });
    }

    /** The altitude's source under the field: the service while the value is the one it gave, else the user's. */
    private void showAltitudeSource(LocationState s) {
        boolean shown = s.set() && s.mode().equals(LocationState.MODE_GPS);
        altitudeSource.setVisibility(shown ? View.VISIBLE : View.GONE);
        String given = a.remembered().getString(PREF_ALTITUDE, null);
        altitudeSource.setText(a.getString(R.string.location_altitude_source,
                given != null && given.equals(number(s.altitude())) ? ElevationLookup.SOURCE : a.getString(R.string.location_altitude_hand)));
    }

    /** On the button only: asks OpenTopoData (ElevationLookup); the value goes into the field and is saved like a typed one. */
    private void lookupAltitude() {
        if (state == null || !state.set() || !altitudeLookup.isEnabled()) return;
        altitudeLookup.setEnabled(false);
        double latitude = state.latitude(), longitude = state.longitude();
        String agent = userAgent(a);
        Snackbar.make(page, R.string.location_altitude_looking, Snackbar.LENGTH_SHORT).show();
        searches.execute(() -> {
            ElevationLookup.Elevation e = null;
            try {
                e = ElevationLookup.lookup(latitude, longitude, agent);
            } catch (IOException x) {
                // no network or no answer: by hand
            }
            ElevationLookup.Elevation found = e;
            a.runOnUiThread(() -> {
                if (!alive) return;
                altitudeLookup.setEnabled(state != null && altitudeBox.isEnabled());
                if (found == null) {
                    Snackbar.make(page, R.string.location_altitude_failed, Snackbar.LENGTH_LONG).show();
                } else if (found.meters() == null || found.meters() < LocationState.ALTITUDE_MIN || found.meters() > LocationState.ALTITUDE_MAX) {
                    Snackbar.make(page, R.string.location_altitude_none, Snackbar.LENGTH_LONG).show();
                } else {
                    double meters = Math.rint(found.meters());
                    a.remembered().edit().putString(PREF_ALTITUDE, number(meters)).apply();
                    altitude.setText(number(meters));
                    saveAltitude();
                    showAltitudeSource(state);
                }
            });
        });
    }

    private void search() {
        String q = query.getText().toString().trim();
        if (q.isEmpty() || !searchButton.isEnabled()) return;
        searchButton.setEnabled(false);
        results.removeAllViews();
        message(a.getString(R.string.location_searching));
        String agent = userAgent(a);
        String languages = a.getResources().getConfiguration().getLocales().toLanguageTags();
        searches.execute(() -> {
            List<PlaceSearch.Place> found;
            try {
                found = PlaceSearch.search(q, agent, languages);
            } catch (IOException e) {
                found = null;
            }
            List<PlaceSearch.Place> places = found;
            a.runOnUiThread(() -> {
                if (!alive) return;
                searchButton.setEnabled(state != null);
                if (places == null) {
                    message(a.getString(R.string.location_search_failed));
                } else if (places.isEmpty()) {
                    message(a.getString(R.string.location_search_none));
                } else {
                    message(null);
                    for (PlaceSearch.Place p : places) results.addView(result(p), new LinearLayout.LayoutParams(-1, -2));
                }
            });
        });
    }

    private View result(PlaceSearch.Place p) {
        MaterialButton b = new MaterialButton(a, null, com.google.android.material.R.attr.borderlessButtonStyle);
        b.setText(p.name());
        b.setAllCaps(false);
        b.setGravity(Gravity.START | Gravity.CENTER_VERTICAL);
        b.setOnClickListener(v -> {
            results.removeAllViews();
            map.centerOn(p.latitude(), p.longitude(), map.placeZoom());
            choose(p.latitude(), p.longitude());
        });
        return b;
    }

    private void message(String text) {
        searchMessage.setText(text);
        searchMessage.setVisibility(text == null ? View.GONE : View.VISIBLE);
    }

    /** Saves a field when the user is done with it: Done on the keyboard, or the focus moves on. */
    private static void entered(EditText field, Runnable save) {
        field.setOnEditorActionListener((v, action, e) -> {
            if (action != EditorInfo.IME_ACTION_DONE) return false;
            save.run();
            return false;
        });
        field.setOnFocusChangeListener((v, has) -> {
            if (!has) save.run();
        });
    }

    private static Double parse(EditText field, double min, double max) {
        try {
            double v = Double.parseDouble(field.getText().toString().trim().replace(',', '.'));
            return v >= min && v <= max ? v : null;
        } catch (NumberFormatException e) {
            return null;
        }
    }

    private static String number(double v) {
        return v == Math.rint(v) ? String.valueOf((long) v) : String.valueOf(v);
    }

    private static String degrees(double v) {
        return String.format(Locale.getDefault(), "%.5f°", v);
    }

    private static void enable(View v, boolean on) {
        v.setEnabled(on);
        if (v instanceof ViewGroup g) for (int i = 0; i < g.getChildCount(); i++) enable(g.getChildAt(i), on);
    }
}

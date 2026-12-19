package io.github.jimbambuli.ahl.settings;

import android.content.pm.PackageManager;
import android.os.Bundle;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.inputmethod.EditorInfo;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.RadioGroup;
import android.widget.TextView;

import androidx.activity.EdgeToEdge;
import androidx.appcompat.app.AppCompatActivity;
import androidx.core.graphics.Insets;
import androidx.core.view.ViewCompat;
import androidx.core.view.WindowInsetsCompat;

import com.google.android.material.button.MaterialButton;
import com.google.android.material.snackbar.Snackbar;
import com.google.android.material.textfield.TextInputLayout;

import java.io.IOException;
import java.util.List;
import java.util.Locale;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** The location apps get: the desktop's, or a place set by hand (on the world map, or found by name with Nominatim), also
 *  as GPS position. The system's broker keeps it (AppSettingsStore.location); each change is saved at once. Without the
 *  broker (not in AHL) the page is shown disabled. */
public final class LocationActivity extends AppCompatActivity {
    private static final ExecutorService searches = Executors.newSingleThreadExecutor();   // Nominatim, one request at a time
    private static final float ZOOM_STEP = 2, ZOOM_PLACE = 8;

    private AppSettingsStore broker;
    private LocationState state;        // null: not known yet, or not here
    private boolean applying;           // the views are set from the state: nothing to save
    private TextView status, coordinates, searchMessage, nextStart, desktopHint;
    private LinearLayout page, results;
    private WorldMapView map;
    private EditText query, accuracy, altitude;
    private TextInputLayout accuracyBox, altitudeBox;
    private MaterialButton searchButton, remove;
    private RadioGroup modes;

    @Override
    protected void onCreate(Bundle saved) {
        EdgeToEdge.enable(this);
        super.onCreate(saved);
        setContentView(R.layout.activity_location);
        ViewCompat.setOnApplyWindowInsetsListener(findViewById(R.id.location_root), (v, insets) -> {
            Insets bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() | WindowInsetsCompat.Type.displayCutout());
            v.setPadding(bars.left, bars.top, bars.right, bars.bottom);
            return WindowInsetsCompat.CONSUMED;
        });
        broker = new AppSettingsStore(getContentResolver());
        status = findViewById(R.id.location_status);
        page = findViewById(R.id.location_page);
        coordinates = findViewById(R.id.location_coordinates);
        searchMessage = findViewById(R.id.location_search_message);
        nextStart = findViewById(R.id.location_next_start);
        desktopHint = findViewById(R.id.location_mode_desktop_hint);
        results = findViewById(R.id.location_results);
        map = findViewById(R.id.location_map);
        query = findViewById(R.id.location_query);
        accuracy = findViewById(R.id.location_accuracy);
        altitude = findViewById(R.id.location_altitude);
        accuracyBox = findViewById(R.id.location_accuracy_box);
        altitudeBox = findViewById(R.id.location_altitude_box);
        searchButton = findViewById(R.id.location_search);
        remove = findViewById(R.id.location_remove);
        modes = findViewById(R.id.location_modes);

        findViewById(R.id.back).setOnClickListener(v -> finish());
        map.setOnChosen((lat, lon) -> choose(lat, lon));
        findViewById(R.id.location_zoom_in).setOnClickListener(v -> map.zoomBy(ZOOM_STEP));
        findViewById(R.id.location_zoom_out).setOnClickListener(v -> map.zoomBy(1 / ZOOM_STEP));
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
            runOnUiThread(() -> {
                if (!isDestroyed()) show(s, true);
            });
        });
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
        coordinates.setText(s.set() ? getString(R.string.location_coordinates, degrees(s.latitude()), degrees(s.longitude()))
                : getString(R.string.location_no_place));
        map.setMarker(s.set() ? s.latitude() : Double.NaN, s.set() ? s.longitude() : Double.NaN);
        if (center && s.set()) map.centerOn(s.latitude(), s.longitude(), ZOOM_PLACE / 2);
        if (!accuracy.hasFocus()) accuracy.setText(number(s.accuracy()));
        if (!altitude.hasFocus()) altitude.setText(number(s.altitude()));
        accuracyBox.setError(null);
        altitudeBox.setError(null);
        modes.check(s.mode().equals(LocationState.MODE_GPS) ? R.id.location_mode_gps
                : s.mode().equals(LocationState.MODE_MANUAL) ? R.id.location_mode_manual : R.id.location_mode_desktop);
        desktopHint.setText(s.gnss() ? getString(R.string.location_mode_desktop_hint) + "\n" + getString(R.string.location_gnss)
                : getString(R.string.location_mode_desktop_hint));
        // what needs a place set by hand
        accuracyBox.setEnabled(s.set());
        remove.setEnabled(s.set());
        findViewById(R.id.location_mode_manual).setEnabled(s.set());
        findViewById(R.id.location_mode_gps).setEnabled(s.set());
        altitudeBox.setEnabled(s.set() && s.mode().equals(LocationState.MODE_GPS));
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
            Double a = parse(accuracy, LocationState.ACCURACY_MIN, LocationState.ACCURACY_MAX);
            b.putFloat("accuracy", a != null ? a.floatValue() : LocationState.ACCURACY_DEFAULT);
        }
        put(b);
    }

    private void saveAccuracy() {
        if (state == null || applying || !state.set()) return;
        Double a = parse(accuracy, LocationState.ACCURACY_MIN, LocationState.ACCURACY_MAX);
        accuracyBox.setError(a == null ? getString(R.string.location_accuracy_invalid) : null);
        if (a == null || a.floatValue() == state.accuracy()) return;
        Bundle b = new Bundle();
        b.putFloat("accuracy", a.floatValue());
        put(b);
    }

    private void saveAltitude() {
        if (state == null || applying || !state.set()) return;
        Double a = parse(altitude, LocationState.ALTITUDE_MIN, LocationState.ALTITUDE_MAX);
        altitudeBox.setError(a == null ? getString(R.string.location_altitude_invalid) : null);
        if (a == null || a == state.altitude()) return;
        Bundle b = new Bundle();
        b.putDouble("altitude", a);
        put(b);
    }

    /** Saves the changes at once; the broker's answer is shown. Refused: a message and the stored state again. */
    private void put(Bundle changes) {
        MainActivity.config.execute(() -> {
            LocationState s = broker.location(changes);
            LocationState now = s != null ? s : broker.location();
            runOnUiThread(() -> {
                if (isDestroyed()) return;
                if (s == null && now != null) Snackbar.make(page, R.string.location_save_failed, Snackbar.LENGTH_LONG).show();
                show(now, false);
            });
        });
    }

    /** Only when the user asks: a request to Nominatim (PlaceSearch), the places found to choose from. */
    private void search() {
        String q = query.getText().toString().trim();
        if (q.isEmpty() || !searchButton.isEnabled()) return;
        searchButton.setEnabled(false);
        results.removeAllViews();
        message(getString(R.string.location_searching));
        String agent = "AHL-Settings/" + versionName() + " (" + getPackageName() + ")";
        String languages = getResources().getConfiguration().getLocales().toLanguageTags();
        searches.execute(() -> {
            List<PlaceSearch.Place> found;
            try {
                found = PlaceSearch.search(q, agent, languages);
            } catch (IOException e) {
                found = null;
            }
            List<PlaceSearch.Place> places = found;
            runOnUiThread(() -> {
                if (isDestroyed()) return;
                searchButton.setEnabled(state != null);
                if (places == null) {
                    message(getString(R.string.location_search_failed));
                } else if (places.isEmpty()) {
                    message(getString(R.string.location_search_none));
                } else {
                    message(null);
                    for (PlaceSearch.Place p : places) results.addView(result(p), new LinearLayout.LayoutParams(-1, -2));
                }
            });
        });
    }

    private View result(PlaceSearch.Place p) {
        MaterialButton b = new MaterialButton(this, null, com.google.android.material.R.attr.borderlessButtonStyle);
        b.setText(p.name());
        b.setAllCaps(false);
        b.setGravity(Gravity.START | Gravity.CENTER_VERTICAL);
        b.setOnClickListener(v -> {
            results.removeAllViews();
            map.centerOn(p.latitude(), p.longitude(), ZOOM_PLACE);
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
            return false;       // the keyboard closes as usual
        });
        field.setOnFocusChangeListener((v, has) -> {
            if (!has) save.run();
        });
    }

    /** The field's number within min..max (a comma counts as the decimal point); null: none or out of range. */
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

    private String versionName() {
        try {
            return getPackageManager().getPackageInfo(getPackageName(), 0).versionName;
        } catch (PackageManager.NameNotFoundException e) {
            return "unknown";
        }
    }

    private static void enable(View v, boolean on) {
        v.setEnabled(on);
        if (v instanceof ViewGroup g) for (int i = 0; i < g.getChildCount(); i++) enable(g.getChildAt(i), on);
    }
}

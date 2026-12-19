package io.github.jimbambuli.ahl.settings;

import android.os.Bundle;

/** The location's settings as the system's broker keeps them (AppSettingsStore.location). set: a place is stored by hand
 *  (latitude, longitude in degrees, altitude in m, accuracy in m: the network location's); mode: what apps get, one of
 *  MODE_*; gpsWorld: this world started with the GPS feature (it is fixed at AHL's start); gnss: the desktop has a real
 *  satellite receiver; desktop: what the desktop gives, one of DESKTOP_*. */
record LocationState(boolean set, double latitude, double longitude, double altitude, float accuracy, String mode,
                     boolean gpsWorld, boolean gnss, String desktop) {
    /** desktop: the desktop's location, else the place set by hand; GPS only from the desktop's receiver. manual: only the
     *  place set by hand, no GPS. gps: the place set by hand from the network and the GPS provider. */
    static final String MODE_DESKTOP = "desktop", MODE_MANUAL = "manual", MODE_GPS = "gps";
    static final String DESKTOP_UNKNOWN = "unknown", DESKTOP_NONE = "none", DESKTOP_REFUSED = "refused",
            DESKTOP_LOCATED = "located";
    /** The accuracy of a new place (m) and the ranges the broker accepts. */
    static final float ACCURACY_DEFAULT = 1000, ACCURACY_MIN = 10, ACCURACY_MAX = 100000;
    static final double ALTITUDE_MIN = -1000, ALTITUDE_MAX = 10000;

    static LocationState from(Bundle b) {
        boolean set = b.getBoolean("set");
        String mode = b.getString("mode"), desktop = b.getString("desktop");
        return new LocationState(set, set ? b.getDouble("latitude") : 0, set ? b.getDouble("longitude") : 0,
                set ? b.getDouble("altitude") : 0, set ? b.getFloat("accuracy", ACCURACY_DEFAULT) : ACCURACY_DEFAULT,
                mode == null ? MODE_DESKTOP : mode, b.getBoolean("gps_world"), b.getBoolean("gnss"),
                desktop == null ? DESKTOP_UNKNOWN : desktop);
    }

    /** The world has the GPS feature with this mode (it takes effect at AHL's next start if it differs from gpsWorld). */
    boolean gpsFeature() {
        return mode.equals(MODE_GPS) || mode.equals(MODE_DESKTOP) && gnss;
    }
}

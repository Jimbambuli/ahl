package io.github.jimbambuli.ahl.settings;

import android.app.Application;

import com.google.android.material.color.DynamicColors;

/** Follows the desktop theme: Material You colours from the system accent, light/dark from the night mode. */
public class StarterApp extends Application {
    @Override
    public void onCreate() {
        super.onCreate();
        DynamicColors.applyToActivitiesIfAvailable(this);
    }
}

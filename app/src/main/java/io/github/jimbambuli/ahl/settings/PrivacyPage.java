package io.github.jimbambuli.ahl.settings;

import android.app.admin.DevicePolicyManager;
import android.content.Intent;
import android.net.Uri;
import android.provider.Settings;
import android.view.View;
import android.view.ViewGroup;
import android.widget.LinearLayout;

import androidx.core.widget.NestedScrollView;

/** The page Privacy: the desktop's answers the broker knows (its permission store is not readable from a sandbox), Android's pages. */
final class PrivacyPage extends Page {
    private LinearLayout desktop;

    PrivacyPage(MainActivity activity) {
        super(activity);
    }

    @Override
    int id() {
        return R.id.shown_privacy;
    }

    @Override
    CharSequence title() {
        return a.getString(R.string.page_privacy);
    }

    @Override
    View create(ViewGroup parent) {
        NestedScrollView page = Ui.page(a);
        LinearLayout column = Ui.column(page);
        Ui.heading(column, R.string.privacy_desktop);
        desktop = Ui.card(column);
        Ui.note(desktop, a.getString(R.string.loading));
        Ui.heading(column, R.string.android_pages);
        LinearLayout android = Ui.card(column);
        Ui.android(a, android, R.id.aosp_privacy, a.getString(R.string.privacy_android), a.getString(R.string.privacy_android_hint),
                new Intent(Settings.ACTION_PRIVACY_SETTINGS));
        // Settings' choice of the screen lock (None too), after its confirmation of the one set
        Ui.android(a, android, R.id.aosp_screen_lock, a.getString(R.string.screen_lock), a.getString(R.string.screen_lock_hint),
                new Intent(DevicePolicyManager.ACTION_SET_NEW_PASSWORD));
        // Settings' choice of the autofill service (DefaultCombinedPicker), its own window
        Ui.android(a, android, R.id.aosp_autofill, a.getString(R.string.autofill_app), null,
                new Intent(Settings.ACTION_REQUEST_SET_AUTOFILL_SERVICE, Uri.parse("package:" + a.getPackageName())));
        load();
        return page;
    }

    @Override
    void resumed() {
        load();
    }

    private void load() {
        MainActivity.config.execute(() -> {
            LocationState loc = a.settings.location();
            String autostart = a.settings.autostart(a.getPackageName());
            a.ui.post(() -> {
                if (a.isDestroyed() || a.page() != this) return;
                desktop.removeAllViews();
                Ui.fact(desktop, a.getString(R.string.location), a.getString(loc == null ? R.string.unknown
                        : switch (loc.desktop()) {
                            case LocationState.DESKTOP_LOCATED -> R.string.privacy_location_allowed;
                            case LocationState.DESKTOP_REFUSED -> R.string.privacy_location_refused;
                            case LocationState.DESKTOP_NONE -> R.string.privacy_location_none;
                            default -> R.string.privacy_not_asked;
                        }));
                Ui.fact(desktop, a.getString(R.string.privacy_autostart), a.getString(autostart(autostart)));
                Ui.note(desktop, a.getString(R.string.privacy_desktop_text));
            });
        });
    }

    /** The words for the broker's state of its autostart entry (AppSettingsStore.autostart). */
    static int autostart(String state) {
        if (state == null) return R.string.unknown;
        switch (state) {
            case "entry": return R.string.privacy_autostart_entry;
            case "refused": return R.string.privacy_autostart_refused;
            default: return R.string.privacy_autostart_none;
        }
    }
}

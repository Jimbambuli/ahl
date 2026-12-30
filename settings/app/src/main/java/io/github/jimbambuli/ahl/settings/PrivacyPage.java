package io.github.jimbambuli.ahl.settings;

import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Intent;
import android.os.Bundle;
import android.net.Uri;
import android.provider.Settings;
import android.view.View;
import android.view.ViewGroup;
import android.widget.LinearLayout;

import androidx.core.widget.NestedScrollView;

import com.google.android.material.button.MaterialButton;

final class PrivacyPage extends Page {
    private LinearLayout desktop, internet, lock;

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
        Ui.heading(column, R.string.internet);
        internet = Ui.card(column);
        Ui.note(internet, a.getString(R.string.loading));
        Ui.heading(column, R.string.screen_lock);
        lock = Ui.card(column);
        lock.setId(R.id.screen_lock_card);
        Ui.heading(column, R.string.android_pages);
        LinearLayout android = Ui.card(column);
        Ui.android(a, android, R.id.aosp_privacy, a.getString(R.string.privacy_android), a.getString(R.string.privacy_android_hint),
                new Intent(Settings.ACTION_PRIVACY_SETTINGS));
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
            Boolean list = a.settings.certificateList(a.getPackageName());
            Bundle key = a.settings.desktopKey(a.getPackageName());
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
                internet.removeAllViews();
                if (list == null) Ui.note(internet, a.getString(R.string.unknown));
                else ((View) Ui.toggle(internet, a.getString(R.string.certificate_list), a.getString(R.string.certificate_list_hint), list,
                        on -> MainActivity.config.execute(() -> a.settings.certificateList(a.getPackageName(), on)))
                        .getParent()).setId(R.id.certificate_list);
                showLock(key);
            });
        });
    }

    private void showLock(Bundle key) {
        lock.removeAllViews();
        String state = key == null ? null : key.getString("state");
        Ui.fact(lock, a.getString(R.string.screen_lock), a.getString(state == null ? R.string.unknown : switch (state) {
            case "desktop" -> R.string.lock_state_desktop;
            case "own" -> R.string.lock_state_own;
            case "recover" -> R.string.lock_state_recover;
            default -> R.string.lock_state_none;
        })).setId(R.id.screen_lock_state);
        Ui.note(lock, a.getString(R.string.screen_lock_hint));
        String code = key == null ? null : key.getString("code");
        if (code == null) return;
        android.widget.TextView c = Ui.fact(lock, a.getString(R.string.recovery_code), code);
        c.setId(R.id.recovery_code);
        c.setTypeface(android.graphics.Typeface.MONOSPACE);
        MaterialButton copy = new MaterialButton(a, null, com.google.android.material.R.attr.materialButtonOutlinedStyle);
        copy.setId(R.id.recovery_copy);
        copy.setText(R.string.trouble_log_copy);
        copy.setOnClickListener(v -> {
            ClipData clip = ClipData.newPlainText(a.getString(R.string.recovery_code), code);
            android.os.PersistableBundle extras = new android.os.PersistableBundle();
            extras.putBoolean(android.content.ClipDescription.EXTRA_IS_SENSITIVE, true);
            clip.getDescription().setExtras(extras);
            a.getSystemService(ClipboardManager.class).setPrimaryClip(clip);
            a.message(a.getString(R.string.trouble_log_copied));
        });
        LinearLayout.LayoutParams cl = new LinearLayout.LayoutParams(-2, -2);
        cl.setMargins(Ui.dp(a, 16), 0, Ui.dp(a, 16), Ui.dp(a, 8));
        lock.addView(copy, cl);
        Ui.note(lock, a.getString(R.string.recovery_keep));
    }

    static int autostart(String state) {
        if (state == null) return R.string.unknown;
        switch (state) {
            case "entry": return R.string.privacy_autostart_entry;
            case "refused": return R.string.privacy_autostart_refused;
            default: return R.string.privacy_autostart_none;
        }
    }
}

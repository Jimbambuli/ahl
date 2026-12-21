package io.github.jimbambuli.ahl.settings;

import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageInfo;
import android.net.Uri;
import android.provider.Settings;
import android.text.format.DateUtils;
import android.text.format.Formatter;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.RadioGroup;
import android.widget.TextView;

import androidx.core.widget.NestedScrollView;

import com.google.android.material.button.MaterialButton;
import com.google.android.material.materialswitch.MaterialSwitch;
import com.google.android.material.radiobutton.MaterialRadioButton;

/** One app's details: Android's pages of it, then what only AHL has. */
final class AppDetailPage extends Page {
    private Apps.App app;
    private LinearLayout column, own;
    private TextView state;

    AppDetailPage(MainActivity activity, Apps.App app) {
        super(activity);
        this.app = app;
    }

    @Override
    int id() {
        return R.id.shown_app;
    }

    @Override
    CharSequence title() {
        return app.label();
    }

    @Override
    View create(ViewGroup parent) {
        a.selected(app.pkg());
        NestedScrollView page = Ui.page(a);
        column = Ui.column(page);
        fill();
        return page;
    }

    @Override
    void gone() {
        if (app.pkg().equals(a.selected)) a.selected(null);
    }

    @Override
    void packagesChanged() {
        refill();
    }

    @Override
    void resumed() {
        refill();
    }

    /** Again with what the system now says (installed, enabled, last start). */
    private void refill() {
        MainActivity.work.execute(() -> {
            Apps.App found = null;
            for (Apps.App x : Apps.load(a)) if (x.pkg().equals(app.pkg())) found = x;
            Apps.App now = found;
            a.ui.post(() -> {
                if (a.isDestroyed() || a.page() != this || column == null) return;
                if (now == null) {
                    a.close(this);   // nothing to show: the app is gone
                    return;
                }
                app = now;
                column.removeAllViews();
                fill();
            });
        });
    }

    private void fill() {
        PackageInfo p = app.info();
        ApplicationInfo ai = p.applicationInfo;

        LinearLayout head = new LinearLayout(a);
        head.setGravity(Gravity.CENTER_VERTICAL);
        head.setPadding(Ui.dp(a, 8), Ui.dp(a, 4), Ui.dp(a, 8), 0);
        ImageView icon = new ImageView(a);
        icon.setImageDrawable(app.icon());
        icon.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        head.addView(icon, new LinearLayout.LayoutParams(Ui.dp(a, 56), Ui.dp(a, 56)));
        LinearLayout names = new LinearLayout(a);
        names.setOrientation(LinearLayout.VERTICAL);
        names.setPadding(Ui.dp(a, 16), 0, 0, 0);
        names.addView(Ui.text(a, app.label(), com.google.android.material.R.attr.textAppearanceTitleLarge));
        names.addView(Ui.secondary(a, app.pkg()));
        head.addView(names, new LinearLayout.LayoutParams(0, -2, 1));
        column.addView(head);

        LinearLayout buttons = new LinearLayout(a);
        buttons.setPadding(Ui.dp(a, 8), Ui.dp(a, 12), Ui.dp(a, 8), Ui.dp(a, 12));
        MaterialButton start = new MaterialButton(a);
        start.setId(R.id.app_start);
        start.setText(R.string.start);
        start.setOnClickListener(v -> start());
        buttons.addView(start);
        MaterialButton uninstall = new MaterialButton(a, null, com.google.android.material.R.attr.materialButtonOutlinedStyle);
        uninstall.setId(R.id.uninstall);
        uninstall.setText(R.string.uninstall);
        uninstall.setOnClickListener(v -> a.openSystemPage(new Intent(Intent.ACTION_DELETE, Uri.parse("package:" + app.pkg()))));
        LinearLayout.LayoutParams gap = new LinearLayout.LayoutParams(-2, -2);
        gap.setMarginStart(Ui.dp(a, 8));
        buttons.addView(uninstall, gap);
        column.addView(buttons);

        LinearLayout facts = Ui.card(column);
        Ui.fact(facts, a.getString(R.string.version), p.versionName + " (" + p.getLongVersionCode() + ")");
        Ui.fact(facts, a.getString(R.string.target_sdk), String.valueOf(ai.targetSdkVersion));
        Ui.fact(facts, a.getString(R.string.architecture), Apps.architecture(a, ai));
        Ui.fact(facts, a.getString(R.string.installed), date(p.lastUpdateTime));
        boolean usage = Apps.usageAccess(a);
        Ui.fact(facts, a.getString(R.string.last_started), !usage ? a.getString(R.string.unknown)
                : app.lastStarted() > 0 ? date(app.lastStarted()) : a.getString(R.string.never));
        String status = a.getString(ai.enabled ? R.string.status_enabled : R.string.status_disabled);
        if ((ai.flags & ApplicationInfo.FLAG_STOPPED) != 0) status += ", " + a.getString(R.string.status_stopped);
        state = Ui.fact(facts, a.getString(R.string.status), status);
        if (!usage) {
            Intent settingsPage = new Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS, Uri.parse("package:" + a.getPackageName()));
            Ui.android(a, facts, 0, a.getString(R.string.usage_access), null, settingsPage);
        }

        // Android's own pages, not copies of them
        Ui.heading(column, R.string.android_pages);
        LinearLayout android = Ui.card(column);
        Ui.android(a, android, R.id.app_info, a.getString(R.string.app_info), null,
                new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:" + app.pkg())));
        Intent perms = new Intent("android.settings.APP_PERMISSIONS_SETTINGS").putExtra(Intent.EXTRA_PACKAGE_NAME, app.pkg());
        if (Ui.android(a, android, R.id.change_permissions, a.getString(R.string.permissions), null, perms) == null) {
            // without PermissionController's page: the app's page of the system's settings, which leads there
            Ui.android(a, android, R.id.change_permissions, a.getString(R.string.permissions), null,
                    new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:" + app.pkg())));
        }
        Ui.android(a, android, R.id.notifications, a.getString(R.string.notifications), null,
                new Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, app.pkg()));
        if (requests(p, "android.permission.REQUEST_INSTALL_PACKAGES") && !app.pkg().equals(a.getPackageName())) {
            Ui.android(a, android, R.id.install_other_apps, a.getString(R.string.install_other_apps), null,
                    new Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + app.pkg())));
        }

        // the language: Android's own choice per app, for an app that offers languages (the system's language is the desktop's: the page Display)
        if (Apps.languagePicker(a, ai)) {
            Ui.android(a, android, R.id.app_locale, a.getString(R.string.app_language), a.getString(R.string.app_language_hint),
                    new Intent(Settings.ACTION_APP_LOCALE_SETTINGS, Uri.parse("package:" + app.pkg())));
        }

        Ui.heading(column, R.string.app_storage);
        LinearLayout storage = Ui.card(column);
        Ui.note(storage, a.getString(R.string.loading));
        MainActivity.work.execute(() -> {
            android.app.usage.StorageStats st = Apps.usageAccess(a) ? Apps.storage(a, app.pkg()) : null;
            a.ui.post(() -> {
                if (a.isDestroyed() || column == null) return;
                storage.removeAllViews();
                if (st == null) {
                    Ui.note(storage, a.getString(R.string.storage_no_access));
                    return;
                }
                Ui.fact(storage, a.getString(R.string.app_storage), StoragePage.values(a, st.getAppBytes(), st.getDataBytes(),
                        st.getCacheBytes())).setId(R.id.app_storage_values);
                Ui.row(storage, a.getString(R.string.app_clear_cache), Formatter.formatShortFileSize(a,
                        st.getCacheBytes()), null, v -> {
                    a.message(a.getString(R.string.storage_clearing));
                    MainActivity.work.execute(() -> {
                        boolean done = StoragePage.clearCache(a, app.pkg());
                        a.ui.post(() -> {
                            if (a.isDestroyed()) return;
                            a.message(a.getString(done ? R.string.app_cache_cleared : R.string.app_cache_none));
                            refill();
                        });
                    });
                }).setId(R.id.clear_cache);
            });
        });

        // what the system keeps for this app besides Android; nothing of it is shown where it does not exist
        own = new LinearLayout(a);
        own.setOrientation(LinearLayout.VERTICAL);
        column.addView(own);
        MainActivity.config.execute(() -> {
            AppSettings s = a.settings.get(app.pkg());
            if (s == null) return;
            a.ui.post(() -> {
                if (a.isDestroyed() || own == null) return;
                if (s.preparing()) state.setText(R.string.preparing);
                own.removeAllViews();
                settings(s);
            });
        });
    }

    private void settings(AppSettings s) {
        Ui.heading(own, R.string.app_window);
        LinearLayout window = Ui.card(own);
        if (s.menuEntry() != null) {
            MaterialSwitch entry = Ui.toggle(window, a.getString(R.string.menu_entry), a.getString(R.string.menu_entry_hint),
                    s.menuEntry(), null);
            entry.setOnCheckedChangeListener((x, on) -> {
                entry.setEnabled(false);
                a.message(a.getString(R.string.menu_updating));
                MainActivity.config.execute(() -> {
                    Boolean now = a.settings.menu(app.pkg(), on);
                    a.ui.post(() -> {
                        if (now == null) a.message(a.getString(R.string.menu_failed, app.label()));
                        refill();
                    });
                });
            });
        }
        String[] barValues = new String[AppSettings.BARS.length + 1];
        barValues[0] = "";      // none of its own: the one of all apps (the page Display)
        System.arraycopy(AppSettings.BARS, 0, barValues, 1, AppSettings.BARS.length);
        String[] barLabels = new String[barValues.length];
        barLabels[0] = a.getString(R.string.bar_default);
        for (int i = 1; i < barValues.length; i++) barLabels[i] = a.getString(AppSettings.BAR_LABELS[i - 1]);
        radio(window, a.getString(R.string.window_bar), barLabels, barValues, s.bar() == null ? "" : s.bar(),
                v -> save("bar", v.isEmpty() ? null : v));
        // the window's mode: a window of the desktop (any size), or a phone's or a tablet's screen (a fixed size, as ChromeOS)
        String[] modeValues = new String[AppSettings.WINDOWS.length + 1];
        modeValues[0] = "";
        System.arraycopy(AppSettings.WINDOWS, 0, modeValues, 1, AppSettings.WINDOWS.length);
        String[] modeLabels = new String[modeValues.length];
        modeLabels[0] = a.getString(R.string.window_desktop);
        for (int i = 1; i < modeValues.length; i++) modeLabels[i] = a.getString(AppSettings.WINDOW_LABELS[i - 1]);
        radio(window, a.getString(R.string.window_mode), modeLabels, modeValues, s.window() == null ? "" : s.window(),
                v -> save("window", v.isEmpty() ? null : v));
        // fullscreen at the start is part of what is remembered: without remembering it has no effect (and is forgotten)
        MaterialSwitch full = Ui.toggle(window, a.getString(R.string.window_fullscreen), a.getString(R.string.window_fullscreen_hint),
                s.remember() && s.fullscreen(), on -> save("fullscreen", on ? "1" : null));
        if (!s.remember()) {
            View row = (View) full.getParent();
            row.setEnabled(false);
            row.setClickable(false);
            row.setAlpha(0.5f);
            full.setEnabled(false);
        }
        Ui.toggle(window, a.getString(R.string.window_remember), a.getString(R.string.window_remember_hint), s.remember(), on -> {
            save("remember", on ? null : "off");
            refill();
        });
        Ui.toggle(window, a.getString(R.string.window_place), a.getString(R.string.window_place_hint), s.place(),
                on -> save("place", on ? null : "off"));

        Ui.heading(own, R.string.app_gestures);
        LinearLayout input = Ui.card(own);
        Ui.toggle(input, a.getString(R.string.mouse_as_touch), null, s.mouseAsTouch(), on -> save("mouse", on ? "1" : null));
        Ui.toggle(input, a.getString(R.string.mouse_gestures), a.getString(R.string.mouse_gestures_hint), s.gestures(),
                on -> save("gestures", on ? null : "0"));

        // the debug app of ActivityManager, as the developer options' «Select debug app»: one app at a time
        Ui.heading(own, R.string.debug);
        LinearLayout debugCard = Ui.card(own);
        String debugApp = Apps.debugApp(a);
        MaterialSwitch debug = Ui.toggle(debugCard, a.getString(R.string.debug_app), a.getString(R.string.debug_hint),
                app.pkg().equals(debugApp), null);
        ((View) debug.getParent()).setId(R.id.debug_app);
        debug.setOnCheckedChangeListener((x, on) -> {
            debug.setEnabled(false);
            MainActivity.work.execute(() -> {
                boolean done = Apps.debugApp(on ? app.pkg() : null);
                a.ui.post(() -> {
                    if (!done) a.message(a.getString(R.string.debug_app_failed, app.label()));
                    refill();
                });
            });
        });
    }

    private static boolean requests(PackageInfo p, String permission) {
        return p.requestedPermissions != null && java.util.Arrays.asList(p.requestedPermissions).contains(permission);
    }

    private void start() {
        Intent launch = a.getPackageManager().getLaunchIntentForPackage(app.pkg());
        if (launch == null) {
            a.message(a.getString(R.string.cannot_start, app.label()));
            return;
        }
        a.startActivity(launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
    }

    private void save(String key, String value) {
        MainActivity.config.execute(() -> a.settings.put(app.pkg(), key, value));
    }

    /** A choice in a card: its title, then one radio button per value. */
    static void radio(LinearLayout card, CharSequence title, String[] labels, String[] values, String current,
            java.util.function.Consumer<String> chosen) {
        android.content.Context c = card.getContext();
        LinearLayout box = new LinearLayout(c);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setPadding(Ui.dp(c, 16), Ui.dp(c, 12), Ui.dp(c, 16), Ui.dp(c, 8));
        if (card.getChildCount() > 0) {
            com.google.android.material.divider.MaterialDivider d = new com.google.android.material.divider.MaterialDivider(c);
            d.setDividerInsetStart(Ui.dp(c, 16));
            d.setDividerInsetEnd(Ui.dp(c, 16));
            card.addView(d, new LinearLayout.LayoutParams(-1, -2));
        }
        box.addView(Ui.text(c, title, com.google.android.material.R.attr.textAppearanceBodyLarge));
        RadioGroup g = new RadioGroup(c);
        for (int i = 0; i < labels.length; i++) {
            MaterialRadioButton b = new MaterialRadioButton(c);
            b.setId(View.generateViewId());
            b.setText(labels[i]);
            g.addView(b);
            if (values[i].equals(current)) g.check(b.getId());
            String v = values[i];
            b.setOnCheckedChangeListener((x, on) -> {
                if (on) chosen.accept(v);
            });
        }
        box.addView(g);
        card.addView(box, new LinearLayout.LayoutParams(-1, -2));
    }

    private String date(long millis) {
        return DateUtils.formatDateTime(a, millis,
                DateUtils.FORMAT_SHOW_DATE | DateUtils.FORMAT_SHOW_YEAR | DateUtils.FORMAT_SHOW_TIME);
    }
}

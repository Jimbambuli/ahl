package io.github.jimbambuli.ahl.settings;

import android.content.Intent;
import android.content.res.Configuration;
import android.os.Bundle;
import android.provider.Settings;
import android.text.format.DateFormat;
import android.view.View;
import android.view.ViewGroup;
import android.widget.LinearLayout;

import androidx.core.widget.NestedScrollView;

final class DisplayPage extends Page {
    private LinearLayout bar;

    DisplayPage(MainActivity activity) {
        super(activity);
    }

    private String word(boolean dark) {
        return a.getString(dark ? R.string.display_theme_dark : R.string.display_theme_light);
    }

    @Override
    int id() {
        return R.id.shown_display;
    }

    @Override
    CharSequence title() {
        return a.getString(R.string.page_display);
    }

    @Override
    View create(ViewGroup parent) {
        NestedScrollView page = Ui.page(a);
        LinearLayout column = Ui.column(page);
        Ui.heading(column, R.string.android_pages);
        LinearLayout android = Ui.card(column);
        Ui.note(column, a.getString(R.string.display_dark_theme_hint));
        // the dark theme and display size follow the desktop until the user sets them in Android's pages
        MainActivity.config.execute(() -> {
            Bundle d = a.settings.desktopDisplay(a.getPackageName());
            a.ui.post(() -> {
                if (a.isDestroyed() || a.page() != this) return;
                boolean dark = (a.getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES;
                int dpi = a.getResources().getConfiguration().densityDpi;
                String deskDark = d == null ? "" : d.getString("dark", ""), deskScale = d == null ? "" : d.getString("scale", ""),
                        deskDensity = d == null ? "" : d.getString("density", "");
                String theme = word(dark), densityLine = a.getString(R.string.display_density_plain, dpi);
                if (!deskDark.isEmpty()) {
                    boolean same = dark == deskDark.equals("1");
                    theme = same ? a.getString(R.string.display_theme_desktop, theme) : a.getString(R.string.display_theme_own, theme, word(deskDark.equals("1")));
                }
                if (!deskScale.isEmpty()) {
                    int scale = Integer.parseInt(deskScale), deskDpi = deskDensity.isEmpty() ? Math.round(160f * scale / 120f) : Integer.parseInt(deskDensity);
                    densityLine = deskDpi == dpi ? a.getString(R.string.display_density_desktop, dpi, String.format(java.util.Locale.getDefault(), "%.2f", scale / 120f))
                            : a.getString(R.string.display_density_own, dpi, deskDpi);
                }
                Ui.android(a, android, R.id.aosp_dark_theme, a.getString(R.string.display_dark_theme), theme, new Intent("android.settings.DARK_THEME_SETTINGS"));
                Ui.android(a, android, R.id.aosp_text_size, a.getString(R.string.display_text_size), densityLine, new Intent("android.settings.TEXT_READING_SETTINGS"));
                Ui.android(a, android, R.id.aosp_display, a.getString(R.string.display_display), null, new Intent(Settings.ACTION_DISPLAY_SETTINGS));
            });
        });
        // language and region are the desktop's (the broker sets them from LANG/LC_*)
        Ui.heading(column, R.string.display_language_title);
        LinearLayout language = Ui.card(column);
        java.util.Locale l = java.util.Locale.getDefault();
        String week = new java.text.DateFormatSymbols(l).getWeekdays()[java.util.Calendar.getInstance(l).getFirstDayOfWeek()];
        Ui.row(language, a.getString(R.string.display_language), a.getString(R.string.display_language_value,
                l.getDisplayLanguage(l), l.getDisplayCountry(l)) + "\n"
                + a.getString(DateFormat.is24HourFormat(a) ? R.string.display_clock24 : R.string.display_clock12) + " · "
                + a.getString(R.string.display_week_start, week), null, null).setId(R.id.language_region);
        Ui.note(language, a.getString(R.string.display_language_hint));
        Ui.heading(column, R.string.window_bar);
        bar = Ui.card(column);
        Ui.note(bar, a.getString(R.string.loading));
        MainActivity.config.execute(() -> {
            AppSettings own = a.settings.get(a.getPackageName());
            a.ui.post(() -> {
                if (a.isDestroyed() || a.page() != this) return;
                bar.removeAllViews();
                if (own == null) {
                    Ui.note(bar, a.getString(R.string.not_here));
                    return;
                }
                String[] labels = new String[AppSettings.BARS.length];
                for (int i = 0; i < labels.length; i++) labels[i] = a.getString(AppSettings.BAR_LABELS[i]);
                AppDetailPage.radio(bar, a.getString(R.string.bar_all_apps), labels, AppSettings.BARS,
                        own.bar() == null ? "system" : own.bar(),  // none chosen: the desktop's default
                        v -> MainActivity.config.execute(() -> a.settings.put(a.getPackageName(), "bar", v)));
                Ui.note(bar, a.getString(R.string.bar_all));
            });
        });
        return page;
    }
}

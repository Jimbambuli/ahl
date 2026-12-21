package io.github.jimbambuli.ahl.settings;

import android.content.Intent;
import android.provider.Settings;
import android.text.format.DateFormat;
import android.view.View;
import android.view.ViewGroup;
import android.widget.LinearLayout;

import androidx.core.widget.NestedScrollView;

/** The page Display: Android's own pages (dark theme, text and display size, display), the desktop's language and region, the
 *  window bar of all apps. */
final class DisplayPage extends Page {
    private LinearLayout bar;

    DisplayPage(MainActivity activity) {
        super(activity);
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
        Ui.android(a, android, R.id.aosp_dark_theme, a.getString(R.string.display_dark_theme), a.getString(R.string.display_dark_theme_hint),
                new Intent("android.settings.DARK_THEME_SETTINGS"));
        Ui.android(a, android, R.id.aosp_text_size, a.getString(R.string.display_text_size), null,
                new Intent("android.settings.TEXT_READING_SETTINGS"));
        Ui.android(a, android, R.id.aosp_display, a.getString(R.string.display_display), null,
                new Intent(Settings.ACTION_DISPLAY_SETTINGS));
        // language and region are the desktop's (the broker sets them from its LANG and LC_* at the start): nothing to choose here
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
                // the window bar of all apps (the starter's own; an app's own choice in its details comes first)
                String[] labels = new String[AppSettings.BARS.length];
                for (int i = 0; i < labels.length; i++) labels[i] = a.getString(AppSettings.BAR_LABELS[i]);
                AppDetailPage.radio(bar, a.getString(R.string.bar_all_apps), labels, AppSettings.BARS,
                        own.bar() == null ? "system" : own.bar(),     // none chosen: the runtime's default, the desktop's
                        v -> MainActivity.config.execute(() -> a.settings.put(a.getPackageName(), "bar", v)));
                Ui.note(bar, a.getString(R.string.bar_all));
            });
        });
        return page;
    }
}

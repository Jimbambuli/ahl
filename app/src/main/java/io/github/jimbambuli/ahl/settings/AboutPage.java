package io.github.jimbambuli.ahl.settings;

import android.content.Intent;
import android.net.Uri;
import android.os.Build;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.core.widget.NestedScrollView;

/** The page About AHL: what AHL is, its versions (AHL Settings and its commit, the runtime, Digitalis, ART), the runtime's
 *  self-test, the licence and the source code, the sources of what AHL shows (the maps, the Android robot), the error
 *  report (until the page Troubleshooting of part B takes it). */
final class AboutPage extends Page {
    static final String SOURCE = "https://github.com/Jimbambuli/ahl";

    AboutPage(MainActivity activity) {
        super(activity);
    }

    @Override
    int id() {
        return R.id.shown_about;
    }

    @Override
    CharSequence title() {
        return a.getString(R.string.about);
    }

    @Override
    View create(ViewGroup parent) {
        NestedScrollView page = Ui.page(a);
        LinearLayout column = Ui.column(page);

        LinearLayout head = new LinearLayout(a);
        head.setGravity(Gravity.CENTER_VERTICAL);
        head.setPadding(Ui.dp(a, 8), Ui.dp(a, 4), Ui.dp(a, 8), Ui.dp(a, 16));
        ImageView icon = new ImageView(a);
        icon.setImageResource(R.mipmap.ic_launcher);
        icon.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        head.addView(icon, new LinearLayout.LayoutParams(Ui.dp(a, 64), Ui.dp(a, 64)));
        LinearLayout names = new LinearLayout(a);
        names.setOrientation(LinearLayout.VERTICAL);
        names.setPadding(Ui.dp(a, 16), 0, 0, 0);
        names.addView(Ui.text(a, "AHL", com.google.android.material.R.attr.textAppearanceHeadlineSmall));
        names.addView(Ui.secondary(a, a.getString(R.string.about_what)));
        head.addView(names, new LinearLayout.LayoutParams(0, -2, 1));
        column.addView(head);

        Ui.heading(column, R.string.about_versions_title);
        LinearLayout versions = Ui.card(column);
        Ui.fact(versions, a.getString(R.string.app_name), a.versionName() + " (" + a.getString(R.string.build_commit) + ")");
        Ui.fact(versions, a.getString(R.string.about_runtime), a.prop("runtime"));
        String digitalis = a.prop("digitalis"), bt = a.prop("binary_translation");
        Ui.fact(versions, "Digitalis", bt.equals(a.getString(R.string.unknown)) ? digitalis : digitalis + " (binary_translation " + bt + ")");
        Ui.fact(versions, "ART", Build.ID + " (art " + a.prop("art") + ")");

        Ui.heading(column, R.string.self_test);
        LinearLayout test = Ui.card(column);
        TextView values = Ui.note(test, a.getString(R.string.loading));
        values.setTypeface(android.graphics.Typeface.MONOSPACE);
        values.setTextIsSelectable(true);
        MainActivity.work.execute(() -> {
            String t = a.selfTest();
            int nl = t.indexOf('\n');
            String shown = nl < 0 ? t : t.substring(nl + 1);   // without its title, which is the heading
            a.ui.post(() -> values.setText(shown));
        });

        Ui.heading(column, R.string.about_licence);
        LinearLayout licence = Ui.card(column);
        Ui.note(licence, a.getString(R.string.about_licence_text));
        Ui.row(licence, a.getString(R.string.about_source), SOURCE, null, v ->
                a.openSystemPage(new Intent(Intent.ACTION_VIEW, Uri.parse(SOURCE))));

        Ui.heading(column, R.string.about_credits);
        LinearLayout credits = Ui.card(column);
        Ui.fact(credits, a.getString(R.string.about_natural_earth), a.getString(R.string.about_natural_earth_text));
        Ui.row(credits, a.getString(R.string.about_osm), a.getString(R.string.about_osm_text), null, v ->
                a.openSystemPage(new Intent(Intent.ACTION_VIEW, Uri.parse(MapTiles.COPYRIGHT))));
        Ui.fact(credits, a.getString(R.string.about_robot), a.getString(R.string.about_robot_text));
        Ui.note(credits, a.getString(R.string.about_trademark));

        Ui.heading(column, R.string.report);
        Ui.next(Ui.card(column), R.id.report_create, a.getString(R.string.report_create), a.getString(R.string.report_text),
                v -> a.createReport());
        return page;
    }
}

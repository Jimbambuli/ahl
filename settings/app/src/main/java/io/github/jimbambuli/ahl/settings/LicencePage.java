package io.github.jimbambuli.ahl.settings;

import android.content.Intent;
import android.view.View;
import android.view.ViewGroup;
import android.widget.LinearLayout;

import androidx.core.widget.NestedScrollView;

/** The page License and sources, from About AHL. */
final class LicencePage extends Page {
    static final String SOURCE = "https://github.com/Jimbambuli/ahl";

    LicencePage(MainActivity activity) {
        super(activity);
    }

    @Override
    int id() {
        return R.id.shown_licence;
    }

    @Override
    CharSequence title() {
        return a.getString(R.string.about_licence_sources);
    }

    @Override
    View create(ViewGroup parent) {
        NestedScrollView page = Ui.page(a);
        LinearLayout column = Ui.column(page);
        Ui.heading(column, R.string.about_licence);
        LinearLayout licence = Ui.card(column);
        Ui.note(licence, a.getString(R.string.about_licence_text));
        Ui.row(licence, a.getString(R.string.about_source), SOURCE, null, v -> a.browse(SOURCE));

        // Android's page of all licence texts in the world (/system/etc and /product/etc NOTICE.xml.gz)
        Ui.android(a, licence, R.id.aosp_licences, a.getString(R.string.about_licences), null, new Intent("android.settings.LICENSE"));

        Ui.heading(column, R.string.about_credits);
        LinearLayout credits = Ui.card(column);
        Ui.fact(credits, a.getString(R.string.about_natural_earth), a.getString(R.string.about_natural_earth_text));
        Ui.row(credits, a.getString(R.string.about_osm), a.getString(R.string.about_osm_text), null, v -> a.browse(MapTiles.COPYRIGHT));
        Ui.note(credits, a.getString(R.string.about_trademark));

        return page;
    }
}

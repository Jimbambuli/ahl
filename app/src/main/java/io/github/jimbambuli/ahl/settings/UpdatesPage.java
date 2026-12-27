package io.github.jimbambuli.ahl.settings;

import android.content.Intent;
import android.view.View;
import android.view.ViewGroup;
import android.widget.LinearLayout;

import androidx.core.widget.NestedScrollView;

final class UpdatesPage extends Page {
    static final String FLATPAK_ID = "io.github.Jimbambuli.AHL";
    private LinearLayout apps, microg;
    private View microgHeading;

    UpdatesPage(MainActivity activity) {
        super(activity);
    }

    @Override
    int id() {
        return R.id.shown_updates;
    }

    @Override
    CharSequence title() {
        return a.getString(R.string.page_updates);
    }

    @Override
    View create(ViewGroup parent) {
        NestedScrollView page = Ui.page(a);
        LinearLayout column = Ui.column(page);
        Ui.heading(column, R.string.updates_installed);
        LinearLayout installed = Ui.card(column);
        Ui.fact(installed, a.getString(R.string.app_name), a.versionName() + " (" + a.getString(R.string.build_commit) + ")")
                .setId(R.id.update_ahl);
        Ui.fact(installed, a.getString(R.string.about_runtime), a.prop("runtime")).setId(R.id.update_runtime);

        Ui.heading(column, R.string.updates_ahl);
        LinearLayout how = Ui.card(column);
        Ui.note(how, a.getString(R.string.updates_ahl_text));
        Ui.fact(how, a.getString(R.string.updates_flatpak), "flatpak update " + FLATPAK_ID).setId(R.id.update_command);
        Ui.fact(how, a.getString(R.string.updates_releases), a.getString(R.string.updates_releases_none));
        Ui.note(how, a.getString(R.string.updates_restart));

        microgHeading = Ui.heading(column, R.string.google_microg);
        microg = Ui.card(column);
        Ui.heading(column, R.string.updates_apps);
        apps = Ui.card(column);
        fill();
        return page;
    }

    @Override
    void resumed() {
        fill();
    }

    @Override
    void packagesChanged() {
        fill();
    }

    private void fill() {
        MainActivity.work.execute(() -> {
            boolean aurora = Apps.installed(a, Setup.AURORA);
            a.ui.post(() -> {
                if (a.isDestroyed() || a.page() != this) return;
                microg.removeAllViews();
                GooglePage.updateRows(a, microg);
                microg.setVisibility(microg.getChildCount() == 0 ? View.GONE : View.VISIBLE);
                microgHeading.setVisibility(microg.getVisibility());
                apps.removeAllViews();
                if (aurora) {
                    Ui.next(apps, R.id.update_aurora, a.getString(R.string.updates_aurora), a.getString(R.string.updates_aurora_text), v -> {
                        Intent launch = a.getPackageManager().getLaunchIntentForPackage(Setup.AURORA);
                        if (launch != null) a.startActivity(launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
                    });
                } else {
                    Ui.next(apps, R.id.update_aurora, a.getString(R.string.get_apps), a.getString(R.string.updates_no_aurora),
                            v -> a.confirmSetup(R.string.setup_aurora_q, R.string.setup_aurora_text, "Aurora Store", false));
                }
                Ui.note(apps, a.getString(R.string.updates_apps_text));
            });
        });
    }
}

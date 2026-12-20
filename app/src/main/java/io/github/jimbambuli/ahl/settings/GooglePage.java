package io.github.jimbambuli.ahl.settings;

import android.content.Intent;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.view.View;
import android.view.ViewGroup;
import android.widget.LinearLayout;

import androidx.core.widget.NestedScrollView;

/** The page Google services: microG (GmsCore and its Companion, the Play Store's stand-in), whether and in which version
 *  it is there, its setup (Setup: from the microG repository, checked), and its own pages: its settings with the self-check,
 *  the cloud messaging (push), the sign-in with a Google account (Android's «Add account» for microG's account type). */
final class GooglePage extends Page {
    GooglePage(MainActivity activity) {
        super(activity);
    }

    @Override
    int id() {
        return R.id.shown_google;
    }

    @Override
    CharSequence title() {
        return a.getString(R.string.page_google);
    }

    @Override
    View create(ViewGroup parent) {
        NestedScrollView page = Ui.page(a);
        LinearLayout column = Ui.column(page);
        LinearLayout state = Ui.card(column);
        Ui.note(state, a.getString(R.string.google_text));
        PackageInfo gms = info(Setup.GMS), vending = info(Setup.VENDING);
        Ui.fact(state, a.getString(R.string.google_gmscore), version(gms));
        Ui.fact(state, a.getString(R.string.google_companion), version(vending));
        if (gms == null || vending == null) {
            Ui.next(state, R.id.microg_setup, a.getString(R.string.setup_microg), null, v ->
                    a.confirmSetup(R.string.setup_microg_q, R.string.setup_microg_text, "microG", true));
        }
        if (gms != null) {
            Ui.heading(column, R.string.google_microg);
            LinearLayout microg = Ui.card(column);
            Ui.android(a, microg, R.id.microg_settings, a.getString(R.string.google_settings), a.getString(R.string.google_settings_hint),
                    new Intent(Intent.ACTION_APPLICATION_PREFERENCES).setPackage(Setup.GMS));
            Ui.android(a, microg, R.id.microg_push, a.getString(R.string.google_push), a.getString(R.string.google_push_hint),
                    new Intent("org.microg.gms.settings.GCM_SETTINGS").setPackage(Setup.GMS));
            Ui.android(a, microg, R.id.aosp_accounts, a.getString(R.string.google_sign_in), a.getString(R.string.google_sign_in_hint),
                    new Intent(android.provider.Settings.ACTION_ADD_ACCOUNT)
                            .putExtra(android.provider.Settings.EXTRA_ACCOUNT_TYPES, new String[]{"com.google"}));
        }
        return page;
    }

    @Override
    void packagesChanged() {
        a.ui.post(() -> {
            if (a.page() == this) a.reshow();
        });
    }

    private PackageInfo info(String pkg) {
        try {
            return a.getPackageManager().getPackageInfo(pkg, 0);
        } catch (PackageManager.NameNotFoundException e) {
            return null;
        }
    }

    private String version(PackageInfo p) {
        return p == null ? a.getString(R.string.google_not_installed) : p.versionName + " (" + p.getLongVersionCode() + ")";
    }
}

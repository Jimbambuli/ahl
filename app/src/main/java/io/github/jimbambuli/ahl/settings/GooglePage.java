package io.github.jimbambuli.ahl.settings;

import android.content.Intent;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.view.View;
import android.view.ViewGroup;
import android.widget.LinearLayout;

import java.util.List;

import androidx.core.widget.NestedScrollView;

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
        updateRows(a, state);
        if (gms != null || vending != null) {
            ((View) Ui.toggle(state, a.getString(R.string.google_daily), a.getString(R.string.google_daily_text), Installs.dailyOn(), Installs::setDaily)
                    .getParent()).setId(R.id.microg_daily);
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

    /** The rows to check for and install newer microG versions, none while microG is not installed; asks the repository only on the tap. */
    static void updateRows(MainActivity a, LinearLayout card) {
        if (!Apps.installed(a, Setup.GMS) && !Apps.installed(a, Setup.VENDING)) return;
        List<Setup.Update> pending = Installs.pendingMicrogUpdates();
        if (!pending.isEmpty()) {
            StringBuilder lines = new StringBuilder();
            for (Setup.Update u : pending) {
                if (lines.length() > 0) lines.append('\n');
                String old = installedVersion(a, u.pkg());
                String now = u.release().version().isEmpty() ? String.valueOf(u.release().code())
                        : u.release().version() + " (" + u.release().code() + ")";
                lines.append(a.getString(R.string.google_update_line, a.getString(Setup.GMS.equals(u.pkg()) ? R.string.google_gmscore
                        : R.string.google_companion), old, now));
            }
            Ui.next(card, R.id.microg_update, a.getString(R.string.google_update), lines.toString(), v -> a.confirmMicrogUpdate());
        } else {
            Ui.next(card, R.id.microg_check, a.getString(R.string.google_check), a.getString(Installs.microgUpdates == null
                    ? R.string.google_check_hint : R.string.google_up_to_date), v -> Installs.checkMicrog(false));
        }
    }

    private static String installedVersion(MainActivity a, String pkg) {
        try {
            PackageInfo p = a.getPackageManager().getPackageInfo(pkg, 0);
            return p.versionName + " (" + p.getLongVersionCode() + ")";
        } catch (PackageManager.NameNotFoundException e) {
            return "";
        }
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

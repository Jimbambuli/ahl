package io.github.jimbambuli.ahl.settings;

import android.os.Bundle;
import android.text.TextUtils;
import android.widget.TextView;

import com.google.android.material.dialog.MaterialAlertDialogBuilder;

/** «Quit AHL» at the end of the list, with why AHL runs now below it; other running apps are named first. The broker knows both. */
final class Quit {
    private final MainActivity a;
    final TextView why;
    private boolean asked;  // from the click on, until the user cancels

    Quit(MainActivity activity) {
        a = activity;
        why = Ui.secondary(a, "");
        why.setId(R.id.quit_why);
        why.setMaxLines(3);
        why.setEllipsize(TextUtils.TruncateAt.END);
        why.setVisibility(TextView.GONE);
    }

    void load() {
        MainActivity.config.execute(() -> {
            Bundle b = a.settings.life(a.getPackageName());
            a.ui.post(() -> {
                if (b != null && !a.isDestroyed()) show(b);
            });
        });
    }

    private void show(Bundle b) {
        if (asked) return;
        String now = b.getString("why", "");
        why.setText(now);
        why.setVisibility(now.isEmpty() ? TextView.GONE : TextView.VISIBLE);
        a.running(now);
    }

    void ask() {
        if (asked) return;
        asked = true;
        MainActivity.config.execute(() -> {
            Bundle b = a.settings.life(a.getPackageName());
            a.ui.post(() -> {
                if (a.isDestroyed()) return;
                String apps = b == null ? "" : b.getString("apps", "");
                if (apps.isEmpty()) {
                    quit();
                    return;
                }
                new MaterialAlertDialogBuilder(a).setTitle(R.string.quit_q).setMessage(a.getString(R.string.quit_confirm, apps))
                        .setNegativeButton(android.R.string.cancel, (d, w) -> asked = false)
                        .setOnCancelListener(d -> asked = false)
                        .setPositiveButton(R.string.quit, (d, w) -> quit())
                        .show();
            });
        });
    }

    private void quit() {
        why.setText(R.string.quit_now);
        why.setVisibility(TextView.VISIBLE);
        MainActivity.config.execute(() -> {
            if (a.settings.quit(a.getPackageName())) return;
            a.ui.post(() -> {
                asked = false;
                a.message(a.getString(R.string.quit_failed));
                load();
            });
        });
    }
}

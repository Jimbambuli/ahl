package io.github.jimbambuli.ahl.settings;

import android.content.ClipData;
import android.content.ClipboardManager;
import android.view.View;
import android.view.ViewGroup;
import android.widget.ImageView;
import android.widget.LinearLayout;

import androidx.core.widget.NestedScrollView;

import com.google.android.material.button.MaterialButton;

/** Does this computer suit AHL? The runtime asks (`ahl check`), this shows its points in the user's language: what is not good first. */
final class CheckPage extends Page {
    private static final String[] STATES = {"missing", "limited", "good"};
    private static final int[] HEADINGS = {R.string.check_missing, R.string.check_limited, R.string.check_good};

    CheckPage(MainActivity activity) {
        super(activity);
    }

    @Override
    int id() {
        return R.id.shown_check;
    }

    @Override
    CharSequence title() {
        return a.getString(R.string.check_title);
    }

    @Override
    View create(ViewGroup parent) {
        NestedScrollView page = Ui.page(a);
        LinearLayout column = Ui.column(page);
        Ui.note(Ui.card(column), a.getString(R.string.check_running));
        PerformancePage.measure.execute(() -> {
            String[] lines = a.settings.check(a.getPackageName());
            a.ui.post(() -> {
                if (a.isDestroyed() || a.page() != this) return;
                column.removeAllViews();
                if (lines.length < 2) Ui.note(Ui.card(column), a.getString(R.string.check_none));
                else fill(column, lines);
            });
        });
        return page;
    }

    /** lines: a head, then STATE POINT CASE ARG SENTENCE (English), tabs between. */
    private void fill(LinearLayout column, String[] lines) {
        StringBuilder report = new StringBuilder(lines[0]);
        for (int s = 0; s < STATES.length; s++) {
            LinearLayout card = null;
            for (int i = 1; i < lines.length; i++) {
                String[] f = lines[i].split("\t", -1);
                if (f.length != 5 || !f[0].equals(STATES[s])) continue;
                if (card == null) {
                    Ui.heading(column, HEADINGS[s]);
                    card = Ui.card(column);
                }
                ImageView sign = new ImageView(a);
                sign.setImageResource(s == 2 ? R.drawable.ic_step_done : R.drawable.ic_step_open);
                sign.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
                Ui.row(card, text("check_" + f[1], f[1]), says(f), sign, null).setTag(f[1]);
                report.append('\n').append(f[0]).append("  ").append(f[1]).append(": ").append(f[4]);
            }
        }
        MaterialButton copy = new MaterialButton(a, null, com.google.android.material.R.attr.materialButtonOutlinedStyle);
        copy.setId(R.id.check_copy);
        copy.setText(R.string.check_copy);
        copy.setOnClickListener(v -> {
            a.getSystemService(ClipboardManager.class).setPrimaryClip(ClipData.newPlainText("AHL", report));
            a.message(a.getString(R.string.trouble_log_copied));
        });
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-2, -2);
        lp.topMargin = Ui.dp(a, 8);
        column.addView(copy, lp);
        Ui.note(column, a.getString(R.string.check_copy_text));
    }

    /** The case's own sentence; a good one without: what was found; one this version does not know: the runtime's. */
    private String says(String[] f) {
        String s = text("check_" + f[1] + "_" + f[2], null, f[3]);
        if (s != null) return s;
        if (!f[0].equals("good")) return f[4];
        return f[3].isEmpty() ? a.getString(R.string.check_fine) : f[3];
    }

    private String text(String name, String none, Object... args) {
        int id = a.getResources().getIdentifier(name, "string", a.getPackageName());
        return id == 0 ? none : a.getString(id, args);
    }
}

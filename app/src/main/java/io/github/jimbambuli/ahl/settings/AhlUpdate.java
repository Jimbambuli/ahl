package io.github.jimbambuli.ahl.settings;

import android.os.Bundle;
import android.text.format.DateUtils;
import android.text.format.Formatter;
import android.view.View;
import android.view.ViewGroup;
import android.widget.LinearLayout;

import com.google.android.material.button.MaterialButton;
import com.google.android.material.dialog.MaterialAlertDialogBuilder;
import com.google.android.material.progressindicator.LinearProgressIndicator;

import java.util.Arrays;
import java.util.List;
import java.util.Objects;

/** AHL's own updates on the page Updates: how it stands, the button for the next step, and how often AHL looks. AppImageUpdate does them outside Android (rust/update of the runtime). */
final class AhlUpdate {
    private static final List<String> OFTEN = Arrays.asList(null, "daily", "weekly", "monthly");
    private static final int[] OFTEN_TEXT = {R.string.update_never, R.string.update_daily, R.string.update_weekly, R.string.update_monthly};
    private static final long POLL_MS = 700;  // while it looks or loads
    private final MainActivity a;
    private final LinearLayout card;
    private final Runnable load = this::load;
    private List<String> drawn;
    private LinearProgressIndicator progress;
    private boolean gone;

    AhlUpdate(MainActivity activity, LinearLayout card) {
        a = activity;
        this.card = card;
    }

    static String often(MainActivity a, String choice) {
        return a.getString(OFTEN_TEXT[Math.max(0, OFTEN.indexOf(choice))]);
    }

    /** AHL Settings is opened: a new version that was found is told, with the way to it. */
    static void opened(MainActivity a) {
        MainActivity.config.execute(() -> {
            Bundle b = a.settings.updates(a.getPackageName());
            if (b == null || !b.getBoolean("possible") || !"found".equals(b.getString("state"))) return;
            a.ui.post(() -> {
                if (!a.isDestroyed() && !(a.page() instanceof UpdatesPage) && !(a.page() instanceof FirstStepsPage)) {
                    MainActivity.message(a.getString(R.string.update_found), R.string.page_updates, () -> a.open(MainActivity.Section.UPDATES, true));
                }
            });
        });
    }

    void gone() {
        gone = true;
        a.ui.removeCallbacks(load);
    }

    void load() {
        a.ui.removeCallbacks(load);
        MainActivity.config.execute(() -> {
            Bundle b = a.settings.updates(a.getPackageName());
            a.ui.post(() -> {
                if (!gone && !a.isDestroyed()) show(b == null ? new Bundle() : b);
            });
        });
    }

    private void run(String what) {
        MainActivity.config.execute(() -> a.settings.updates(a.getPackageName(), what));
        a.ui.removeCallbacks(load);
        a.ui.postDelayed(load, 200);
    }

    private void show(Bundle b) {
        String state = b.getString("state", "idle"), why = b.getString("why", "");
        boolean loading = state.equals("loading"), checking = state.equals("checking");
        if (loading || checking) a.ui.postDelayed(load, POLL_MS);
        long size = number(b, "size"), loaded = number(b, "loaded");
        String amount = size > 0 ? Formatter.formatShortFileSize(a, loaded) + " / " + Formatter.formatShortFileSize(a, size) : "";
        List<String> now = Arrays.asList(String.valueOf(b.getBoolean("possible")), state, why, b.getString("checked"), b.getString("often"), String.valueOf(size));
        if (!now.equals(drawn)) {
            drawn = now;
            card.removeAllViews();
            progress = null;
            if (b.getBoolean("possible")) rows(b, state, why, size > 0);
            else Ui.note(card, a.getString(state.equals("system") ? R.string.update_system : R.string.update_none)).setId(R.id.update_state);
        }
        if (progress != null && size > 0) {
            progress.setProgressCompat((int) (loaded * 1000 / size), false);
            progress.setContentDescription(amount);
            ((android.widget.TextView) card.findViewById(R.id.update_amount)).setText(amount);
        }
    }

    private void rows(Bundle b, String state, String why, boolean known) {
        long checked = number(b, "checked");
        String last = checked == 0 ? a.getString(R.string.update_not_yet) : a.getString(R.string.update_last, DateUtils.formatDateTime(a, checked * 1000,
                DateUtils.FORMAT_SHOW_DATE | DateUtils.FORMAT_SHOW_YEAR | DateUtils.FORMAT_SHOW_TIME));
        String title, text = last;
        int button = R.string.update_look;
        String next = "check";
        switch (state) {
            case "checking": title = a.getString(R.string.checking); break;
            case "current": title = a.getString(R.string.update_current); break;
            case "found": title = a.getString(R.string.update_found); button = R.string.update; next = "load"; break;
            case "loading": title = a.getString(R.string.update_loading); text = null; button = android.R.string.cancel; next = "cancel"; break;
            case "ready":
                title = a.getString(R.string.update_ready);
                text = a.getString(R.string.update_ready_text, name(b.getString("old", "")));
                next = null;
                break;
            case "failed":
                title = failed(why, b.getString("file", ""));
                if (!why.equals("net")) {
                    button = R.string.retry;
                    next = "load";
                }
                break;
            default: title = last; text = null;
        }
        MaterialButton go = null;
        if (next != null) {
            String what = next;
            go = next.equals("load") ? new MaterialButton(a) : new MaterialButton(a, null, com.google.android.material.R.attr.materialButtonOutlinedStyle);
            go.setId(R.id.update_go);
            go.setText(button);
            go.setEnabled(!state.equals("checking"));
            go.setOnClickListener(v -> run(what));
        }
        LinearLayout row = Ui.row(card, title, text, go, null);
        row.setId(R.id.update_state);
        row.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        if (state.equals("loading")) {
            LinearLayout texts = (LinearLayout) row.getChildAt(0);
            progress = new LinearProgressIndicator(a);
            progress.setIndeterminate(!known);
            progress.setMax(1000);
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            lp.topMargin = Ui.dp(a, 8);
            texts.addView(progress, lp);
            android.widget.TextView amount = Ui.secondary(a, "");
            amount.setId(R.id.update_amount);
            texts.addView(amount);
        }
        String often = b.getString("often");
        Ui.next(card, R.id.update_often, a.getString(R.string.update_often), often(a, often), v -> choose(often));
    }

    private String failed(String why, String file) {
        switch (why) {
            case "signature": return a.getString(R.string.update_fail_signature);
            case "older": return a.getString(R.string.update_fail_older);
            case "write": return a.getString(R.string.update_fail_write, file.substring(0, file.lastIndexOf('/') + 1));
            case "space": return a.getString(R.string.update_fail_space);
            case "gnupg": return a.getString(R.string.update_fail_gnupg);
            default: return a.getString(R.string.update_fail_net);
        }
    }

    private void choose(String often) {
        String[] names = Arrays.stream(OFTEN_TEXT).mapToObj(a::getString).toArray(String[]::new);
        new MaterialAlertDialogBuilder(a).setTitle(R.string.update_often)
                .setSingleChoiceItems(names, OFTEN.indexOf(often), (d, i) -> {
                    d.dismiss();
                    if (Objects.equals(often, OFTEN.get(i))) return;
                    MainActivity.config.execute(() -> a.settings.put(a.getPackageName(), "updates", OFTEN.get(i)));
                    load();
                })
                .setNegativeButton(android.R.string.cancel, null).show();
    }

    private static String name(String path) {
        return path.substring(path.lastIndexOf('/') + 1);
    }

    private static long number(Bundle b, String key) {
        try {
            return Long.parseLong(b.getString(key, "0"));
        } catch (NumberFormatException e) {
            return 0;
        }
    }
}

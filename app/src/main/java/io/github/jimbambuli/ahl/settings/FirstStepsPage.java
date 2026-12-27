package io.github.jimbambuli.ahl.settings;

import android.content.Intent;
import android.text.format.Formatter;
import android.view.LayoutInflater;
import android.view.View;
import android.view.ViewGroup;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

import com.google.android.material.progressindicator.LinearProgressIndicator;

import java.util.List;

/** «First steps»: where apps come from. Shown by itself only at the first start of a world without apps, later from the page About. */
final class FirstStepsPage extends Page {
    private Step aurora, microg, apk;
    private String limits;  // the limits shown, as MainActivity remembers them

    FirstStepsPage(MainActivity activity) {
        super(activity);
    }

    @Override
    int id() {
        return R.id.shown_first_steps;
    }

    @Override
    CharSequence title() {
        return a.getString(R.string.first_steps);
    }

    @Override
    boolean showsSetup() {
        return true;
    }

    @Override
    View create(ViewGroup parent) {
        View v = LayoutInflater.from(a).inflate(R.layout.page_first_steps, parent, false);
        LinearLayout rows = v.findViewById(R.id.first_rows);
        aurora = new Step(rows, Installs.AURORA_NAME, R.string.first_aurora_text, R.id.first_aurora, R.id.first_aurora_state, R.id.first_aurora_button);
        microg = new Step(rows, Installs.MICROG_NAME, R.string.first_microg_text, R.id.first_microg, R.id.first_microg_state, R.id.first_microg_button);
        apk = new Step(rows, a.getString(R.string.first_apk), R.string.first_apk_text, R.id.first_apk, R.id.first_apk_state, R.id.first_apk_button);
        apk.button(R.string.first_choose, x -> a.pickApks());
        askUpdates(rows);
        v.findViewById(R.id.first_later).setOnClickListener(x -> {
            a.close(this);
            a.message(a.getString(R.string.first_where));
        });
        v.findViewById(R.id.first_done).setOnClickListener(x -> a.close(this));
        fill();
        a.limits((known, text) -> {
            limits = known;
            if (text == null) return;
            ((TextView) v.findViewById(R.id.first_limits)).setText(text);
            v.findViewById(R.id.first_limits_card).setVisibility(View.VISIBLE);
        });
        return v;
    }

    @Override
    void resumed() {
        fill();
    }

    @Override
    void packagesChanged() {
        fill();
    }

    @Override
    void setupChanged() {
        fill();
    }

    @Override
    void gone() {
        if (limits != null) a.limitsRead(limits);
    }

    private void fill() {
        if (aurora == null) return;
        boolean store = Apps.installed(a, Setup.AURORA);
        aurora.setup(store, false);
        if (store) aurora.button(R.string.open, v -> {
            Intent launch = a.getPackageManager().getLaunchIntentForPackage(Setup.AURORA);
            if (launch != null) a.startActivity(launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        });
        boolean services = Apps.installed(a, Setup.GMS) && Apps.installed(a, Setup.VENDING);
        microg.setup(services, true);
        microg.button.setVisibility(services ? View.GONE : View.VISIBLE);
        apk.done(Apps.byUser(a, List.of(Setup.AURORA, Setup.GMS, Setup.VENDING)));
    }

    /** Whether AHL looks for its own updates; without an answer it never does. */
    private void askUpdates(LinearLayout rows) {
        MainActivity.config.execute(() -> {
            android.os.Bundle b = a.settings.updates(a.getPackageName());
            if (b == null || !b.getBoolean("possible")) return;
            a.ui.post(() -> {
                if (a.isDestroyed()) return;
                Step s = new Step(rows, a.getString(R.string.first_updates), R.string.first_updates_text, R.id.first_updates, R.id.first_updates_state, R.id.first_updates_yes);
                s.done(false);
                s.other.setVisibility(View.VISIBLE);
                s.other.setId(R.id.first_updates_no);
                s.other.setText(R.string.no);
                s.other.setContentDescription(s.name + " " + a.getString(R.string.no));
                s.other.setOnClickListener(v -> answered(s, null, true));
                s.button(R.string.yes, v -> answered(s, "weekly", true));
                if (b.getString("often") != null) answered(s, b.getString("often"), false);
            });
        });
    }

    private void answered(Step s, String often, boolean put) {
        if (put) MainActivity.config.execute(() -> a.settings.put(a.getPackageName(), "updates", often));
        s.done(true);
        s.button.setVisibility(View.GONE);
        s.other.setVisibility(View.GONE);
        s.state.setText(AhlUpdate.often(a, often));
        s.state.setVisibility(View.VISIBLE);
    }

    /** A row: a circle that becomes a check mark, what it is for, its button and, during a setup, how far it is. */
    private final class Step {
        final String name;
        final ImageView sign;
        final TextView state;
        final com.google.android.material.button.MaterialButton button, other;
        final LinearProgressIndicator progress;
        final View row;

        Step(LinearLayout rows, String name, int text, int id, int stateId, int buttonId) {
            this.name = name;
            if (rows.getChildCount() > 0) Ui.line(rows);
            row = LayoutInflater.from(a).inflate(R.layout.item_first_step, rows, false);
            row.setId(id);
            sign = row.findViewById(R.id.step_sign);
            TextView title = row.findViewById(R.id.step_title);
            title.setText(name);
            title.setAccessibilityHeading(true);
            ((TextView) row.findViewById(R.id.step_text)).setText(text);
            state = row.findViewById(R.id.step_state);
            state.setId(stateId);
            button = row.findViewById(R.id.step_button);
            button.setId(buttonId);
            other = row.findViewById(R.id.step_other);
            progress = row.findViewById(R.id.step_progress);
            progress.setMax(1000);
            rows.addView(row);
        }

        void button(int text, View.OnClickListener click) {
            button.setText(text);
            button.setContentDescription(name + ": " + a.getString(text));  // three buttons of the same words for a screen reader
            button.setOnClickListener(click);
        }

        void done(boolean done) {
            sign.setImageResource(done ? R.drawable.ic_step_done : R.drawable.ic_step_open);
            row.findViewById(R.id.step_title).setStateDescription(a.getString(done ? R.string.first_state_done : R.string.first_state_open));
        }

        void setup(boolean done, boolean ofMicrog) {
            done(done);
            boolean mine = name.equals(Installs.setupName());
            String failed = done || mine ? null : Installs.setupFailed.get(name);
            button(failed != null ? R.string.retry : R.string.set_up, v -> Installs.setup(name, ofMicrog, false));
            button.setEnabled(done || Installs.setupName() == null);
            String text = failed;
            if (mine) {
                Installs.Loaded l = Installs.setupLoaded;
                boolean known = l != null && l.size() > 0;
                if (progress.getVisibility() != View.VISIBLE || progress.isIndeterminate() == known) {
                    progress.setVisibility(View.GONE);  // the indicator changes its kind only while hidden
                    progress.setIndeterminate(!known);
                    progress.setVisibility(View.VISIBLE);
                }
                if (known) progress.setProgressCompat((int) (l.bytes() * 1000 / l.size()), false);
                text = a.getString(Installs.setupInstalling ? R.string.installing : R.string.setting_up);
                if (known) text += " " + Formatter.formatShortFileSize(a, l.bytes()) + " / " + Formatter.formatShortFileSize(a, l.size());
            } else {
                progress.setVisibility(View.GONE);
            }
            // a failure is read out, the bytes are not
            state.setAccessibilityLiveRegion(failed != null ? View.ACCESSIBILITY_LIVE_REGION_POLITE : View.ACCESSIBILITY_LIVE_REGION_NONE);
            state.setTextColor(Ui.color(a, failed != null ? androidx.appcompat.R.attr.colorError
                    : com.google.android.material.R.attr.colorOnSurfaceVariant));
            state.setVisibility(text != null ? View.VISIBLE : View.GONE);
            state.setText(text);
        }
    }
}

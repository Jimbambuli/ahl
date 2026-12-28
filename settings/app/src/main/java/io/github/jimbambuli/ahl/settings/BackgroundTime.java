package io.github.jimbambuli.ahl.settings;

import android.content.Context;
import android.icu.text.MeasureFormat;
import android.icu.util.Measure;
import android.icu.util.MeasureUnit;
import android.view.Gravity;
import android.widget.LinearLayout;
import android.widget.TextView;

import com.google.android.material.slider.LabelFormatter;
import com.google.android.material.slider.Slider;

import java.util.function.Consumer;

/** How long AHL goes on without an open app: a slider whose steps grow, equally far apart; its last one is "always". */
final class BackgroundTime {
    // the broker's choices (AppConfig background)
    private static final int[] SECONDS = {0, 30, 60, 120, 300, 600, 1800, 3600, 7200, 14400, 28800};
    static final String ALWAYS = "always";

    private BackgroundTime() {
    }

    /** now: seconds or ALWAYS; changed gets each new choice. */
    static Slider add(LinearLayout card, String now, Consumer<String> changed) {
        Context c = card.getContext();
        LinearLayout box = new LinearLayout(c);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setPadding(Ui.dp(c, 16), Ui.size(c, R.dimen.row_pad), Ui.dp(c, 16), Ui.size(c, R.dimen.row_pad));

        box.addView(Ui.text(c, c.getString(R.string.background), com.google.android.material.R.attr.textAppearanceBodyLarge));
        TextView value = Ui.text(c, "", com.google.android.material.R.attr.textAppearanceHeadlineSmall);
        value.setId(R.id.background_value);
        box.addView(value);

        Slider slider = new Slider(c);
        slider.setId(R.id.background_time);
        slider.setValueFrom(0);
        slider.setValueTo(SECONDS.length);
        slider.setStepSize(1);
        slider.setLabelBehavior(LabelFormatter.LABEL_GONE);
        slider.setLabelFormatter(v -> label(c, Math.round(v)));   // (read aloud with its unit)
        slider.setTrackHeight(Ui.dp(c, 4));
        slider.setThumbWidth(Ui.dp(c, 20));
        slider.setThumbHeight(Ui.dp(c, 20));
        slider.setThumbTrackGapSize(0);
        slider.setTrackStopIndicatorSize(0);
        slider.setContentDescription(c.getString(R.string.background));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
        lp.setMarginStart(-slider.getTrackSidePadding());   // the track begins under the name
        lp.setMarginEnd(-slider.getTrackSidePadding());
        box.addView(slider, lp);
        box.setClipToPadding(false);
        box.setClipChildren(false);

        LinearLayout ends = new LinearLayout(c);
        ends.setImportantForAccessibility(LinearLayout.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS);   // (the slider says its value)
        ends.addView(Ui.secondary(c, label(c, 0)), new LinearLayout.LayoutParams(0, -2, 1));
        TextView last = Ui.secondary(c, label(c, SECONDS.length));
        last.setGravity(Gravity.END);
        ends.addView(last, new LinearLayout.LayoutParams(0, -2, 1));
        box.addView(ends);

        TextView hint = Ui.secondary(c, "");
        hint.setId(R.id.background_hint);
        hint.setPadding(0, Ui.size(c, R.dimen.row_pad), 0, 0);
        box.addView(hint);
        card.addView(box, new LinearLayout.LayoutParams(-1, -2));

        slider.addOnChangeListener((s, v, user) -> {
            int i = Math.round(v);
            value.setText(label(c, i));
            hint.setText(i == SECONDS.length ? R.string.background_hint_always : i == 0 ? R.string.background_hint_none : R.string.background_hint);
            if (user) changed.accept(i == SECONDS.length ? ALWAYS : String.valueOf(SECONDS[i]));
        });
        slider.setValue(step(now) == 0 ? 1 : 0);   // (the listener hears only a change)
        show(slider, now);
        return slider;
    }

    /** Set elsewhere: changed gets nothing. */
    static void show(Slider slider, String now) {
        slider.setValue(step(now));
    }

    private static int step(String v) {
        for (int i = 0; i < SECONDS.length; i++) if (String.valueOf(SECONDS[i]).equals(v)) return i;
        return SECONDS.length;
    }

    private static String label(Context c, int i) {
        if (i == SECONDS.length) return c.getString(R.string.background_always);
        int s = SECONDS[i];
        Measure m = s < 60 ? new Measure(s, MeasureUnit.SECOND) : s < 3600 ? new Measure(s / 60, MeasureUnit.MINUTE) : new Measure(s / 3600, MeasureUnit.HOUR);
        return MeasureFormat.getInstance(c.getResources().getConfiguration().getLocales().get(0), MeasureFormat.FormatWidth.WIDE).formatMeasures(m);
    }
}

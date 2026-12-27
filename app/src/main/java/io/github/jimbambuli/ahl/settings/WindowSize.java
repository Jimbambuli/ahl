package io.github.jimbambuli.ahl.settings;

import android.content.Context;
import android.text.InputFilter;
import android.text.InputType;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.inputmethod.EditorInfo;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.annotation.NonNull;

import com.google.android.material.materialswitch.MaterialSwitch;
import com.google.android.material.slider.LabelFormatter;
import com.google.android.material.slider.Slider;
import com.google.android.material.textfield.TextInputEditText;
import com.google.android.material.textfield.TextInputLayout;

import java.util.function.BiConsumer;

/** The size of an app's next window: sliders and fields beside the small screen, under it where the page is narrow. */
final class WindowSize extends ViewGroup {
    private static final int SETTLE_MS = 300;
    private final LinearLayout controls;
    private final WindowPreview preview;
    private final Side width, height;
    private final BiConsumer<Integer, Integer> chosen;
    private final Runnable save = this::save;
    private AppSettings.Window now;
    private int w, h;
    private double ratio;   // kept while the size changes; 0: free
    private boolean waiting, touched;

    /** chosen gets a size the user set, once it rests. */
    WindowSize(Context c, BiConsumer<Integer, Integer> chosen) {
        super(c);
        this.chosen = chosen;
        controls = new LinearLayout(c);
        controls.setOrientation(LinearLayout.VERTICAL);
        width = new Side(c, R.string.window_width, R.id.window_width, R.id.window_width_field, 0);
        height = new Side(c, R.string.window_height, R.id.window_height, R.id.window_height_field, 1);
        LinearLayout keep = new LinearLayout(c);
        keep.setGravity(Gravity.CENTER_VERTICAL);
        keep.setPadding(0, Ui.dp(c, 8), 0, 0);
        MaterialSwitch s = new MaterialSwitch(c);
        s.setOnCheckedChangeListener((x, on) -> ratio = on ? w / (double) h : 0);
        s.setContentDescription(c.getString(R.string.window_keep_ratio));
        keep.addView(s);
        TextView t = Ui.text(c, c.getString(R.string.window_keep_ratio), com.google.android.material.R.attr.textAppearanceBodyLarge);
        t.setPaddingRelative(Ui.dp(c, 12), 0, 0, 0);
        t.setOnClickListener(v -> s.toggle());
        keep.addView(t);
        controls.addView(keep);
        preview = new WindowPreview(c);
        preview.setId(R.id.window_preview);
        addView(controls);
        addView(preview);
    }

    /** What the next start is by now; while the user changes it, the user's stays. */
    void show(AppSettings.Window next) {
        now = next;
        if (waiting || touched || width.edited() || height.edited()) return;
        w = next.start()[0];
        h = next.start()[1];
        if (ratio != 0) ratio = w / (double) h;
        update();
    }

    private void update() {
        width.show(w);
        height.show(h);
        preview.show(now.screen(), w, h);
    }

    private int within(int side, long v) {
        return (int) Math.max(now.least()[side], Math.min(Math.max(now.least()[side], now.most()[side]), v));
    }

    /** The user's value of one side (0 width, 1 height); with the ratio kept the other follows, both within the limits. */
    private void set(int side, int value) {
        int v = within(side, value), other = side == 0 ? h : w;
        if (ratio != 0) {
            double k = side == 0 ? 1 / ratio : ratio;
            other = within(1 - side, Math.round(v * k));
            if (Math.abs(other - v * k) > 1) v = within(side, Math.round(other / k));
        }
        w = side == 0 ? v : other;
        h = side == 0 ? other : v;
        update();
        waiting = true;
        removeCallbacks(save);
        postDelayed(save, SETTLE_MS);
    }

    private void save() {
        removeCallbacks(save);
        if (!waiting) return;
        waiting = false;
        chosen.accept(w, h);
    }

    @Override
    protected void onDetachedFromWindow() {
        save();
        super.onDetachedFromWindow();
    }

    /** Beside each other from this width on. */
    private boolean wide(int width) {
        return width >= Ui.dp(getContext(), 560);
    }

    @Override
    protected void onMeasure(int wSpec, int hSpec) {
        int all = MeasureSpec.getSize(wSpec), gap = Ui.dp(getContext(), 24), free = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED);
        boolean wide = wide(all);
        int left = wide ? (all - gap) * 57 / 100 : all;
        controls.measure(MeasureSpec.makeMeasureSpec(left, MeasureSpec.EXACTLY), free);
        preview.measure(MeasureSpec.makeMeasureSpec(wide ? all - gap - left : all, MeasureSpec.EXACTLY), free);
        setMeasuredDimension(all, wide ? Math.max(controls.getMeasuredHeight(), preview.getMeasuredHeight())
                : controls.getMeasuredHeight() + preview.getMeasuredHeight() + gap / 2);
    }

    @Override
    protected void onLayout(boolean changed, int l, int t, int r, int b) {
        int all = r - l, cw = controls.getMeasuredWidth(), ch = controls.getMeasuredHeight(), pw = preview.getMeasuredWidth(), ph = preview.getMeasuredHeight();
        if (wide(all)) {
            controls.layout(0, 0, cw, ch);
            preview.layout(all - pw, 0, all, ph);
        } else {
            preview.layout(0, 0, pw, ph);
            controls.layout(0, b - t - ch, cw, b - t);
        }
    }

    /** One side: its name, the field, the slider. */
    private final class Side {
        final int side;
        final Slider slider;
        final TextInputEditText field;

        Side(Context c, int name, int sliderId, int fieldId, int side) {
            this.side = side;
            LinearLayout head = new LinearLayout(c);
            head.setGravity(Gravity.CENTER_VERTICAL);
            TextView label = Ui.text(c, c.getString(name), com.google.android.material.R.attr.textAppearanceBodyLarge);
            head.addView(label, new LinearLayout.LayoutParams(0, -2, 1));
            TextInputLayout box = new TextInputLayout(c, null, com.google.android.material.R.attr.textInputOutlinedDenseStyle);
            box.setHintEnabled(false);
            box.setSuffixText("px");
            field = new TextInputEditText(box.getContext());
            field.setId(fieldId);
            field.setInputType(InputType.TYPE_CLASS_NUMBER);
            field.setFilters(new InputFilter[] {new InputFilter.LengthFilter(5)});
            field.setImeOptions(EditorInfo.IME_ACTION_DONE);
            field.setSelectAllOnFocus(true);
            field.setContentDescription(c.getString(name));
            field.setOnEditorActionListener((v, action, e) -> {
                typed();
                return false;
            });
            field.setOnFocusChangeListener((v, on) -> {
                if (!on) typed();
            });
            box.addView(field);
            head.addView(box, new LinearLayout.LayoutParams(Ui.dp(c, 128), -2));
            controls.addView(head);
            slider = new Slider(c);
            slider.setId(sliderId);
            slider.setLabelBehavior(LabelFormatter.LABEL_GONE);
            slider.setTickVisible(false);
            slider.setTrackHeight(Ui.dp(c, 4));
            slider.setThumbWidth(Ui.dp(c, 20));
            slider.setThumbHeight(Ui.dp(c, 20));
            slider.setThumbTrackGapSize(0);
            slider.setTrackStopIndicatorSize(0);
            slider.setContentDescription(c.getString(name));
            slider.addOnChangeListener((x, value, user) -> {
                if (user) set(side, Math.round(value));
            });
            slider.addOnSliderTouchListener(new Slider.OnSliderTouchListener() {
                @Override
                public void onStartTrackingTouch(@NonNull Slider x) {
                    touched = true;
                }

                @Override
                public void onStopTrackingTouch(@NonNull Slider x) {
                    touched = false;
                    WindowSize.this.show(now);
                }
            });
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
            lp.setMarginStart(-slider.getTrackSidePadding());   // the track begins under the name
            lp.setMarginEnd(-slider.getTrackSidePadding());
            controls.addView(slider, lp);
            controls.setClipToPadding(false);
            controls.setClipChildren(false);
            setClipChildren(false);
        }

        /** A number typed in, on the nearest limit if it is beyond; no number: the size as it was. */
        private void typed() {
            String s = String.valueOf(field.getText()).trim();
            if (now == null) return;
            if (!s.isEmpty() && other()) {
                set(side, Integer.parseInt(s));
                return;
            }
            update();
            WindowSize.this.show(now);  // (a change meanwhile waited)
        }

        private boolean other() {
            return !String.valueOf(side == 0 ? w : h).contentEquals(String.valueOf(field.getText()).trim());
        }

        /** The user is typing a number here. */
        boolean edited() {
            return field.hasFocus() && other();
        }

        void show(int v) {
            int from = now.least()[side], to = Math.max(from + 1, now.most()[side]);
            slider.setValueFrom(from);
            slider.setValueTo(to);
            slider.setStepSize(1);
            slider.setValue(Math.max(from, Math.min(to, v)));
            slider.setEnabled(now.most()[side] > from);
            String s = String.valueOf(v);
            if (!s.contentEquals(String.valueOf(field.getText()))) field.setText(s);
        }
    }
}

package io.github.jimbambuli.ahl.settings;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.RectF;
import android.graphics.Typeface;
import android.view.Gravity;
import android.view.View;
import android.widget.LinearLayout;
import android.widget.TextView;

/** A value with its share of the most there can be as a ring around it, below it its name and a line about it. */
final class Ring extends LinearLayout {
    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final RectF arc = new RectF();
    private final TextView value, unit, about;
    private final LinearLayout middle;
    private final int track, color;
    private float share = Float.NaN;

    Ring(Context c, int name, int color, int valueId) {
        super(c);
        this.color = color;
        track = Ui.color(c, com.google.android.material.R.attr.colorSurfaceContainerHighest);
        setOrientation(VERTICAL);
        setGravity(Gravity.CENTER_HORIZONTAL);
        setPadding(0, Ui.dp(c, 8), 0, Ui.dp(c, 8));
        setWillNotDraw(false);
        paint.setStyle(Paint.Style.STROKE);
        paint.setStrokeCap(Paint.Cap.ROUND);
        paint.setStrokeWidth(Ui.dp(c, 10));
        middle = new LinearLayout(c);
        middle.setOrientation(VERTICAL);
        middle.setGravity(Gravity.CENTER);
        value = Ui.text(c, "–", com.google.android.material.R.attr.textAppearanceHeadlineSmall);
        value.setTextSize(28);
        value.setTypeface(Typeface.create(value.getTypeface(), 700, false));
        value.setIncludeFontPadding(false);
        value.setId(valueId);
        unit = Ui.secondary(c, "");
        unit.setTextSize(12);
        unit.setGravity(Gravity.CENTER);
        middle.addView(value, new LayoutParams(-2, -2));
        middle.addView(unit, new LayoutParams(-2, -2));
        int size = Ui.dp(c, 116);
        addView(middle, new LayoutParams(size, size));
        TextView n = Ui.text(c, c.getString(name), com.google.android.material.R.attr.textAppearanceTitleSmall);
        n.setTextSize(15);
        n.setGravity(Gravity.CENTER);
        n.setPadding(0, Ui.dp(c, 8), 0, 0);
        addView(n, new LayoutParams(-2, -2));
        about = Ui.secondary(c, "");
        about.setTextSize(12);
        about.setGravity(Gravity.CENTER);
        about.setPadding(Ui.dp(c, 4), Ui.dp(c, 2), Ui.dp(c, 4), 0);
        addView(about, new LayoutParams(-2, -2));
    }

    /** share: 0 to 1, NaN: no ring. */
    void set(CharSequence v, CharSequence u, CharSequence line, float share) {
        value.setText(v);
        unit.setText(u);
        about.setText(line);
        if (Float.compare(this.share, share) == 0) return;
        this.share = share;
        invalidate();
    }

    /** The machine does not tell it, and why. */
    void none(CharSequence why) {
        set("–", "", why, Float.NaN);
    }

    @Override
    protected void onDraw(Canvas c) {
        View m = middle;
        float half = paint.getStrokeWidth() / 2 + 1;
        arc.set(m.getLeft() + half, m.getTop() + half, m.getRight() - half, m.getBottom() - half);
        paint.setColor(track);
        c.drawOval(arc, paint);
        if (!(share > 0)) return;
        paint.setColor(color);
        c.drawArc(arc, -90, Math.max(1, 360 * Math.min(1, share)), false, paint);
    }
}

package io.github.jimbambuli.ahl.settings;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.LinearGradient;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.Shader;
import android.view.View;

import java.text.NumberFormat;

/** Values over time, the newest at the right, with a few lines to read them by; drawn anew only when they change. */
final class Curve extends View {
    private final Paint line = new Paint(Paint.ANTI_ALIAS_FLAG), area = new Paint(Paint.ANTI_ALIAS_FLAG), grid = new Paint(), label = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Path path = new Path(), under = new Path();
    private final int[] colors;
    private final String unit;
    private float[][] values = new float[0][];   // x (0 to 1), y (NaN: a gap), ...
    private float[] lines = {};
    private float top = 1;

    Curve(Context c, String unit, int heightDp, int... colors) {
        super(c);
        this.unit = unit;
        this.colors = colors;
        line.setStyle(Paint.Style.STROKE);
        line.setStrokeWidth(Ui.dp(c, 2));
        line.setStrokeJoin(Paint.Join.ROUND);
        line.setStrokeCap(Paint.Cap.ROUND);
        grid.setColor(Ui.color(c, com.google.android.material.R.attr.colorOutlineVariant));
        grid.setAlpha(110);
        grid.setStrokeWidth(Math.max(1, Ui.dp(c, 0.7f)));
        label.setColor(Ui.color(c, com.google.android.material.R.attr.colorOnSurfaceVariant));
        label.setTextSize(android.util.TypedValue.applyDimension(android.util.TypedValue.COMPLEX_UNIT_SP, 11, getResources().getDisplayMetrics()));
        label.setTextAlign(Paint.Align.RIGHT);
        setMinimumHeight(Ui.dp(c, heightDp));
    }

    /** One array per colour; top: the upper edge's value, lines: where to draw one with its value. */
    void set(float top, float[] lines, float[]... values) {
        this.top = Math.max(0.001f, top);
        this.lines = lines;
        this.values = values;
        describe();
        invalidate();
    }

    /** What a screen reader says of it. */
    private void describe() {
        StringBuilder b = new StringBuilder();
        for (float[] v : values) {
            float least = Float.NaN, most = Float.NaN, sum = 0;
            int n = 0;
            for (int i = 1; i < v.length; i += 2) {
                if (Float.isNaN(v[i])) continue;
                if (!(least <= v[i])) least = v[i];
                if (!(most >= v[i])) most = v[i];
                sum += v[i];
                n++;
            }
            if (n > 0) b.append(b.length() > 0 ? "; " : "").append(getContext().getString(R.string.perf_curve_says, number(least), number(sum / n), number(most) + " " + unit));
        }
        setContentDescription(b);
    }

    static String number(float v) {
        NumberFormat f = NumberFormat.getInstance();
        f.setMaximumFractionDigits(v >= 20 ? 0 : 1);
        return f.format(v);
    }

    /** A round upper edge for values up to v. */
    static float round(float v) {
        float p = (float) Math.pow(10, Math.floor(Math.log10(Math.max(v, 0.1f))));
        for (float s : new float[]{1, 1.5f, 2, 3, 4, 5, 6, 8}) if (s * p >= v) return s * p;
        return 10 * p;
    }

    @Override
    protected void onDraw(Canvas c) {
        draw(c, getWidth(), getHeight());
    }

    void draw(Canvas c, int w, int h) {
        float edge = line.getStrokeWidth(), text = label.getTextSize();
        for (float l : lines) {
            float y = h - 1 - l / top * (h - text - 2 * edge);
            c.drawLine(0, y, w, y, grid);
        }
        for (int s = 0; s < values.length; s++) {
            float[] v = values[s];
            int color = colors[s];
            line.setColor(color);
            area.setShader(new LinearGradient(0, 0, 0, h, color & 0xffffff | 0x99000000, color & 0xffffff | 0x08000000, Shader.TileMode.CLAMP));
            path.rewind();
            under.rewind();
            float from = Float.NaN, x = 0;
            for (int i = 0; i < v.length; i += 2) {
                if (Float.isNaN(v[i + 1])) {
                    close(from, x, h);
                    from = Float.NaN;
                    continue;
                }
                x = v[i] * w;
                float y = h - 1 - Math.min(1.02f, v[i + 1] / top) * (h - text - 2 * edge);
                if (Float.isNaN(from)) {
                    from = x;
                    path.moveTo(x, y);
                    path.lineTo(x + 0.1f, y);   // one alone is a dot
                    under.moveTo(x, h);
                    under.lineTo(x, y);
                } else {
                    path.lineTo(x, y);
                    under.lineTo(x, y);
                }
            }
            close(from, x, h);
            c.save();
            c.clipRect(0, 0, w, h);
            c.drawPath(under, area);
            c.drawPath(path, line);
            c.restore();
        }
        // over the curves, readable where they cross
        for (float l : lines) c.drawText(number(l) + (unit.equals("FPS") ? "" : " " + unit), w - edge, h - 1 - l / top * (h - text - 2 * edge) - edge, label);
    }

    private void close(float from, float x, int h) {
        if (Float.isNaN(from)) return;
        under.lineTo(x, h);
        under.close();
    }
}

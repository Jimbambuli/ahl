package io.github.jimbambuli.ahl.settings;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.RectF;
import android.graphics.Typeface;
import android.view.View;

import java.text.DecimalFormat;

/** The screen in small with the app's window in it, its size and aspect ratio. */
final class WindowPreview extends View {
    private static final int[][] RATIOS = {{1, 1}, {5, 4}, {4, 3}, {3, 2}, {16, 10}, {16, 9}, {2, 1}, {20, 9}, {21, 9}};
    private final Paint fill = new Paint(Paint.ANTI_ALIAS_FLAG), line = new Paint(Paint.ANTI_ALIAS_FLAG), text = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final RectF screen = new RectF(), window = new RectF();
    private int screenW = 16, screenH = 9, w = 1, h = 1;
    private String size = "", ratio = "", below = "";

    WindowPreview(Context c) {
        super(c);
        line.setStyle(Paint.Style.STROKE);
        line.setStrokeWidth(Ui.dp(c, 1.5f));
        text.setTextAlign(Paint.Align.CENTER);
    }

    void show(int[] on, int width, int height) {
        boolean other = screenW != on[0] || screenH != on[1];
        screenW = Math.max(1, on[0]);
        screenH = Math.max(1, on[1]);
        w = width;
        h = height;
        size = w + " × " + h;
        ratio = ratio(getContext(), w, h);
        below = getContext().getString(R.string.window_screen, screenW, screenH);
        setContentDescription(size + ", " + ratio + ", " + below);
        if (other) requestLayout();
        invalidate();
    }

    /** «1.64 : 1 (about 16 : 10)», upright «1 : 1.78 (9 : 16)»; a ratio far from the usual ones alone. */
    static String ratio(Context c, int w, int h) {
        double r = Math.max(w, h) / (double) Math.max(1, Math.min(w, h)), off = 1;
        int[] near = RATIOS[0];
        for (int[] x : RATIOS) {
            double d = Math.abs(r * x[1] / x[0] - 1);
            if (d >= off) continue;
            off = d;
            near = x;
        }
        String number = new DecimalFormat("0.##").format(r);
        String own = w >= h ? number + " : 1" : "1 : " + number;
        String usual = w >= h ? near[0] + " : " + near[1] : near[1] + " : " + near[0];
        if (off > 0.05 || own.equals(usual)) return own;
        return off < 0.004 ? own + " (" + usual + ")" : c.getString(R.string.window_ratio_about, own, usual);
    }

    private float sp(float v) {
        return android.util.TypedValue.applyDimension(android.util.TypedValue.COMPLEX_UNIT_SP, v, getResources().getDisplayMetrics());
    }

    @Override
    protected void onMeasure(int wSpec, int hSpec) {
        int width = MeasureSpec.getSize(wSpec);
        float edge = line.getStrokeWidth();
        float k = Math.min((width - 2 * edge) / screenW, (float) Ui.dp(getContext(), 240) / screenH);
        float left = (width - screenW * k) / 2;
        screen.set(left, edge, left + screenW * k, edge + screenH * k);
        setMeasuredDimension(width, Math.round(screen.bottom + edge + sp(14) * 1.8f));
    }

    @Override
    protected void onDraw(Canvas g) {
        Context c = getContext();
        int primary = Ui.color(c, androidx.appcompat.R.attr.colorPrimary), outline = Ui.color(c, com.google.android.material.R.attr.colorOutline);
        int box = Ui.color(c, com.google.android.material.R.attr.colorPrimaryContainer), onBox = Ui.color(c, com.google.android.material.R.attr.colorOnPrimaryContainer);
        int plain = Ui.color(c, com.google.android.material.R.attr.colorOnSurfaceVariant);
        float corner = Ui.dp(c, 6), k = screen.width() / screenW;
        fill.setColor(Ui.color(c, com.google.android.material.R.attr.colorSurfaceContainerHighest));
        g.drawRoundRect(screen, corner, corner, fill);
        line.setColor(outline);
        g.drawRoundRect(screen, corner, corner, line);

        float ww = Math.min(w * k, screen.width()), wh = Math.min(h * k, screen.height());
        window.set(screen.centerX() - ww / 2, screen.centerY() - wh / 2, screen.centerX() + ww / 2, screen.centerY() + wh / 2);
        float small = Math.min(corner / 2, Math.min(ww, wh) / 2), bar = Math.min(Ui.dp(c, 8), wh / 4);
        fill.setColor(box);
        g.drawRoundRect(window, small, small, fill);
        fill.setColor(primary);
        g.save();
        g.clipRect(window.left, window.top, window.right, window.top + bar);
        g.drawRoundRect(window, small, small, fill);
        g.restore();
        line.setColor(primary);
        g.drawRoundRect(window, small, small, line);

        // the text in the window, beside a narrow one, under a low one
        float pad = Ui.dp(c, 6), textH = sp(14) * 2.4f;
        text.setTextSize(sp(12));
        float textW = text.measureText(ratio);
        text.setTextSize(sp(14));
        textW = Math.max(textW, text.measureText(size)) + 2 * pad;
        boolean fits = textW <= ww && textH <= wh - bar;
        float x = window.centerX(), y = (window.top + bar + window.bottom) / 2;
        if (!fits) {
            if (textW <= screen.right - window.right) {
                x = (window.right + screen.right) / 2;
                y = screen.centerY();
            } else if (textH <= screen.bottom - window.bottom) {
                y = (window.bottom + screen.bottom) / 2;
            } else {
                fits = true;
            }
        }
        text.setColor(fits ? onBox : Ui.color(c, com.google.android.material.R.attr.colorOnSurface));
        text.setTypeface(Typeface.DEFAULT_BOLD);
        g.drawText(size, x, y - sp(2), text);
        text.setTypeface(Typeface.DEFAULT);
        text.setTextSize(sp(12));
        g.drawText(ratio, x, y + sp(14), text);
        text.setColor(plain);
        g.drawText(below, screen.centerX(), screen.bottom + sp(12) * 1.7f, text);
    }
}

package io.github.jimbambuli.ahl.settings;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.view.View;

/** Frame times (ms), newest at the right; lines at one and two display periods. */
final class FrameGraph extends View {
    private final Paint bar = new Paint(), line = new Paint(), label = new Paint();
    private long[] times = new long[0];
    private float periodMs = 16.67f;

    FrameGraph(Context c) {
        super(c);
        bar.setColor(Ui.color(c, androidx.appcompat.R.attr.colorPrimary));
        line.setColor(Ui.color(c, com.google.android.material.R.attr.colorOutline));
        line.setStrokeWidth(Ui.dp(c, 1));
        label.setColor(Ui.color(c, com.google.android.material.R.attr.colorOnSurfaceVariant));
        label.setTextSize(Ui.dp(c, 11));
        label.setAntiAlias(true);
        setMinimumHeight(Ui.dp(c, 120));
        setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
    }

    void set(long[] frameTimes, float period) {
        times = frameTimes;
        periodMs = period > 0 ? period : 16.67f;
        invalidate();
    }

    @Override
    protected void onDraw(Canvas c) {
        int w = getWidth(), h = getHeight();
        float top = 4 * periodMs;
        for (int k = 1; k <= 2; k++) {
            float y = h - h * k * periodMs / top;
            c.drawLine(0, y, w, y, line);
            c.drawText(String.format(java.util.Locale.ROOT, "%.1f ms", k * periodMs), Ui.dp(getContext(), 4), y - Ui.dp(getContext(), 2), label);
        }
        if (times.length == 0) return;
        float step = Math.max(1f, (float) w / Math.min(times.length, 240));
        int n = (int) Math.min(times.length, Math.ceil(w / step));
        for (int i = 0; i < n; i++) {
            float ms = times[times.length - n + i] / 1000f;
            float x = w - (n - i) * step;
            c.drawRect(x, h - Math.min(h, h * ms / top), x + Math.max(1, step - 1), h, bar);
        }
    }
}

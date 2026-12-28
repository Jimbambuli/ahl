package io.github.jimbambuli.ahl.settings;

import android.content.Context;
import android.view.View;
import android.view.ViewGroup;

/** Children in rows of equal height, each over a number of columns; how many columns there are depends on the width. */
final class Tiles extends ViewGroup {
    interface Columns {
        int at(float widthDp);
    }

    private final Columns columns;
    private final int gap;

    Tiles(Context c, int gapDp, Columns columns) {
        super(c);
        this.columns = columns;
        gap = Ui.dp(c, gapDp);
    }

    /** span: its columns (the whole row where there are fewer). */
    void add(View v, int span) {
        v.setTag(R.id.perf_span, span);
        addView(v, new LayoutParams(-1, -2));
    }

    private void arrange(int width, boolean place) {
        int n = Math.max(1, columns.at(width / getResources().getDisplayMetrics().density)), top = 0;
        float column = (width - gap * (n - 1)) / (float) n;
        for (int i = 0; i < getChildCount(); ) {
            int used = 0, high = 0, end = i;
            for (; end < getChildCount(); end++) {
                int span = span(end, n);
                if (used + span > n) break;
                used += span;
                View v = getChildAt(end);
                if (!place) v.measure(MeasureSpec.makeMeasureSpec(width(column, span), MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED));
                high = Math.max(high, v.getMeasuredHeight());
            }
            for (int at = 0; i < end; i++) {
                View v = getChildAt(i);
                int span = span(i, n), w = width(column, span), x = Math.round(at * (column + gap));
                if (!place) v.measure(MeasureSpec.makeMeasureSpec(w, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(high, MeasureSpec.EXACTLY));
                else v.layout(rtl() ? width - x - w : x, top, rtl() ? width - x : x + w, top + high);
                at += span;
            }
            top += high + gap;
        }
        if (!place) setMeasuredDimension(width, Math.max(0, top - gap));
    }

    private boolean rtl() {
        return getLayoutDirection() == LAYOUT_DIRECTION_RTL;
    }

    private int span(int i, int n) {
        return Math.min(n, (Integer) getChildAt(i).getTag(R.id.perf_span));
    }

    private int width(float column, int span) {
        return Math.round(column * span + gap * (span - 1));
    }

    @Override
    protected void onMeasure(int w, int h) {
        arrange(MeasureSpec.getSize(w), false);
    }

    @Override
    protected void onLayout(boolean changed, int l, int t, int r, int b) {
        arrange(r - l, true);
    }
}

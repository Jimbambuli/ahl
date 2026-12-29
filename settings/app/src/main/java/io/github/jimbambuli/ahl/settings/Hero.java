package io.github.jimbambuli.ahl.settings;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.LinearGradient;
import android.graphics.Outline;
import android.graphics.Paint;
import android.graphics.Rect;
import android.graphics.Shader;
import android.graphics.drawable.Drawable;
import android.view.View;
import android.view.ViewOutlineProvider;
import android.widget.LinearLayout;

/** The page's head over a picture of the app: its window, or its icon out of focus; the text's side stays quiet. Beside each other where there is room, else one below the other. */
final class Hero extends LinearLayout {
    private final Paint scrim = new Paint(), smooth = new Paint(Paint.FILTER_BITMAP_FLAG);
    private final Rect from = new Rect(), to = new Rect();
    private final int ground;
    private Bitmap picture, icon;

    Hero(Context c) {
        super(c);
        ground = Ui.color(c, com.google.android.material.R.attr.colorSurfaceContainer);
        setWillNotDraw(false);
        setOutlineProvider(new ViewOutlineProvider() {
            @Override
            public void getOutline(View v, Outline o) {
                o.setRoundRect(0, 0, v.getWidth(), v.getHeight(), Ui.size(c, R.dimen.card_corner));
            }
        });
        setClipToOutline(true);
    }

    /** In a few pixels, which drawn large make a soft glow of its colours. */
    void icon(Drawable d) {
        icon = Bitmap.createBitmap(9, 9, Bitmap.Config.ARGB_8888);
        d.setBounds(-2, -2, 11, 11);
        d.draw(new Canvas(icon));
        invalidate();
    }

    void picture(Bitmap b) {
        picture = b;
        invalidate();
    }

    boolean pictured() {
        return picture != null;
    }

    @Override
    protected void onSizeChanged(int w, int h, int ow, int oh) {
        int g = ground & 0xffffff;
        boolean wide = getOrientation() == HORIZONTAL;
        scrim.setShader(new LinearGradient(0, 0, wide ? w : 0, wide ? 0 : h, wide ? new int[]{g | 0xf0000000, g | 0xc8000000, g | 0x20000000} : new int[]{g | 0xc8000000, g | 0xd0000000, g | 0xc8000000},
                new float[]{0, wide ? 0.6f : 0.35f, 1}, Shader.TileMode.CLAMP));
    }

    @Override
    protected void onDraw(Canvas c) {
        int w = getWidth(), h = getHeight();
        c.drawColor(ground);
        Bitmap b = picture != null ? picture : icon;
        if (b == null || w == 0 || h == 0) return;
        float s = Math.max(w / (float) b.getWidth(), h / (float) b.getHeight());
        int cw = Math.round(w / s), ch = Math.round(h / s), x = (b.getWidth() - cw) / 2, y = (b.getHeight() - ch) / 2;
        from.set(x, y, x + cw, y + ch);
        to.set(0, 0, w, h);
        c.drawBitmap(b, from, to, smooth);
        c.drawRect(0, 0, w, h, scrim);
    }
}

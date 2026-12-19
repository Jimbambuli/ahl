package io.github.jimbambuli.ahl.gesturetest;

import android.app.Activity;
import android.os.Bundle;
import android.util.Log;
import android.view.GestureDetector;
import android.view.InputDevice;
import android.view.MotionEvent;
import android.view.ScaleGestureDetector;
import android.view.View;

/**
 * What an app sees of the desktop's touch gestures (tests/smoke/gesture.sh), as "GEST ..." lines (tag GEST): each touch
 * event (its action, pointers, source, positions in the view, meta state), hover and wheel events, AOSP's
 * ScaleGestureDetector (begin with its span, each factor, end with the product of the factors), the turn of two fingers
 * (the angle between them from their first to their last place, degrees, clockwise positive) and their span then (the
 * events where the second finger comes and goes: their places as the reader gave them, not resampled to the frame),
 * GestureDetector's onScroll and onLongPress. The view fills the window in one colour (3366cc) for the test's screenshots.
 */
public final class Main extends Activity {
    static void log(String s) { Log.i("GEST", s); }

    static String where(MotionEvent e) {
        StringBuilder b = new StringBuilder();
        for (int i = 0; i < e.getPointerCount(); i++)
            b.append(String.format(java.util.Locale.ROOT, " p%d=%.1f,%.1f", e.getPointerId(i), e.getX(i), e.getY(i)));
        return b.toString();
    }

    static String source(MotionEvent e) {
        return e.isFromSource(InputDevice.SOURCE_TOUCHSCREEN) ? "touchscreen" : e.isFromSource(InputDevice.SOURCE_MOUSE) ? "mouse"
                : "0x" + Integer.toHexString(e.getSource());
    }

    static final class Surface extends View {
        final ScaleGestureDetector scale;
        final GestureDetector gestures;
        double product = 1;
        boolean scrolled;
        double a0 = Double.NaN, span0, aLast, spanLast;

        Surface(Activity a) {
            super(a);
            setBackgroundColor(0xff3366cc);
            scale = new ScaleGestureDetector(a, new ScaleGestureDetector.SimpleOnScaleGestureListener() {
                @Override public boolean onScaleBegin(ScaleGestureDetector d) {
                    product = 1;
                    log(String.format(java.util.Locale.ROOT, "scale begin span %.1f focus %.1f,%.1f", d.getCurrentSpan(), d.getFocusX(), d.getFocusY()));
                    return true;
                }
                @Override public boolean onScale(ScaleGestureDetector d) {
                    product *= d.getScaleFactor();
                    log(String.format(java.util.Locale.ROOT, "scale factor %.4f focus %.1f,%.1f", d.getScaleFactor(), d.getFocusX(), d.getFocusY()));
                    return true;
                }
                @Override public void onScaleEnd(ScaleGestureDetector d) {
                    log(String.format(java.util.Locale.ROOT, "scale end product %.4f span %.1f", product, d.getCurrentSpan()));
                }
            });
            gestures = new GestureDetector(a, new GestureDetector.SimpleOnGestureListener() {
                @Override public boolean onDown(MotionEvent e) { return true; }
                @Override public boolean onScroll(MotionEvent e1, MotionEvent e2, float dx, float dy) {
                    if (!scrolled) log(String.format(java.util.Locale.ROOT, "onScroll %.1f,%.1f %s", dx, dy, source(e2)));
                    scrolled = true;
                    return true;
                }
                @Override public void onLongPress(MotionEvent e) {
                    log(String.format(java.util.Locale.ROOT, "onLongPress at %.1f,%.1f %s buttons %d", e.getX(), e.getY(), source(e), e.getButtonState()));
                }
            });
        }

        @Override public boolean onTouchEvent(MotionEvent e) {
            int action = e.getActionMasked();
            if (action == MotionEvent.ACTION_DOWN) { scrolled = false; a0 = Double.NaN; }
            log("touch " + MotionEvent.actionToString(action) + (action == MotionEvent.ACTION_POINTER_DOWN || action == MotionEvent.ACTION_POINTER_UP ? "(" + e.getActionIndex() + ")" : "")
                    + " n " + e.getPointerCount() + " " + source(e) + where(e) + " meta 0x" + Integer.toHexString(e.getMetaState()));
            if (e.getPointerCount() == 2 && (action == MotionEvent.ACTION_POINTER_DOWN || action == MotionEvent.ACTION_POINTER_UP)) {
                double dx = e.getX(1) - e.getX(0), dy = e.getY(1) - e.getY(0);
                double a = Math.toDegrees(Math.atan2(dy, dx)), s = Math.hypot(dx, dy);
                if (Double.isNaN(a0)) { a0 = a; span0 = s; }
                aLast = a; spanLast = s;
            }
            if (action == MotionEvent.ACTION_POINTER_UP && !Double.isNaN(a0)) {
                double turn = aLast - a0;
                if (turn > 180) turn -= 360;
                if (turn < -180) turn += 360;
                log(String.format(java.util.Locale.ROOT, "two fingers turn %.2f span %.1f -> %.1f ratio %.4f centre %.1f,%.1f", turn, span0, spanLast,
                        spanLast / span0, (e.getX(0) + e.getX(1)) / 2, (e.getY(0) + e.getY(1)) / 2));
                a0 = Double.NaN;
            }
            scale.onTouchEvent(e);
            gestures.onTouchEvent(e);
            return true;
        }

        @Override public boolean onHoverEvent(MotionEvent e) {
            int action = e.getActionMasked();
            if (action != MotionEvent.ACTION_HOVER_MOVE) log("hover " + MotionEvent.actionToString(action) + " " + source(e) + where(e));
            return true;
        }

        @Override public boolean onGenericMotionEvent(MotionEvent e) {
            if (e.getActionMasked() == MotionEvent.ACTION_SCROLL)
                log(String.format(java.util.Locale.ROOT, "wheel v %.3f h %.3f %s at %.1f,%.1f meta 0x%x", e.getAxisValue(MotionEvent.AXIS_VSCROLL),
                        e.getAxisValue(MotionEvent.AXIS_HSCROLL), source(e), e.getX(), e.getY(), e.getMetaState()));
            return true;
        }
    }

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        setContentView(new Surface(this));
        log("created");
    }

    @Override protected void onResume() {
        super.onResume();
        log("onResume");
    }
}

package io.github.jimbambuli.ahl.gesturetest;

import android.app.Activity;
import android.os.Bundle;
import android.util.Log;
import android.view.GestureDetector;
import android.view.InputDevice;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.PointerIcon;
import android.view.ScaleGestureDetector;
import android.view.View;

/**
 * What an app sees of the desktop's touch gestures (gesture.sh), "GEST ..." lines: each touch event (action, pointers, source, positions, meta state), hover and wheel events,
 * ScaleGestureDetector (span, factors, product), the two-finger turn (degrees, clockwise positive) and span, GestureDetector's onScroll and onLongPress. The view is one colour (3366cc) for screenshots.
 * Touch, hover, wheel and button lines have the first pointer's tool type and the buttons held (tool N buttons B).
 * For touch and Pointer Capture (touch.sh, capture.sh) a touch line also has its flags, device name and event time (dev NAME t NS); keys: C requests Pointer Capture, U releases it, D opens Desk,
 * B: from now on a touch hides the pointer with an empty bitmap and the mouse's motion shows it, as game engines do ("pointer empty|default"), N hides it at once (TYPE_NULL);
 * each key a "key" line, capture changes "capture on|off", each captured event a "captured" line.
 */
public final class Main extends Activity {
    static void log(String s) { Log.i("GEST", s); }

    static String where(MotionEvent e) {
        StringBuilder b = new StringBuilder();
        for (int i = 0; i < e.getPointerCount(); i++)
            b.append(String.format(java.util.Locale.ROOT, " p%d=%.1f,%.1f", e.getPointerId(i), e.getX(i), e.getY(i)));
        return b.toString();
    }

    static String tool(MotionEvent e) { return " tool " + e.getToolType(0) + " buttons " + e.getButtonState(); }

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
        boolean hides, hidden;
        float hoverX, hoverY;

        void pointer(boolean empty) {
            if (!hides || hidden == empty) return;
            hidden = empty;
            setPointerIcon(empty ? PointerIcon.create(android.graphics.Bitmap.createBitmap(32, 32, android.graphics.Bitmap.Config.ARGB_8888), 0, 0) : null);
            log("pointer " + (empty ? "empty" : "default"));
        }

        Surface(Activity a) {
            super(a);
            setBackgroundColor(0xff3366cc);
            log("window sw " + a.getResources().getConfiguration().smallestScreenWidthDp + " minimum scaling span "
                    + android.view.ViewConfiguration.get(a).getScaledMinimumScalingSpan());
            android.util.DisplayMetrics m = a.getResources().getDisplayMetrics();
            log("display density " + m.densityDpi + " xdpi " + m.xdpi + " ydpi " + m.ydpi + " slop " + android.view.ViewConfiguration.get(a).getScaledTouchSlop());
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
                @Override public boolean onSingleTapUp(MotionEvent e) { log("onSingleTapUp " + source(e)); return true; }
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

        /** The two fingers' distance in the first sample of the event: an app that draws late gets several in one, of which a ScaleGestureDetector sees the last. */
        private static double first(MotionEvent e) {
            return e.getHistorySize() == 0 ? Math.hypot(e.getX(1) - e.getX(0), e.getY(1) - e.getY(0))
                    : Math.hypot(e.getHistoricalX(1, 0) - e.getHistoricalX(0, 0), e.getHistoricalY(1, 0) - e.getHistoricalY(0, 0));
        }
        @Override public boolean onTouchEvent(MotionEvent e) {
            int action = e.getActionMasked();
            if (e.isFromSource(InputDevice.SOURCE_TOUCHSCREEN)) pointer(true);
            if (action == MotionEvent.ACTION_DOWN) { scrolled = false; a0 = Double.NaN; }
            InputDevice d = e.getDevice();
            log("touch " + MotionEvent.actionToString(e.getAction()) + " n " + e.getPointerCount() + " " + source(e) + where(e) + " meta 0x" + Integer.toHexString(e.getMetaState())
                    + " flags 0x" + Integer.toHexString(e.getFlags()) + tool(e) + String.format(java.util.Locale.ROOT, " major %.1f minor %.1f size %.3f pressure %.2f", e.getTouchMajor(), e.getTouchMinor(), e.getSize(), e.getPressure()) + " dev " + (d != null ? d.getName().replace(' ', '_') : "-") + " t " + e.getEventTimeNanos()
                    + (e.getPointerCount() == 2 ? String.format(java.util.Locale.ROOT, " first span %.1f", first(e)) : ""));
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
            if (action == MotionEvent.ACTION_HOVER_MOVE && (e.getX() != hoverX || e.getY() != hoverY)) pointer(false);
            hoverX = e.getX(); hoverY = e.getY();
            if (action != MotionEvent.ACTION_HOVER_MOVE) log("hover " + MotionEvent.actionToString(action) + " " + source(e) + where(e) + tool(e));
            return true;
        }

        @Override public boolean onKeyDown(int code, KeyEvent e) {
            log("key down " + code);
            if (code == KeyEvent.KEYCODE_C) requestPointerCapture();
            if (code == KeyEvent.KEYCODE_U) releasePointerCapture();
            if (code == KeyEvent.KEYCODE_B) hides = true;
            if (code == KeyEvent.KEYCODE_N) { hides = false; setPointerIcon(PointerIcon.getSystemIcon(getContext(), PointerIcon.TYPE_NULL)); }
            if (code == KeyEvent.KEYCODE_D) getContext().startActivity(new android.content.Intent(getContext(), Desk.class));
            return true;
        }

        @Override public boolean onKeyUp(int code, KeyEvent e) {
            log("key up " + code);
            return true;
        }

        @Override public void onPointerCaptureChange(boolean on) {
            log("capture " + (on ? "on" : "off") + " has " + hasPointerCapture());
        }

        @Override public boolean onCapturedPointerEvent(MotionEvent e) {
            // a relative mouse's motions batched into one event (per frame) are its history: X and Y are their sums
            float x = e.getX(), y = e.getY();
            for (int h = 0; h < e.getHistorySize(); h++) { x += e.getHistoricalX(h); y += e.getHistoricalY(h); }
            log(String.format(java.util.Locale.ROOT, "captured %s source 0x%x x %.1f y %.1f buttons %d vscroll %.3f history %d", MotionEvent.actionToString(e.getActionMasked()),
                    e.getSource(), x, y, e.getButtonState(), e.getAxisValue(MotionEvent.AXIS_VSCROLL), e.getHistorySize()));
            return true;
        }

        @Override public boolean onGenericMotionEvent(MotionEvent e) {
            if (e.getActionMasked() == MotionEvent.ACTION_SCROLL)
                log(String.format(java.util.Locale.ROOT, "wheel v %.3f h %.3f %s at %.1f,%.1f%s meta 0x%x", e.getAxisValue(MotionEvent.AXIS_VSCROLL),
                        e.getAxisValue(MotionEvent.AXIS_HSCROLL), source(e), e.getX(), e.getY(), tool(e), e.getMetaState()));
            else if (e.getActionMasked() == MotionEvent.ACTION_BUTTON_PRESS || e.getActionMasked() == MotionEvent.ACTION_BUTTON_RELEASE)
                log("button " + MotionEvent.actionToString(e.getActionMasked()) + " " + e.getActionButton() + " " + source(e) + tool(e));
            return true;
        }
    }

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        Surface v = new Surface(this);
        v.setFocusable(true);
        v.setFocusableInTouchMode(true);
        setContentView(v);
        v.requestFocus();
        v.post(() -> Desk.place(v, "surface"));
        log("created");
    }

    @Override protected void onResume() {
        super.onResume();
        log("onResume");
    }
}

package io.github.jimbambuli.ahl.gesturetest;

import android.app.Activity;
import android.os.Bundle;
import android.util.Log;
import android.view.GestureDetector;
import android.view.InputDevice;
import android.view.KeyEvent;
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
 * For the desktop's touch screen and Pointer Capture (tests/smoke/touch.sh, capture.sh) a touch line also has its flags, the
 * input device's name and its event time in ns (dev NAME t NS, last); the view has the keyboard: C asks for Pointer Capture,
 * U lets it go (View.requestPointerCapture, releasePointerCapture), each key is a "key" line, the capture's changes "capture
 * on|off" lines and each captured event a "captured" line (action, source, its X and Y, buttons, wheel).
 * For the key mapping (tests/smoke/keymap.sh): the view's size ("size W H"), a controller's stick ("stick X Y Z RZ"), and I
 * shows a text field with the keyboard and the input method for 4 s ("field on", each change "field text N", "field off").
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
        Runnable field;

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
            InputDevice d = e.getDevice();
            log("touch " + MotionEvent.actionToString(e.getAction()) + " n " + e.getPointerCount() + " " + source(e) + where(e) + " meta 0x" + Integer.toHexString(e.getMetaState())
                    + " flags 0x" + Integer.toHexString(e.getFlags()) + " dev " + (d != null ? d.getName().replace(' ', '_') : "-") + " t " + e.getEventTimeNanos());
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

        @Override public boolean onKeyDown(int code, KeyEvent e) {
            log("key down " + code);
            if (code == KeyEvent.KEYCODE_C) requestPointerCapture();
            if (code == KeyEvent.KEYCODE_U) releasePointerCapture();
            if (code == KeyEvent.KEYCODE_I && field != null) field.run();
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
            // a relative mouse's motions batched into one event (InputConsumer, per frame) are its history: X and Y are their sums
            float x = e.getX(), y = e.getY();
            for (int h = 0; h < e.getHistorySize(); h++) { x += e.getHistoricalX(h); y += e.getHistoricalY(h); }
            log(String.format(java.util.Locale.ROOT, "captured %s source 0x%x x %.1f y %.1f buttons %d vscroll %.3f history %d", MotionEvent.actionToString(e.getActionMasked()),
                    e.getSource(), x, y, e.getButtonState(), e.getAxisValue(MotionEvent.AXIS_VSCROLL), e.getHistorySize()));
            return true;
        }

        @Override protected void onSizeChanged(int w, int h, int ow, int oh) {
            log("size " + w + " " + h);
        }

        @Override public boolean onGenericMotionEvent(MotionEvent e) {
            if (e.isFromSource(InputDevice.SOURCE_JOYSTICK))
                log(String.format(java.util.Locale.ROOT, "stick %.3f %.3f %.3f %.3f", e.getAxisValue(MotionEvent.AXIS_X), e.getAxisValue(MotionEvent.AXIS_Y),
                        e.getAxisValue(MotionEvent.AXIS_Z), e.getAxisValue(MotionEvent.AXIS_RZ)));
            if (e.getActionMasked() == MotionEvent.ACTION_SCROLL)
                log(String.format(java.util.Locale.ROOT, "wheel v %.3f h %.3f %s at %.1f,%.1f meta 0x%x", e.getAxisValue(MotionEvent.AXIS_VSCROLL),
                        e.getAxisValue(MotionEvent.AXIS_HSCROLL), source(e), e.getX(), e.getY(), e.getMetaState()));
            return true;
        }
    }

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        Surface v = new Surface(this);
        v.setFocusable(true);
        v.setFocusableInTouchMode(true);
        android.widget.FrameLayout root = new android.widget.FrameLayout(this);
        root.addView(v);
        android.widget.EditText t = new android.widget.EditText(this);
        t.setVisibility(View.GONE);
        t.setBackgroundColor(0xffffffff);
        t.addTextChangedListener(new android.text.TextWatcher() {
            @Override public void beforeTextChanged(CharSequence c, int a, int b, int d) {}
            @Override public void onTextChanged(CharSequence c, int a, int b, int d) {}
            @Override public void afterTextChanged(android.text.Editable e) { log("field text " + e.length()); }
        });
        root.addView(t, new android.widget.FrameLayout.LayoutParams(400, android.widget.FrameLayout.LayoutParams.WRAP_CONTENT));
        v.field = () -> {
            t.setVisibility(View.VISIBLE);
            t.requestFocus();
            getSystemService(android.view.inputmethod.InputMethodManager.class).showSoftInput(t, 0);
            log("field on");
            t.postDelayed(() -> {
                t.setVisibility(View.GONE);
                v.requestFocus();
                log("field off");
            }, 4000);
        };
        setContentView(root);
        v.requestFocus();
        log("created");
    }

    @Override protected void onResume() {
        super.onResume();
        log("onResume");
    }
}

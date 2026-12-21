package io.github.jimbambuli.ahl.settings;

import android.content.Intent;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.os.Bundle;
import android.util.Log;
import android.view.Gravity;
import android.view.InputDevice;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.View;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.appcompat.app.AppCompatActivity;

import com.google.android.material.button.MaterialButton;

import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

/**
 * The key mapping's editor (R71) over an app's window: the runtime starts it in the app's task when the user presses F12 on
 * the window of an app whose key mapping is on (and again to close it). It shows the bindings where they touch, as parts of
 * the window (the runtime's app config "keys"): a tap point with its key, a joystick with its four keys or its controller
 * stick. A point is moved by dragging it; the selected tap point takes the next key or controller button pressed, the selected
 * joystick a controller stick that is moved. Closing (F12, Escape, Done) keeps what is set.
 */
public final class KeymapActivity extends AppCompatActivity {
    static final String TAG = "AhlKeymap";
    static final float STICK = 0.15f;   // a new joystick's radius, a part of the window's shorter side

    /** a binding: a tap point (one key, none yet: empty) or a joystick (four keys up, left, down, right, or LEFT or RIGHT) */
    static final class Binding {
        boolean stick;
        String[] keys;
        float x, y, r;

        Binding(boolean stick, String[] keys, float x, float y, float r) {
            this.stick = stick;
            this.keys = keys;
            this.x = x;
            this.y = y;
            this.r = r;
        }

        String entry() {
            String at = String.format(Locale.ROOT, "@%.4f,%.4f", clamp(x), clamp(y));
            return (stick ? "stick:" : "tap:") + String.join(",", keys) + at + (stick ? String.format(Locale.ROOT, ",%.4f", clamp(r)) : "");
        }
    }

    private String pkg;
    private final List<Binding> bindings = new ArrayList<>();
    private Binding selected;
    private Surface surface;
    private MaterialButton remove;
    private boolean saved;

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        pkg = getIntent().getStringExtra("package");
        if (pkg == null) {
            finish();
            return;
        }
        FrameLayout root = new FrameLayout(this);
        surface = new Surface();
        surface.setId(R.id.keymap_surface);
        root.addView(surface, new FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT));
        LinearLayout bar = new LinearLayout(this);
        bar.setOrientation(LinearLayout.VERTICAL);
        bar.setGravity(Gravity.CENTER_HORIZONTAL);
        bar.setBackgroundColor(Ui.color(this, com.google.android.material.R.attr.colorSurfaceContainer));
        bar.setPadding(Ui.dp(this, 12), Ui.dp(this, 8), Ui.dp(this, 12), Ui.dp(this, 8));
        LinearLayout buttons = new LinearLayout(this);
        buttons.setGravity(Gravity.CENTER);
        button(buttons, R.id.keymap_add_tap, R.string.keymap_add_tap, v -> add(new Binding(false, new String[0], 0.5f, 0.5f, 0)));
        button(buttons, R.id.keymap_add_stick, R.string.keymap_add_stick,
                v -> add(new Binding(true, new String[] {"W", "A", "S", "D"}, 0.2f, 0.7f, STICK)));
        remove = button(buttons, R.id.keymap_remove, R.string.keymap_remove, v -> {
            bindings.remove(selected);
            select(null);
        });
        button(buttons, R.id.keymap_done, R.string.keymap_done, v -> close());
        bar.addView(buttons);
        TextView hint = Ui.secondary(this, getString(R.string.keymap_editor_hint));
        hint.setGravity(Gravity.CENTER);
        bar.addView(hint);
        FrameLayout.LayoutParams at = new FrameLayout.LayoutParams(FrameLayout.LayoutParams.WRAP_CONTENT, FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.TOP | Gravity.CENTER_HORIZONTAL);
        root.addView(bar, at);
        setContentView(root);
        select(null);
        MainActivity.config.execute(() -> {
            String keys = new AppSettingsStore(getContentResolver()).keys(pkg);
            runOnUiThread(() -> {
                for (String e : keys == null || keys.isEmpty() ? new String[0] : keys.split("/")) {
                    Binding b = parse(e);
                    if (b != null) bindings.add(b);
                }
                Log.i(TAG, "editor of " + pkg + ": " + bindings.size() + " bindings");
                surface.invalidate();
            });
        });
    }

    private MaterialButton button(LinearLayout row, int id, int text, View.OnClickListener click) {
        MaterialButton b = new MaterialButton(this, null, com.google.android.material.R.attr.materialButtonOutlinedStyle);
        b.setId(id);
        b.setText(text);
        b.setOnClickListener(click);
        b.setFocusable(false);   // (keys are the bindings', not the buttons')
        LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        p.setMarginStart(Ui.dp(this, 4));
        p.setMarginEnd(Ui.dp(this, 4));
        row.addView(b, p);
        return b;
    }

    private void add(Binding b) {
        bindings.add(b);
        select(b);
    }

    private void select(Binding b) {
        selected = b;
        remove.setEnabled(b != null);
        surface.invalidate();
    }

    /** F12 again: the runtime starts this activity anew in its task (single top) */
    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        close();
    }

    @Override
    public boolean dispatchKeyEvent(KeyEvent e) {
        int code = e.getKeyCode();
        if (code == KeyEvent.KEYCODE_ESCAPE || code == KeyEvent.KEYCODE_BACK) {
            if (e.getAction() == KeyEvent.ACTION_UP) close();
            return true;
        }
        if (e.getAction() == KeyEvent.ACTION_DOWN && e.getRepeatCount() == 0 && selected != null && !selected.stick
                && !KeyEvent.isModifierKey(code)) {
            selected.keys = new String[] {KeyEvent.keyCodeToString(code).replaceFirst("^KEYCODE_", "")};
            Log.i(TAG, "a tap point takes the key " + selected.keys[0]);
            surface.invalidate();
        }
        return true;   // the app below gets none of them
    }

    @Override
    public boolean dispatchGenericMotionEvent(MotionEvent e) {
        if (selected != null && selected.stick && e.isFromSource(InputDevice.SOURCE_JOYSTICK)) {
            String side = Math.hypot(e.getAxisValue(MotionEvent.AXIS_X), e.getAxisValue(MotionEvent.AXIS_Y)) > 0.5 ? "LEFT"
                    : Math.hypot(e.getAxisValue(MotionEvent.AXIS_Z), e.getAxisValue(MotionEvent.AXIS_RZ)) > 0.5 ? "RIGHT" : null;
            if (side != null && !(selected.keys.length == 1 && selected.keys[0].equals(side))) {
                selected.keys = new String[] {side};
                Log.i(TAG, "a joystick takes the controller's " + side + " stick");
                surface.invalidate();
            }
            return true;
        }
        return super.dispatchGenericMotionEvent(e);
    }

    private void close() {
        if (!saved) {
            saved = true;
            StringBuilder keys = new StringBuilder();
            for (Binding b : bindings) if (b.keys.length > 0) keys.append(keys.length() > 0 ? "/" : "").append(b.entry());
            String value = keys.length() > 0 ? keys.toString() : null;
            Log.i(TAG, "keys of " + pkg + ": " + (value != null ? value : "none"));
            AppSettingsStore store = new AppSettingsStore(getContentResolver());
            MainActivity.config.execute(() -> store.put(pkg, "keys", value));
        }
        finish();
    }

    @Override
    protected void onStop() {
        super.onStop();
        if (!isFinishing() && pkg != null) close();   // the task went to the back or the window was closed: kept
    }

    static float clamp(float v) { return Math.max(0, Math.min(1, v)); }

    static Binding parse(String e) {
        java.util.regex.Matcher m = java.util.regex.Pattern.compile("(tap|stick):([A-Z0-9_,]+)@([0-9.]+),([0-9.]+)(?:,([0-9.]+))?").matcher(e);
        if (!m.matches()) return null;
        try {
            return new Binding(m.group(1).equals("stick"), m.group(2).split(","), Float.parseFloat(m.group(3)), Float.parseFloat(m.group(4)),
                    m.group(5) != null ? Float.parseFloat(m.group(5)) : 0);
        } catch (NumberFormatException x) {
            return null;
        }
    }

    /** the bindings over the app's window; a binding is moved by dragging it */
    private final class Surface extends View {
        private final Paint fill = new Paint(Paint.ANTI_ALIAS_FLAG), line = new Paint(Paint.ANTI_ALIAS_FLAG), text = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final float point = Ui.dp(KeymapActivity.this, 22);
        private Binding dragged;
        private float dx, dy;

        Surface() {
            super(KeymapActivity.this);
            setBackgroundColor(0x40000000);
            line.setStyle(Paint.Style.STROKE);
            line.setStrokeWidth(Ui.dp(KeymapActivity.this, 2));
            text.setTextAlign(Paint.Align.CENTER);
            text.setTypeface(android.graphics.Typeface.DEFAULT_BOLD);
        }

        private float side() { return Math.min(getWidth(), getHeight()); }

        @Override
        protected void onDraw(Canvas c) {
            int accent = Ui.color(getContext(), androidx.appcompat.R.attr.colorPrimary);
            for (Binding b : bindings) {
                float x = b.x * getWidth(), y = b.y * getHeight();
                line.setColor(b == selected ? accent : 0xffffffff);
                if (b.stick) {
                    float r = b.r * side();
                    fill.setColor(0x33ffffff);
                    c.drawCircle(x, y, r, fill);
                    c.drawCircle(x, y, r, line);
                    if (b.keys.length == 4) {
                        float[][] at = {{0, -1}, {-1, 0}, {0, 1}, {1, 0}};
                        for (int i = 0; i < 4; i++) label(c, b.keys[i], x + at[i][0] * (r - point), y + at[i][1] * (r - point), b == selected, accent);
                    } else {
                        label(c, b.keys[0].substring(0, 1), x, y, b == selected, accent);
                    }
                } else {
                    label(c, b.keys.length > 0 ? b.keys[0] : "?", x, y, b == selected, accent);
                }
            }
        }

        private void label(Canvas c, String s, float x, float y, boolean selected, int accent) {
            boolean pad = s.startsWith("BUTTON_");   // a controller's button: a second ring (its A is not the key A)
            s = s.replace("BUTTON_", "");
            fill.setColor(selected ? accent : 0xe6ffffff);
            c.drawCircle(x, y, point, fill);
            c.drawCircle(x, y, point, line);
            if (pad) {
                int was = line.getColor();
                line.setColor(selected ? 0xffffffff : 0xff202020);
                c.drawCircle(x, y, point * 0.72f, line);
                line.setColor(was);
            }
            text.setColor(selected ? 0xffffffff : 0xff202020);
            text.setTextSize(Ui.dp(getContext(), s.length() <= 2 ? 16 : s.length() <= 5 ? 11 : 8));
            c.drawText(s, x, y - (text.descent() + text.ascent()) / 2, text);
        }

        @Override
        public boolean onTouchEvent(MotionEvent e) {
            float x = e.getX(), y = e.getY();
            switch (e.getActionMasked()) {
                case MotionEvent.ACTION_DOWN: {
                    Binding hit = null;
                    for (Binding b : bindings) {   // the topmost (last drawn) first
                        float bx = b.x * getWidth(), by = b.y * getHeight();
                        if (Math.hypot(x - bx, y - by) <= Math.max(point, b.stick ? b.r * side() : 0)) hit = b;
                    }
                    select(hit);
                    dragged = hit;
                    if (hit != null) {
                        dx = x - hit.x * getWidth();
                        dy = y - hit.y * getHeight();
                    }
                    return true;
                }
                case MotionEvent.ACTION_MOVE:
                    if (dragged != null && getWidth() > 0 && getHeight() > 0) {
                        dragged.x = clamp((x - dx) / getWidth());
                        dragged.y = clamp((y - dy) / getHeight());
                        invalidate();
                    }
                    return true;
                case MotionEvent.ACTION_UP:
                case MotionEvent.ACTION_CANCEL:
                    dragged = null;
                    return true;
                default:
                    return true;
            }
        }
    }
}

package io.github.jimbambuli.apkstarter;

import android.app.Activity;
import android.content.Context;
import android.view.InputDevice;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.widget.TextView;

import com.google.android.material.dialog.MaterialAlertDialogBuilder;

import java.util.function.Consumer;

/** The key, key combination or mouse side button that is Back in every app (the runtime's app config "backkey" of the
 *  starter): a KeyEvent name without KEYCODE_ after its modifiers (CTRL+ALT+SHIFT+META+), e.g. ALT+DPAD_LEFT, or the mouse's
 *  BUTTON_BACK, BUTTON_FORWARD. */
final class BackKey {
    private BackKey() {
    }

    /** What the user sees for a key: «Alt + DPAD_LEFT», the mouse's side buttons by name, «none». */
    static String label(Context c, String key) {
        if (key == null) return c.getString(R.string.back_key_none);
        if (key.equals("BUTTON_BACK")) return c.getString(R.string.mouse_back);
        if (key.equals("BUTTON_FORWARD")) return c.getString(R.string.mouse_forward);
        StringBuilder b = new StringBuilder();
        for (String part : key.split("\\+")) {
            if (b.length() > 0) b.append(" + ");
            b.append(switch (part) {
                case "CTRL" -> "Ctrl";
                case "ALT" -> "Alt";
                case "SHIFT" -> "Shift";
                case "META" -> "Meta";
                default -> part;
            });
        }
        return b.toString();
    }

    /** Asks for the next key, key combination or mouse side button; chosen gets it, or null when the user removes it. */
    static void ask(Activity a, String current, Consumer<String> chosen) {
        TextView text = new TextView(a);
        text.setText(a.getString(R.string.back_key_press) + "\n\n" + label(a, current));
        int p = Math.round(24 * a.getResources().getDisplayMetrics().density);
        text.setPadding(p, p / 3, p, 0);
        String[] pressed = {current};
        androidx.appcompat.app.AlertDialog d = new MaterialAlertDialogBuilder(a).setTitle(R.string.back)
                .setView(text)
                .setNeutralButton(R.string.back_key_remove, (x, w) -> chosen.accept(null))
                .setNegativeButton(android.R.string.cancel, null)
                .setPositiveButton(android.R.string.ok, (x, w) -> chosen.accept(pressed[0]))
                .create();
        // every key goes to the question, Back and Escape too (they may be the choice); the buttons are clicked with the mouse
        d.setOnKeyListener((x, code, e) -> {
            if (e.getAction() != KeyEvent.ACTION_DOWN || KeyEvent.isModifierKey(code)) return true;
            String key = of(e);
            if (key != null) {
                pressed[0] = key;
                text.setText(a.getString(R.string.back_key_press) + "\n\n" + label(a, key));
            }
            return true;
        });
        d.show();
        // a mouse's side buttons: the button itself (its press, a pointer event of the window), not only the key Android makes
        // of it. Back is the window's back callback (predictive back takes KEYCODE_BACK before the views): the mouse's
        // button when it was just pressed, else the Back key
        long[] mouseBack = {0};
        d.getWindow().getDecorView().setOnGenericMotionListener((v, e) -> {
            if (e.getActionMasked() != MotionEvent.ACTION_BUTTON_PRESS) return false;
            if (e.getActionButton() == MotionEvent.BUTTON_BACK) mouseBack[0] = e.getEventTime();
            return e.getActionButton() == MotionEvent.BUTTON_BACK || e.getActionButton() == MotionEvent.BUTTON_FORWARD;
        });
        d.getOnBackInvokedDispatcher().registerOnBackInvokedCallback(android.window.OnBackInvokedDispatcher.PRIORITY_OVERLAY, () -> {
            boolean mouse = android.os.SystemClock.uptimeMillis() - mouseBack[0] < 2000;
            pressed[0] = mouse ? "BUTTON_BACK" : "BACK";
            text.setText(a.getString(R.string.back_key_press) + "\n\n" + label(a, pressed[0]));
        });
    }

    /** The name of a pressed key with its modifiers; the Back and Forward keys a mouse sends are its side buttons. */
    private static String of(KeyEvent e) {
        int code = e.getKeyCode();
        if ((e.getSource() & InputDevice.SOURCE_MOUSE) == InputDevice.SOURCE_MOUSE) {
            if (code == KeyEvent.KEYCODE_BACK) return "BUTTON_BACK";
            if (code == KeyEvent.KEYCODE_FORWARD) return "BUTTON_FORWARD";
        }
        String name = KeyEvent.keyCodeToString(code);
        if (!name.startsWith("KEYCODE_")) return null;      // a number: a key Android has no name for
        StringBuilder b = new StringBuilder();
        if (e.isCtrlPressed()) b.append("CTRL+");
        if (e.isAltPressed()) b.append("ALT+");
        if (e.isShiftPressed()) b.append("SHIFT+");
        if (e.isMetaPressed()) b.append("META+");
        return b.append(name.substring("KEYCODE_".length())).toString();
    }
}

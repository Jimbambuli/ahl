package io.github.jimbambuli.ahl.settings;

import android.app.Activity;
import android.content.Context;
import android.view.KeyEvent;
import android.widget.TextView;

import com.google.android.material.dialog.MaterialAlertDialogBuilder;

import java.util.function.Consumer;

/** The keyboard shortcut that is Back in every app (the runtime's app config "backkey" of the starter: one of AOSP's custom
 *  input gestures): a KeyEvent name without KEYCODE_ after its modifiers (CTRL+ALT+SHIFT+META+), e.g. ALT+DPAD_LEFT. The
 *  mouse's back side button is Back without a setting (AOSP's input reader). */
final class BackKey {
    private BackKey() {
    }

    /** What the user sees for a key: «Alt + DPAD_LEFT», «none». */
    static String label(Context c, String key) {
        if (key == null) return c.getString(R.string.back_key_none);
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

    /** Asks for the next key or key combination; chosen gets it, or null when the user removes it. Back closes the question
     *  (a system key, never a shortcut). */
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
        // every other key goes to the question, Escape too (it may be the choice); the buttons are clicked with the mouse
        d.setOnKeyListener((x, code, e) -> {
            if (code == KeyEvent.KEYCODE_BACK) return false;
            if (e.getAction() != KeyEvent.ACTION_DOWN || KeyEvent.isModifierKey(code)) return true;
            String key = of(e);
            if (key != null) {
                pressed[0] = key;
                text.setText(a.getString(R.string.back_key_press) + "\n\n" + label(a, key));
            }
            return true;
        });
        d.show();
    }

    /** The name of a pressed key with its modifiers, null for one Android has no name for. */
    private static String of(KeyEvent e) {
        String name = KeyEvent.keyCodeToString(e.getKeyCode());
        if (!name.startsWith("KEYCODE_")) return null;
        StringBuilder b = new StringBuilder();
        if (e.isCtrlPressed()) b.append("CTRL+");
        if (e.isAltPressed()) b.append("ALT+");
        if (e.isShiftPressed()) b.append("SHIFT+");
        if (e.isMetaPressed()) b.append("META+");
        return b.append(name.substring("KEYCODE_".length())).toString();
    }
}

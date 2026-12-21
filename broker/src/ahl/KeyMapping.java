package ahl;

import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * The key mapping of an app (R71, as Waydroid's and BlueStacks' key mapping): keys of the desktop's keyboard and a game
 * controller's buttons and sticks are fingers on the app's window, at the places the user set in the editor (AHL Settings'
 * KeymapActivity over the app's window, F12). AppConfig "keymap" 1: on (AHL Settings, the app's page); "keys": the bindings,
 * entries apart by "/", each KIND:WHAT@X,Y[,R] with places in parts of the window (0 .. 1 from its left and top) and R a
 * radius in parts of its shorter side:
 *   tap:KEY@X,Y                    a finger there while the key is held (a KeyEvent name without KEYCODE_: SPACE, BUTTON_A)
 *   stick:UP,LEFT,DOWN,RIGHT@X,Y,R  a stick of four keys: a finger down at X,Y and out by R the way the keys held point
 *   stick:LEFT@X,Y,R, stick:RIGHT@X,Y,R  a controller's left stick (AXIS_X, AXIS_Y) or right stick (AXIS_Z, AXIS_RZ) likewise
 * The bridge hears them as numbers ("keymap ID on t KEYCODE X Y", "s UP LEFT DOWN RIGHT X Y R", "a AXIS AXIS X Y R", places in
 * 1/10000) and hands them to the input library (vendor/ahl/input), which makes the fingers.
 */
final class KeyMapping {
    private KeyMapping() {}

    static final int MOST = 32;   // bindings of an app
    private static final String PART = "(?:0(?:\\.[0-9]{1,4})?|1(?:\\.0{1,4})?)";
    private static final Pattern ENTRY = Pattern.compile("(tap|stick):([A-Z0-9_]+(?:,[A-Z0-9_]+){0,3})@(" + PART + "),(" + PART + ")(?:,(" + PART + "))?");

    /** the bridge's numbers of the bindings ("" none); IllegalArgumentException: not a value of "keys" */
    static String numbers(String keys) {
        if (keys == null || keys.isEmpty()) return "";
        String[] entries = keys.split("/", -1);
        if (entries.length > MOST) throw new IllegalArgumentException("keys: at most " + MOST + " bindings");
        StringBuilder b = new StringBuilder();
        for (String e : entries) {
            Matcher m = ENTRY.matcher(e);
            if (!m.matches()) throw new IllegalArgumentException("keys: " + e);
            String[] names = m.group(2).split(",");
            boolean tap = m.group(1).equals("tap"), radius = m.group(5) != null;
            String at = " " + part(m.group(3)) + " " + part(m.group(4)) + (radius ? " " + part(m.group(5)) : "");
            if (tap && names.length == 1 && !radius) b.append(" t ").append(code(names[0])).append(at);
            else if (!tap && names.length == 4 && radius)
                b.append(" s ").append(code(names[0])).append(' ').append(code(names[1])).append(' ').append(code(names[2])).append(' ').append(code(names[3])).append(at);
            else if (!tap && names.length == 1 && radius && names[0].equals("LEFT"))
                b.append(" a ").append(android.view.MotionEvent.AXIS_X).append(' ').append(android.view.MotionEvent.AXIS_Y).append(at);
            else if (!tap && names.length == 1 && radius && names[0].equals("RIGHT"))
                b.append(" a ").append(android.view.MotionEvent.AXIS_Z).append(' ').append(android.view.MotionEvent.AXIS_RZ).append(at);
            else throw new IllegalArgumentException("keys: " + e);
        }
        return b.substring(1);
    }

    private static int code(String name) {
        int c = android.view.KeyEvent.keyCodeFromString("KEYCODE_" + name);
        if (c == android.view.KeyEvent.KEYCODE_UNKNOWN) throw new IllegalArgumentException("keys: no key " + name);
        return c;
    }

    private static long part(String v) { return Math.round(Double.parseDouble(v) * 10000); }
}

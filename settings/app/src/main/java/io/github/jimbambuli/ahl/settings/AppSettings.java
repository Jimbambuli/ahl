package io.github.jimbambuli.ahl.settings;

/** One app's settings; null fields mean not known or default (bar: none chosen; backKey: none, else a KeyEvent name without KEYCODE_ after its modifiers; window: no window of its own). gestures turn the mouse shortcuts into touch gestures. computer: may reach the computer's own services (null: there is no such choice). */
record AppSettings(boolean mouseAsTouch, boolean gestures, Boolean menuEntry, boolean preparing, String bar, boolean backSwipe,
                   String backKey, boolean fullscreen, boolean remember, boolean place, Window window,
                   Boolean computer) {
    /** The app's next window, {width, height} in the screen's pixels; sized: the desktop leaves the size to it, placed: it opens it where it was. */
    record Window(int[] start, int[] least, int[] most, int[] screen, boolean sized, boolean placed) {
    }

    /** The window bar's values (the runtime's app config "bar"): with Back, from the system, + navigation bar. */
    static final String[] BARS = {"back", "system", "nav"};
    static final int[] BAR_LABELS = {R.string.bar_back, R.string.bar_system, R.string.bar_nav};
}

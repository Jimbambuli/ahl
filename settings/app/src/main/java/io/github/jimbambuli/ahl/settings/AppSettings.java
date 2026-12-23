package io.github.jimbambuli.ahl.settings;

/** One app's settings; null fields mean not known or default (bar: none chosen; backKey: none, else a KeyEvent name without KEYCODE_ after its modifiers; window: null = desktop window). gestures turn the mouse shortcuts into touch gestures. */
record AppSettings(boolean mouseAsTouch, boolean gestures, Boolean menuEntry, boolean preparing, String bar, boolean backSwipe,
                   String backKey, String window, boolean fullscreen, boolean remember, boolean place) {
    /** The window's modes (the runtime's app config "window"): a phone's screen upright or across, a tablet's across or upright. */
    static final String[] WINDOWS = {"phone", "phone-land", "tablet", "tablet-port"};
    static final int[] WINDOW_LABELS = {R.string.window_phone, R.string.window_phone_land, R.string.window_tablet, R.string.window_tablet_port};
    /** The window bar's values (the runtime's app config "bar"): with Back, from the system, + navigation bar. */
    static final String[] BARS = {"back", "system", "nav"};
    static final int[] BAR_LABELS = {R.string.bar_back, R.string.bar_system, R.string.bar_nav};
}

package io.github.jimbambuli.ahl.settings;

/** The settings of one app; gestures: the mouse's shortcuts are touch gestures (Ctrl + wheel: two fingers around the pointer,
 *  the runtime's app config "gestures", on unless "0"); keymap: the key mapping is on (keys and controller buttons as fingers,
 *  the runtime's "keymap", its bindings "keys": KeymapActivity); menuEntry null: not known; bar: the window bar (back, system, nav), null: none chosen (the
 *  app: the one of all apps; the starter: the default of all apps, system). backSwipe, backKey: what else is Back, the starter's
 *  setting for all apps (backSwipe: the swipe from a window's edge; backKey null: none, else a keyboard shortcut, a KeyEvent
 *  name without KEYCODE_ after its modifiers). window: the window's mode (a phone's or a tablet's screen, WINDOWS), null: a
 *  window of the desktop; fullscreen: it starts fullscreen; remember: its window's size and fullscreen are kept; place: its
 *  window's place is kept (the runtime does it under KDE only). */
record AppSettings(boolean mouseAsTouch, boolean gestures, boolean keymap, Boolean menuEntry, boolean preparing, String bar, boolean backSwipe,
                   String backKey, String window, boolean fullscreen, boolean remember, boolean place) {
    /** The window's modes (the runtime's app config "window"): a phone's screen upright or across, a tablet's across or upright. */
    static final String[] WINDOWS = {"phone", "phone-land", "tablet", "tablet-port"};
    static final int[] WINDOW_LABELS = {R.string.window_phone, R.string.window_phone_land, R.string.window_tablet, R.string.window_tablet_port};
    /** The window bar's values (the runtime's app config "bar"): with Back, from the system, + navigation bar. */
    static final String[] BARS = {"back", "system", "nav"};
    static final int[] BAR_LABELS = {R.string.bar_back, R.string.bar_system, R.string.bar_nav};
}

package io.github.jimbambuli.ahl.settings;

/** The settings of one app; gestures: the mouse's shortcuts are touch gestures (Ctrl + wheel: two fingers around the pointer,
 *  the runtime's app config "gestures", on unless "0"); menuEntry null: not known; bar: the window bar (back, system, nav), null: none chosen (the
 *  app: the one of all apps; the starter: the default of all apps, back). backSwipe, backKey: what else is Back, the starter's
 *  setting for all apps (backSwipe: the swipe from a window's edge; backKey null: none, else a keyboard shortcut, a KeyEvent
 *  name without KEYCODE_ after its modifiers). */
record AppSettings(int sdk, boolean mouseAsTouch, boolean gestures, Boolean menuEntry, boolean preparing, String bar, boolean backSwipe,
                   String backKey) {
    /** The window bar's values (the runtime's app config "bar"): with Back, from the system, + navigation bar. */
    static final String[] BARS = {"back", "system", "nav"};
    static final int[] BAR_LABELS = {R.string.bar_back, R.string.bar_system, R.string.bar_nav};
    /** The Android versions (SDK levels) an app can be pinned to; 0 = the system's own. */
    static final int[] SDK_CHOICES = {36, 35, 34};
}

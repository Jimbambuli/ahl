package io.github.jimbambuli.apkstarter;

/** The settings of one app; menuEntry null: not known; bar: the window bar (back, system, nav, aosp), null: none chosen (the
 *  app: the one of all apps; the starter: the default of all apps, back). backSwipe, backKey: what else is Back, the starter's
 *  setting for all apps (backKey null: none; else a KeyEvent name without KEYCODE_ after its modifiers, or BUTTON_BACK,
 *  BUTTON_FORWARD of the mouse). */
record AppSettings(int sdk, boolean mouseAsTouch, Boolean menuEntry, boolean preparing, String bar, boolean backSwipe,
                   String backKey) {
    /** The window bar's values (the runtime's app config "bar"): with Back, from the system, + navigation bar, AOSP's
     *  caption (its desktop mode's header). */
    static final String[] BARS = {"back", "system", "nav", "aosp"};
    static final int[] BAR_LABELS = {R.string.bar_back, R.string.bar_system, R.string.bar_nav, R.string.bar_aosp};
    /** The Android versions (SDK levels) an app can be pinned to; 0 = the system's own. */
    static final int[] SDK_CHOICES = {36, 35, 34};
}

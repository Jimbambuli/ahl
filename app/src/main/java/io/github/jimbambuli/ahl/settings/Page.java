package io.github.jimbambuli.ahl.settings;

import android.view.View;
import android.view.ViewGroup;

/** A page of AHL Settings in the window's right pane (MainActivity): a section's page, or one opened from it (an app's
 *  details over Apps). Made each time it is shown; what it keeps lives in the system (the broker, Android's settings). */
abstract class Page {
    final MainActivity a;

    Page(MainActivity activity) {
        a = activity;
    }

    /** Its title in the pane's head. */
    abstract CharSequence title();

    /** The id of its views' root (R.id.shown_PAGE), by which tests know the page shown. */
    abstract int id();

    /** Its views (the pane's whole height; a page scrolls itself). */
    abstract View create(ViewGroup parent);

    /** The window is shown again (the user may have changed something on one of Android's pages). */
    void resumed() {
    }

    /** It is no more shown. */
    void gone() {
    }

    /** The installed apps changed (installed, removed, updated). */
    void packagesChanged() {
    }
}

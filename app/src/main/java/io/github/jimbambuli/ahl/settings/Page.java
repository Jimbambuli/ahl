package io.github.jimbambuli.ahl.settings;

import android.view.View;
import android.view.ViewGroup;

/** A page in the right pane; rebuilt each time it is shown, its state lives in the system. */
abstract class Page {
    final MainActivity a;

    Page(MainActivity activity) {
        a = activity;
    }

    abstract CharSequence title();

    /** The id of its views' root (R.id.shown_PAGE), by which tests know the page shown. */
    abstract int id();

    abstract View create(ViewGroup parent);

    void resumed() {
    }

    void gone() {
    }

    void packagesChanged() {
    }

    /** Why AHL runs now (Quit), a line each. */
    void running(String why) {
    }
}

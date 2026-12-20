package io.github.jimbambuli.ahl.settings;

import android.content.Intent;
import android.provider.Settings;
import android.view.View;
import android.view.ViewGroup;
import android.widget.LinearLayout;

import androidx.core.widget.NestedScrollView;

import java.text.Collator;
import java.util.ArrayList;
import java.util.List;

/** The page Input and gestures: the mouse's and touchpad's gestures (R28) and their setting for each app, Back for all
 *  apps (the swipe from a window's edge, a keyboard shortcut), Android's pages of the keyboards. */
final class InputPage extends Page {
    private LinearLayout perApp, back;

    InputPage(MainActivity activity) {
        super(activity);
    }

    @Override
    int id() {
        return R.id.shown_input;
    }

    @Override
    CharSequence title() {
        return a.getString(R.string.page_input);
    }

    @Override
    View create(ViewGroup parent) {
        NestedScrollView page = Ui.page(a);
        LinearLayout column = Ui.column(page);
        Ui.heading(column, R.string.input_gestures);
        LinearLayout gestures = Ui.card(column);
        Ui.note(gestures, a.getString(R.string.input_gestures_text));
        Ui.heading(column, R.string.mouse_gestures);
        perApp = Ui.card(column);
        Ui.note(perApp, a.getString(R.string.loading));
        Ui.heading(column, R.string.back);
        back = Ui.card(column);
        Ui.note(back, a.getString(R.string.loading));
        Ui.heading(column, R.string.input_keyboard);
        LinearLayout keyboard = Ui.card(column);
        Ui.note(keyboard, a.getString(R.string.input_keyboard_text));
        Ui.android(a, keyboard, R.id.aosp_physical_keyboard, a.getString(R.string.input_physical_keyboard), null,
                new Intent(Settings.ACTION_HARD_KEYBOARD_SETTINGS));
        Ui.android(a, keyboard, R.id.aosp_onscreen_keyboard, a.getString(R.string.input_onscreen_keyboard), null,
                new Intent(Settings.ACTION_INPUT_METHOD_SETTINGS));
        load();
        return page;
    }

    @Override
    void packagesChanged() {
        load();
    }

    private void load() {
        MainActivity.config.execute(() -> {
            List<Apps.App> apps = new ArrayList<>(Apps.load(a));
            Collator byName = Collator.getInstance();
            apps.sort((x, y) -> byName.compare(x.label(), y.label()));
            List<AppSettings> each = new ArrayList<>();
            for (Apps.App x : apps) each.add(a.settings.get(x.pkg()));
            AppSettings own = a.settings.get(a.getPackageName());
            a.ui.post(() -> {
                if (a.isDestroyed() || a.page() != this) return;
                perApp.removeAllViews();
                boolean any = false;
                for (int i = 0; i < apps.size(); i++) {
                    AppSettings s = each.get(i);
                    if (s == null) continue;
                    String pkg = apps.get(i).pkg();
                    Ui.toggle(perApp, apps.get(i).label(), null, s.gestures(), on ->
                            MainActivity.config.execute(() -> a.settings.put(pkg, "gestures", on ? null : "0")));
                    any = true;
                }
                if (!any) Ui.note(perApp, a.getString(apps.isEmpty() ? R.string.no_apps : R.string.not_here));
                back.removeAllViews();
                if (own == null) {
                    Ui.note(back, a.getString(R.string.not_here));
                    return;
                }
                backSettings(own);
            });
        });
    }

    /** Back of all apps (the starter's own settings): the swipe from a window's edge and a keyboard shortcut; the mouse's
     *  back side button always is. The runtime tells the desktop's side of the windows at once. */
    private void backSettings(AppSettings own) {
        ((View) Ui.toggle(back, a.getString(R.string.back_swipe), null, own.backSwipe(), on ->
                MainActivity.config.execute(() -> a.settings.put(a.getPackageName(), "backswipe", on ? "1" : null)))
                .getParent()).setId(R.id.back_swipe);
        Ui.next(back, R.id.back_key, a.getString(R.string.back_key_title), BackKey.label(a, own.backKey()), v ->
                BackKey.ask(a, own.backKey(), chosen -> MainActivity.config.execute(() -> {
                    boolean ok = a.settings.set(a.getPackageName(), "backkey", chosen);
                    a.ui.post(() -> {
                        if (a.isDestroyed()) return;
                        if (!ok) android.widget.Toast.makeText(a, R.string.back_key_taken, android.widget.Toast.LENGTH_LONG).show();
                        load();
                    });
                })));
        Ui.note(back, a.getString(R.string.back_side_button));
    }
}

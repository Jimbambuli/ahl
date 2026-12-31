package io.github.jimbambuli.ahl.settings;

import android.view.KeyEvent;
import android.view.LayoutInflater;
import android.view.View;
import android.widget.EditText;
import android.widget.TextView;

import androidx.appcompat.app.AlertDialog;

import com.google.android.material.dialog.MaterialAlertDialogBuilder;

import java.util.ArrayList;
import java.util.List;
import java.util.Set;
import java.util.function.Consumer;

/** The dialog that chooses an app: a search field, below it an entry of its own (or none), the running apps, then the others, both by name. */
final class AppPicker {
    private final MainActivity a;
    private final Apps.App top;   // or null
    private final List<Apps.App> apps;   // by name
    private final Set<String> running;
    private final Consumer<String> taken;
    private final AppList list;
    private final TextView empty;
    private final AlertDialog dialog;
    private Apps.App first;   // of those the search found

    /** Shows the dialog; taken gets the package. */
    static void show(MainActivity a, Apps.App top, List<Apps.App> apps, Set<String> running, String chosen, Consumer<String> taken) {
        new AppPicker(a, top, apps, running, chosen, taken);
    }

    private AppPicker(MainActivity a, Apps.App top, List<Apps.App> apps, Set<String> running, String chosen, Consumer<String> taken) {
        this.a = a;
        this.top = top;
        this.apps = new ArrayList<>(apps);
        this.apps.sort(AppList.byName());
        this.running = running;
        this.taken = taken;
        View v = LayoutInflater.from(a).inflate(R.layout.dialog_apps, null);
        empty = v.findViewById(R.id.empty);
        list = new AppList(a, false, chosen, this::take);
        list.in(v.findViewById(R.id.list));
        EditText search = v.findViewById(R.id.search);
        AppList.watch(search, this::find);
        search.setOnEditorActionListener((t, action, key) -> {
            // Enter comes with its press and its release: at the release, else the page below gets that
            if ((key == null || key.getAction() == KeyEvent.ACTION_UP) && first != null) take(first);
            return true;
        });
        find("");
        dialog = new MaterialAlertDialogBuilder(a).setTitle(R.string.perf_app).setView(v).setNegativeButton(android.R.string.cancel, null).create();
        dialog.setOnDismissListener(d -> a.picker = null);
        dialog.show();
        a.picker = v;
        search.requestFocus();
        // the dialog keeps its height while the search shortens the list
        View box = (View) empty.getParent();
        box.post(() -> box.setMinimumHeight(box.getHeight()));
    }

    private void find(String text) {
        String query = AppList.plain(text);
        List<Object> rows = new ArrayList<>();
        first = null;
        if (top != null && AppList.matches(top, query)) {
            rows.add(top);
            if (!query.isEmpty()) first = top;
        }
        for (boolean runs : new boolean[]{true, false}) {
            boolean any = false;
            for (Apps.App x : apps) {
                if (running.contains(x.pkg()) != runs || !AppList.matches(x, query)) continue;
                if (!any) rows.add(a.getString(runs ? R.string.perf_running : R.string.perf_others));
                any = true;
                rows.add(x);
                if (first == null && !query.isEmpty()) first = x;
            }
        }
        list.set(rows);
        empty.setVisibility(rows.isEmpty() ? View.VISIBLE : View.GONE);
    }

    private void take(Apps.App x) {
        dialog.dismiss();
        taken.accept(x.pkg());
    }
}

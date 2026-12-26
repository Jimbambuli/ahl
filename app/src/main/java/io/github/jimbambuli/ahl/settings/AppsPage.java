package io.github.jimbambuli.ahl.settings;

import android.text.Editable;
import android.text.TextWatcher;
import android.view.LayoutInflater;
import android.view.MenuItem;
import android.view.View;
import android.view.ViewGroup;
import android.widget.EditText;
import android.widget.ImageView;
import android.widget.PopupMenu;
import android.widget.TextView;

import androidx.annotation.NonNull;
import androidx.recyclerview.widget.LinearLayoutManager;
import androidx.recyclerview.widget.RecyclerView;

import java.text.Collator;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.Locale;

final class AppsPage extends Page {
    private static final int SORT_NAME = 0, SORT_STARTED = 1, SORT_INSTALLED = 2, SORT_SIZE = 3;
    private final Adapter adapter = new Adapter();
    private TextView empty;
    private View getApps;
    private boolean aurora;  // Aurora Store installed: no button to get it
    private List<Apps.App> all = List.of();
    private String query = "";
    private int sort;
    private boolean alive;

    AppsPage(MainActivity activity) {
        super(activity);
        sort = Math.max(0, Math.min(SORT_SIZE, a.remembered().getInt("sort", SORT_NAME)));
    }

    @Override
    int id() {
        return R.id.shown_apps;
    }

    @Override
    CharSequence title() {
        return a.getString(R.string.page_apps);
    }

    @Override
    View create(ViewGroup parent) {
        alive = true;
        View v = LayoutInflater.from(a).inflate(R.layout.page_apps, parent, false);
        RecyclerView list = v.findViewById(R.id.list);
        list.setLayoutManager(new LinearLayoutManager(a));
        list.setAdapter(adapter);
        empty = v.findViewById(R.id.empty);
        EditText search = v.findViewById(R.id.search);
        search.setText(query);
        search.addTextChangedListener(new TextWatcher() {
            @Override
            public void beforeTextChanged(CharSequence s, int x, int y, int z) {
            }

            @Override
            public void onTextChanged(CharSequence s, int x, int y, int z) {
            }

            @Override
            public void afterTextChanged(Editable s) {
                query = s.toString().trim().toLowerCase(Locale.ROOT);
                show();
            }
        });
        v.findViewById(R.id.fab).setOnClickListener(x -> a.pickApks());
        v.findViewById(R.id.sort_button).setOnClickListener(this::sortMenu);
        getApps = v.findViewById(R.id.get_apps_row);
        v.findViewById(R.id.get_apps).setOnClickListener(x ->
                a.confirmSetup(R.string.setup_aurora_q, R.string.setup_aurora_text, "Aurora Store", false));
        show();
        reload();
        return v;
    }

    @Override
    void resumed() {
        reload();
    }

    @Override
    void packagesChanged() {
        reload();
    }

    @Override
    void gone() {
        alive = false;
    }

    private void reload() {
        MainActivity.work.execute(() -> {
            List<Apps.App> apps = Apps.load(a);
            boolean store = Apps.installed(a, Setup.AURORA);
            a.ui.post(() -> {
                if (a.isDestroyed()) return;
                all = apps;
                aurora = store;
                if (alive) show();
            });
        });
    }

    static void reopen(MainActivity a, String pkg) {
        MainActivity.work.execute(() -> {
            Apps.App found = null;
            for (Apps.App x : Apps.load(a)) if (x.pkg().equals(pkg)) found = x;
            Apps.App app = found;
            a.ui.post(() -> {
                if (a.isDestroyed() || app == null || !(a.page() instanceof AppsPage)) return;
                a.push(new AppDetailPage(a, app));
            });
        });
    }

    private void show() {
        if (empty == null) return;
        getApps.setVisibility(aurora ? View.GONE : View.VISIBLE);
        List<Apps.App> shown = new ArrayList<>();
        for (Apps.App x : all) {
            if (query.isEmpty() || x.label().toLowerCase(Locale.ROOT).contains(query) || x.pkg().contains(query)) shown.add(x);
        }
        Collator byName = Collator.getInstance();
        Comparator<Apps.App> name = (x, y) -> byName.compare(x.label(), y.label());
        shown.sort(switch (sort) {
            case SORT_INSTALLED -> Comparator.comparingLong((Apps.App x) -> -x.info().lastUpdateTime).thenComparing(name);
            case SORT_STARTED -> Comparator.comparingLong((Apps.App x) -> -x.lastStarted()).thenComparing(name);
            case SORT_SIZE -> Comparator.comparingLong((Apps.App x) -> -Math.max(0, x.size())).thenComparing(name);
            default -> name;
        });
        adapter.set(shown);
        boolean none = all.size() == 1 && all.get(0).pkg().equals(a.getPackageName());  // only AHL Settings itself
        empty.setVisibility(shown.isEmpty() || none ? View.VISIBLE : View.GONE);
        empty.setPadding(empty.getPaddingLeft(), Ui.dp(a, shown.isEmpty() ? 24 : 96), empty.getPaddingRight(), empty.getPaddingBottom());
        empty.setText(all.isEmpty() || none ? a.getString(R.string.empty) + "\n\n" + a.getString(R.string.empty_drop)
                : a.getString(R.string.no_match));
    }

    private void sortMenu(View anchor) {
        PopupMenu m = new PopupMenu(a, anchor);
        m.inflate(R.menu.sort);
        int[] ids = {R.id.sort_name, R.id.sort_started, R.id.sort_installed, R.id.sort_size};
        m.getMenu().findItem(ids[sort]).setChecked(true);
        m.setOnMenuItemClickListener(this::onSort);
        m.show();
    }

    private boolean onSort(MenuItem item) {
        int id = item.getItemId();
        sort = id == R.id.sort_started ? SORT_STARTED : id == R.id.sort_installed ? SORT_INSTALLED
                : id == R.id.sort_size ? SORT_SIZE : SORT_NAME;
        a.remembered().edit().putInt("sort", sort).apply();
        show();
        return true;
    }

    private void select(Apps.App app) {
        a.push(new AppDetailPage(a, app));
    }

    private final class Adapter extends RecyclerView.Adapter<Adapter.Row> {
        private List<Apps.App> apps = List.of();

        void set(List<Apps.App> list) {
            apps = list;
            notifyDataSetChanged();
        }

        @NonNull
        @Override
        public Row onCreateViewHolder(@NonNull ViewGroup parent, int type) {
            return new Row(LayoutInflater.from(parent.getContext()).inflate(R.layout.item_app, parent, false));
        }

        @Override
        public void onBindViewHolder(@NonNull Row r, int pos) {
            Apps.App x = apps.get(pos);
            r.icon.setImageDrawable(x.icon());
            r.label.setText(x.label());
            r.sub.setText(x.info().versionName == null ? x.pkg() : x.info().versionName);
            r.itemView.setOnClickListener(v -> select(x));
            AppDrag.from(r.itemView, a, x, r.icon);
        }

        @Override
        public int getItemCount() {
            return apps.size();
        }

        final class Row extends RecyclerView.ViewHolder {
            final ImageView icon;
            final TextView label, sub;

            Row(View v) {
                super(v);
                icon = v.findViewById(R.id.icon);
                label = v.findViewById(R.id.label);
                sub = v.findViewById(R.id.sub);
            }
        }
    }
}

package io.github.jimbambuli.ahl.settings;

import android.app.usage.StorageStats;
import android.os.Environment;
import android.os.StatFs;
import android.text.format.Formatter;
import android.view.View;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import android.widget.LinearLayout;

import androidx.core.widget.NestedScrollView;

import com.google.android.material.checkbox.MaterialCheckBox;
import com.google.android.material.dialog.MaterialAlertDialogBuilder;

import java.text.Collator;
import java.util.ArrayList;
import java.util.List;

final class StoragePage extends Page {
    private LinearLayout used, cache, list, backup, remove;

    private record Row(Apps.App app, StorageStats stats) {
    }

    StoragePage(MainActivity activity) {
        super(activity);
    }

    @Override
    int id() {
        return R.id.shown_storage;
    }

    @Override
    CharSequence title() {
        return a.getString(R.string.page_storage);
    }

    @Override
    View create(ViewGroup parent) {
        NestedScrollView page = Ui.page(a);
        LinearLayout column = Ui.column(page);
        Ui.heading(column, R.string.storage_used);
        used = Ui.card(column);
        Ui.note(used, a.getString(R.string.loading));
        Ui.heading(column, R.string.storage_cache);
        cache = Ui.card(column);
        Ui.heading(column, R.string.storage_apps);
        list = Ui.card(column);
        Ui.heading(column, R.string.storage_backup);
        backup = Ui.card(column);
        Ui.heading(column, R.string.remove_ahl);
        remove = Ui.card(column);
        load();
        return page;
    }

    @Override
    void resumed() {
        load();
    }

    @Override
    void packagesChanged() {
        load();
    }

    static String values(android.content.Context c, long app, long data, long cache) {
        return c.getString(R.string.storage_values, Formatter.formatShortFileSize(c, app),
                Formatter.formatShortFileSize(c, data - cache), Formatter.formatShortFileSize(c, cache));
    }

    private void load() {
        MainActivity.work.execute(() -> {
            boolean access = Apps.usageAccess(a);
            List<Row> rows = new ArrayList<>();
            long app = 0, data = 0, cached = 0;
            for (Apps.App x : Apps.load(a)) {
                StorageStats s = access ? Apps.storage(a, x.pkg()) : null;
                rows.add(new Row(x, s));
                if (s != null) {
                    app += s.getAppBytes();
                    data += s.getDataBytes();
                    cached += s.getCacheBytes();
                }
            }
            Collator byName = Collator.getInstance();
            rows.sort((x, y) -> byName.compare(x.app().label(), y.app().label()));
            StatFs disk = new StatFs(Environment.getDataDirectory().getPath());
            long free = disk.getAvailableBytes(), total = disk.getTotalBytes();
            boolean haveAccess = access;
            long fApp = app, fData = data, fCache = cached;
            MainActivity.config.execute(() -> {
                String dir = a.settings.dataDir(a.getPackageName());
                android.os.Bundle last = a.settings.backup(a.getPackageName());
                a.ui.post(() -> {
                    if (a.isDestroyed() || a.page() != this) return;
                    show(rows, haveAccess, fApp, fData, fCache, free, total, dir, last);
                });
            });
        });
    }

    private void show(List<Row> rows, boolean access, long app, long data, long cached, long free, long total, String dir, android.os.Bundle last) {
        used.removeAllViews();
        Ui.fact(used, a.getString(R.string.storage_disk), a.getString(R.string.storage_disk_value,
                Formatter.formatShortFileSize(a, free), Formatter.formatShortFileSize(a, total)));
        if (access) Ui.fact(used, a.getString(R.string.storage_installed), values(a, app, data, cached)).setId(R.id.storage_total);
        else Ui.note(used, a.getString(R.string.storage_no_access));

        cache.removeAllViews();
        LinearLayout all = Ui.row(cache, a.getString(R.string.storage_clear_all),
                a.getString(R.string.storage_clear_all_text, Formatter.formatShortFileSize(a, cached)), null,
                v -> clear(rows, null));
        all.setId(R.id.clear_cache_all);
        all.setEnabled(access && cached > 0);
        all.setAlpha(access && cached > 0 ? 1f : 0.5f);
        if (!access || cached == 0) all.setClickable(false);
        Ui.next(cache, R.id.storage_world_cache, a.getString(R.string.trouble_clear), a.getString(R.string.storage_world_cache_text),
                v -> a.open(MainActivity.Section.TROUBLESHOOTING, true));

        list.removeAllViews();
        if (rows.isEmpty()) Ui.note(list, a.getString(R.string.storage_no_apps));
        int n = 0;
        for (Row r : rows) {
            String summary = r.stats() == null ? a.getString(R.string.unknown)
                    : values(a, r.stats().getAppBytes(), r.stats().getDataBytes(), r.stats().getCacheBytes());
            LinearLayout row = Ui.next(list, n++ == 0 ? R.id.storage_app_first : 0, r.app().label(), summary,
                    v -> a.push(new AppDetailPage(a, r.app())));
            row.setTag(r.app().pkg());
        }

        backup.removeAllViews();
        Backups.rows(a, backup, last, this::load);
        Ui.fact(backup, a.getString(R.string.storage_where), dir == null ? a.getString(R.string.unknown) : dir).setId(R.id.storage_data_dir);
        Ui.note(backup, a.getString(R.string.storage_backup_text));
        Ui.fact(backup, a.getString(R.string.storage_android_backup), a.getString(androidBackup(a)
                ? R.string.storage_android_backup_yes : R.string.storage_android_backup_no)).setId(R.id.storage_android_backup);
        Ui.note(backup, a.getString(R.string.storage_android_backup_text));
        remove.removeAllViews();
        Ui.next(remove, R.id.remove_ahl, a.getString(R.string.remove_ahl), a.getString(R.string.remove_ahl_hint), v -> uninstall());
    }

    private void uninstall() {
        MaterialCheckBox data = new MaterialCheckBox(a);
        data.setId(R.id.remove_ahl_data);
        data.setText(R.string.remove_ahl_data);
        FrameLayout room = new FrameLayout(a);
        room.setPadding(Ui.dp(a, 20), Ui.dp(a, 8), Ui.dp(a, 20), 0);
        room.addView(data);
        new MaterialAlertDialogBuilder(a).setTitle(R.string.remove_ahl).setMessage(R.string.remove_ahl_text).setView(room)
                .setNegativeButton(android.R.string.cancel, null)
                .setPositiveButton(R.string.remove_ahl_do, (d, w) -> {
                    boolean all = data.isChecked();
                    a.message(a.getString(R.string.quit_now));
                    MainActivity.config.execute(() -> {
                        if (!a.settings.uninstall(a.getPackageName(), all)) a.ui.post(() -> a.message(a.getString(R.string.quit_failed)));
                    });
                }).show();
    }

    static boolean androidBackup(MainActivity a) {
        try {
            Object b = Class.forName("android.os.ServiceManager").getMethod("getService", String.class).invoke(null, "backup");
            return b != null;
        } catch (ReflectiveOperationException | RuntimeException e) {
            return false;
        }
    }

    private void clear(List<Row> rows, String pkg) {
        a.message(a.getString(R.string.storage_clearing));
        MainActivity.work.execute(() -> {
            int n = 0;
            for (Row r : rows) {
                if (pkg != null && !r.app().pkg().equals(pkg)) continue;
                if (r.stats() != null && clearCache(a, r.app().pkg())) n++;
            }
            int done = n;
            a.ui.post(() -> {
                if (a.isDestroyed()) return;
                a.message(a.getString(R.string.storage_cleared, done));
                if (a.page() == this) load();
            });
        });
    }

    /** Clears an app's cache through the broker (deleteApplicationCacheFiles needs a signature permission); it answers at once, so the cache is polled until stable (5 s at most). true if it shrank. */
    static boolean clearCache(MainActivity a, String pkg) {
        StorageStats first = Apps.storage(a, pkg);
        if (first == null || !a.settings.clearCache(pkg)) return false;
        long last = -1;
        for (int i = 0; i < 17; i++) {
            android.os.SystemClock.sleep(300);
            StorageStats s = Apps.storage(a, pkg);
            if (s == null) return false;
            if (s.getCacheBytes() == last) break;
            last = s.getCacheBytes();
        }
        return last >= 0 && last < first.getCacheBytes();
    }
}

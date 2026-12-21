package io.github.jimbambuli.ahl.settings;

import android.app.usage.StorageStats;
import android.content.pm.PackageManager;
import android.os.Environment;
import android.os.StatFs;
import android.text.format.Formatter;
import android.view.View;
import android.view.ViewGroup;
import android.widget.LinearLayout;

import androidx.core.widget.NestedScrollView;

import java.text.Collator;
import java.util.ArrayList;
import java.util.List;

/** The page Storage and backup: the space the installed apps take (StorageStats, as App info shows it), clearing their caches,
 *  where AHL keeps their data and what Android's own backup is here. */
final class StoragePage extends Page {
    private LinearLayout used, cache, list, backup;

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

    /** The values as App info shows them: the data without its cache. */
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
                a.ui.post(() -> {
                    if (a.isDestroyed() || a.page() != this) return;
                    show(rows, haveAccess, fApp, fData, fCache, free, total, dir);
                });
            });
        });
    }

    private void show(List<Row> rows, boolean access, long app, long data, long cached, long free, long total, String dir) {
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
        Ui.fact(backup, a.getString(R.string.storage_where), dir == null ? a.getString(R.string.unknown) : dir).setId(R.id.storage_data_dir);
        Ui.note(backup, a.getString(R.string.storage_backup_text));
        Ui.fact(backup, a.getString(R.string.storage_android_backup), a.getString(androidBackup(a)
                ? R.string.storage_android_backup_yes : R.string.storage_android_backup_no)).setId(R.id.storage_android_backup);
        Ui.note(backup, a.getString(R.string.storage_android_backup_text));
    }

    /** Android's own backup (BackupManagerService, the service «backup») is part of this system. */
    static boolean androidBackup(MainActivity a) {
        try {
            Object b = Class.forName("android.os.ServiceManager").getMethod("getService", String.class).invoke(null, "backup");
            return b != null;
        } catch (ReflectiveOperationException | RuntimeException e) {
            return false;
        }
    }

    /** The cache of one app (pkg) or of all in rows (pkg null), then the page again. */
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

    /** Clears an app's cache as the storage page of AOSP Settings does (PackageManager.deleteApplicationCacheFiles, hidden;
     *  DELETE_CACHE_FILES): installd empties the app's cache directories. The call answers at once and the work follows, so the
     *  app's cache is read until it stays the same (at most 5 s); true if it shrank. */
    static boolean clearCache(android.content.Context c, String pkg) {
        StorageStats first = Apps.storage(c, pkg);
        if (first == null) return false;
        try {
            PackageManager.class.getMethod("deleteApplicationCacheFiles", String.class, Class.forName("android.content.pm.IPackageDataObserver"))
                    .invoke(c.getPackageManager(), pkg, null);
        } catch (ReflectiveOperationException | RuntimeException e) {
            android.util.Log.e("Storage", "deleteApplicationCacheFiles " + pkg, e);
            return false;
        }
        long last = -1;
        for (int i = 0; i < 17; i++) {
            android.os.SystemClock.sleep(300);
            StorageStats s = Apps.storage(c, pkg);
            if (s == null) return false;
            if (s.getCacheBytes() == last) break;
            last = s.getCacheBytes();
        }
        return last >= 0 && last < first.getCacheBytes();
    }
}

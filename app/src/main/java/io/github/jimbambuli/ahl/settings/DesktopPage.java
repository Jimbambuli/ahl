package io.github.jimbambuli.ahl.settings;

import android.content.Intent;
import android.database.ContentObserver;
import android.os.Bundle;
import android.provider.Settings;
import android.view.View;
import android.view.ViewGroup;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.core.widget.NestedScrollView;

import com.google.android.material.materialswitch.MaterialSwitch;
import com.google.android.material.slider.Slider;

import java.text.Collator;
import java.util.ArrayList;
import java.util.List;

final class DesktopPage extends Page {
    private LinearLayout menu, folders, splash, start;
    private TextView whyNow;
    private Slider time;
    private MaterialSwitch boot;
    private String why;
    private final ContentObserver changes;

    DesktopPage(MainActivity activity) {
        super(activity);
        changes = new ContentObserver(activity.ui) {
            @Override
            public void onChange(boolean self) {   // the start with the session and the time go together (the broker's AppConfig)
                MainActivity.config.execute(() -> {
                    String background = a.settings.background(a.getPackageName());
                    Boolean onBoot = a.settings.boot(a.getPackageName());
                    a.ui.post(() -> {
                        if (time != null && background != null && !time.isPressed()) BackgroundTime.show(time, background);
                        if (boot != null && onBoot != null) boot.setChecked(onBoot);
                    });
                });
            }
        };
    }

    @Override
    int id() {
        return R.id.shown_desktop;
    }

    @Override
    CharSequence title() {
        return a.getString(R.string.page_desktop);
    }

    @Override
    View create(ViewGroup parent) {
        NestedScrollView page = Ui.page(a);
        LinearLayout column = Ui.column(page);
        Ui.heading(column, R.string.desktop_menu);
        menu = Ui.card(column);
        Ui.note(menu, a.getString(R.string.loading));

        Ui.heading(column, R.string.desktop_files);
        LinearLayout files = Ui.card(column);
        Ui.fact(files, a.getString(R.string.desktop_apk_files), a.getString(R.string.desktop_apk_files_text));
        Ui.android(a, files, R.id.aosp_links, a.getString(R.string.desktop_links), a.getString(R.string.desktop_links_hint),
                new Intent("android.settings.MANAGE_DOMAIN_URLS"));

        Ui.heading(column, R.string.folders);
        folders = Ui.card(column);
        Ui.note(folders, a.getString(R.string.loading));

        Ui.heading(column, R.string.notifications);
        LinearLayout notes = Ui.card(column);
        Ui.note(notes, a.getString(R.string.desktop_notifications_text));
        Ui.android(a, notes, R.id.aosp_notifications, a.getString(R.string.notifications), null,
                new Intent("android.settings.NOTIFICATION_SETTINGS"));

        Ui.heading(column, R.string.splash_heading);
        splash = Ui.card(column);
        Ui.note(splash, a.getString(R.string.loading));

        Ui.heading(column, R.string.desktop_start);
        start = Ui.card(column);
        Ui.note(start, a.getString(R.string.loading));

        load();
        a.settings.unwatch(changes);  // (shown again: once)
        a.settings.watch(changes);
        return page;
    }

    @Override
    void gone() {
        a.settings.unwatch(changes);
    }

    @Override
    void running(String now) {
        why = now;
        if (whyNow != null) whyNow.setText(now);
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
            String background = a.settings.background(a.getPackageName());
            Boolean trayOn = a.settings.tray(a.getPackageName());
            Boolean reserveOn = a.settings.reserve(a.getPackageName());
            Boolean pauseOn = a.settings.pauseHidden(a.getPackageName());
            Boolean wakeOn = a.settings.wake(a.getPackageName());
            Bundle life = a.settings.life(a.getPackageName());
            Boolean splashOn = a.settings.splash(a.getPackageName());
            Boolean onBoot = a.settings.boot(a.getPackageName());
            AppSettingsStore.Folder[] shared = a.settings.folders(a.getPackageName());
            a.ui.post(() -> {
                if (a.isDestroyed() || a.page() != this) return;
                menu.removeAllViews();
                boolean any = false;
                for (int i = 0; i < apps.size(); i++) {
                    AppSettings s = each.get(i);
                    Apps.App app = apps.get(i);
                    if (s == null || s.menuEntry() == null || !Apps.has(a, app.pkg(), Apps.Part.MENU_ENTRY)) continue;
                    MaterialSwitch sw = Ui.toggle(menu, app.label(), null, s.menuEntry(), null);
                    sw.setOnCheckedChangeListener((x, on) -> {
                        sw.setEnabled(false);
                        a.message(a.getString(R.string.menu_updating));
                        MainActivity.config.execute(() -> {
                            Boolean now = a.settings.menu(app.pkg(), on);
                            a.ui.post(() -> {
                                if (now == null) a.message(a.getString(R.string.menu_failed, app.label()));
                                load();
                            });
                        });
                    });
                    any = true;
                }
                if (!any) Ui.note(menu, a.getString(apps.isEmpty() ? R.string.no_apps : R.string.desktop_menu_none));
                else Ui.note(menu, a.getString(R.string.desktop_menu_text));

                showFolders(shared);

                splash.removeAllViews();
                if (splashOn != null) {
                    ((View) Ui.toggle(splash, a.getString(R.string.splash_screen), a.getString(R.string.splash_screen_hint), splashOn,
                            on -> MainActivity.config.execute(() -> a.settings.splash(a.getPackageName(), on)))
                            .getParent()).setId(R.id.splash_screen);
                }

                start.removeAllViews();
                if (background != null) {
                    time = BackgroundTime.add(start, background, v -> {
                        MainActivity.config.execute(() -> a.settings.background(a.getPackageName(), v));
                        a.loadRunning();
                    });
                }
                if (onBoot != null) {
                    boot = Ui.toggle(start, a.getString(R.string.start_boot), a.getString(R.string.start_boot_hint), onBoot,
                            on -> MainActivity.config.execute(() -> a.settings.boot(a.getPackageName(), on)));
                    ((View) boot.getParent()).setId(R.id.start_boot);
                }
                if (pauseOn != null) {
                    ((View) Ui.toggle(start, a.getString(R.string.pause_hidden), a.getString(R.string.pause_hidden_hint), pauseOn,
                            on -> MainActivity.config.execute(() -> a.settings.pauseHidden(a.getPackageName(), on)))
                            .getParent()).setId(R.id.pause_hidden);
                }
                if (wakeOn != null) {
                    ((View) Ui.toggle(start, a.getString(R.string.wake), a.getString(R.string.wake_hint), wakeOn,
                            on -> MainActivity.config.execute(() -> a.settings.wake(a.getPackageName(), on)))
                            .getParent()).setId(R.id.wake);
                }
                if (life != null) why = life.getString("why", "");
                if (why != null) {
                    whyNow = Ui.fact(start, a.getString(R.string.life_title), why);
                    whyNow.setId(R.id.running_why);
                }
                if (reserveOn != null) {
                    ((View) Ui.toggle(start, a.getString(R.string.reserve), a.getString(R.string.reserve_hint), reserveOn,
                            on -> MainActivity.config.execute(() -> a.settings.reserve(a.getPackageName(), on)))
                            .getParent()).setId(R.id.reserve);
                }
                if (trayOn != null) {
                    ((View) Ui.toggle(start, a.getString(R.string.tray), a.getString(R.string.tray_hint), trayOn,
                            on -> MainActivity.config.execute(() -> a.settings.tray(a.getPackageName(), on)))
                            .getParent()).setId(R.id.tray);
                }
            });
        });
    }

    private void showFolders(AppSettingsStore.Folder[] shared) {
        folders.removeAllViews();
        if (shared != null) for (AppSettingsStore.Folder f : shared) {
            String now = f.shown != null ? a.getString(R.string.folders_now_desktop, f.shown) : a.getString(R.string.folders_now_own);
            boolean change = f.on != (f.shown != null) && (f.desktop != null || f.shown != null);
            if (change) now += "\n" + a.getString(f.on ? R.string.folders_next_desktop : R.string.folders_next_own);
            if (f.desktop == null && f.shown == null) now += "\n" + a.getString(f.refused ? R.string.folders_refused : R.string.folders_none);
            MaterialSwitch sw = Ui.toggle(folders, a.getString(folderLabel(f.key)), now, f.on,
                    on -> MainActivity.config.execute(() -> {
                        a.settings.folder(a.getPackageName(), f.key, on);
                        a.ui.post(() -> {
                            a.message(a.getString(R.string.folders_next_start));
                            load();
                        });
                    }));
            View row = (View) sw.getParent();
            row.setId(folderId(f.key));
            if (f.desktop == null && f.shown == null) {
                row.setEnabled(false);
                row.setClickable(false);
                sw.setEnabled(false);
            }
        }
        Ui.note(folders, a.getString(R.string.folders_text));
    }

    private static int folderLabel(String key) {
        switch (key) {
            case "documents": return R.string.folders_documents;
            case "pictures": return R.string.folders_pictures;
            case "music": return R.string.folders_music;
            case "videos": return R.string.folders_videos;
            default: return R.string.folders_downloads;
        }
    }

    private static int folderId(String key) {
        switch (key) {
            case "documents": return R.id.folder_documents;
            case "pictures": return R.id.folder_pictures;
            case "music": return R.id.folder_music;
            case "videos": return R.id.folder_videos;
            default: return R.id.folder_downloads;
        }
    }
}

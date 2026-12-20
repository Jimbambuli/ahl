package io.github.jimbambuli.ahl.settings;

import android.content.Intent;
import android.provider.Settings;
import android.view.View;
import android.view.ViewGroup;
import android.widget.LinearLayout;

import androidx.core.widget.NestedScrollView;

import com.google.android.material.materialswitch.MaterialSwitch;

import java.text.Collator;
import java.util.ArrayList;
import java.util.List;

/** The page Desktop integration: what of AHL is part of the desktop, together on one page: the apps' entries in the
 *  desktop's menu, APK files and links, the notifications, AHL in the background and in the desktop's autostart, widgets. */
final class DesktopPage extends Page {
    private LinearLayout menu, start;

    DesktopPage(MainActivity activity) {
        super(activity);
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

        Ui.heading(column, R.string.notifications);
        LinearLayout notes = Ui.card(column);
        Ui.note(notes, a.getString(R.string.desktop_notifications_text));
        Ui.android(a, notes, R.id.aosp_notifications, a.getString(R.string.notifications), null,
                new Intent("android.settings.NOTIFICATION_SETTINGS"));

        Ui.heading(column, R.string.desktop_start);
        start = Ui.card(column);
        Ui.note(start, a.getString(R.string.loading));

        Ui.heading(column, R.string.desktop_widgets);
        Ui.next(Ui.card(column), R.id.add_widget, a.getString(R.string.widget_add), a.getString(R.string.desktop_widgets_hint),
                v -> a.startActivity(new Intent(a, AddWidgetActivity.class)));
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
            Boolean background = a.settings.background(a.getPackageName());
            String autostart = a.settings.autostart(a.getPackageName());
            a.ui.post(() -> {
                if (a.isDestroyed() || a.page() != this) return;
                menu.removeAllViews();
                boolean any = false;
                for (int i = 0; i < apps.size(); i++) {
                    AppSettings s = each.get(i);
                    if (s == null || s.menuEntry() == null) continue;
                    Apps.App app = apps.get(i);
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

                start.removeAllViews();
                if (background != null) {
                    ((View) Ui.toggle(start, a.getString(R.string.background), a.getString(R.string.background_hint), background,
                            on -> MainActivity.config.execute(() -> a.settings.background(a.getPackageName(), on)))
                            .getParent()).setId(R.id.background_services);
                }
                Ui.fact(start, a.getString(R.string.privacy_autostart), a.getString(PrivacyPage.autostart(autostart)));
                Ui.note(start, a.getString(R.string.desktop_autostart_text));
            });
        });
    }
}

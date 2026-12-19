package io.github.jimbambuli.ahl.settings;

import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageInfo;
import android.net.Uri;
import android.provider.Settings;
import android.text.format.DateUtils;
import android.view.Gravity;
import android.view.View;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.RadioGroup;
import android.widget.TextView;

import com.google.android.material.button.MaterialButton;
import com.google.android.material.divider.MaterialDivider;
import com.google.android.material.materialswitch.MaterialSwitch;
import com.google.android.material.radiobutton.MaterialRadioButton;

/** The details of one app: start, uninstall (Android's uninstaller), facts, Android's pages of the app (App info,
 *  permissions, notifications, install unknown apps), then what only the desktop has: menu entry, appearance, input, debug. */
final class DetailPane {
    private final MainActivity a;
    private final LinearLayout root;
    private LinearLayout into;      // where the helpers add
    private final float dp;

    DetailPane(MainActivity activity, LinearLayout root) {
        a = activity;
        this.root = into = root;
        dp = activity.getResources().getDisplayMetrics().density;
    }

    void show(Apps.App app) {
        root.removeAllViews();
        into = root;
        if (app == null) return;
        PackageInfo p = app.info();
        ApplicationInfo ai = p.applicationInfo;

        LinearLayout head = new LinearLayout(a);
        head.setGravity(Gravity.CENTER_VERTICAL);
        ImageView icon = new ImageView(a);
        icon.setImageDrawable(app.icon());
        head.addView(icon, new LinearLayout.LayoutParams(px(64), px(64)));
        LinearLayout names = new LinearLayout(a);
        names.setOrientation(LinearLayout.VERTICAL);
        names.setPadding(px(16), 0, 0, 0);
        names.addView(text(app.label(), com.google.android.material.R.attr.textAppearanceHeadlineSmall));
        names.addView(secondary(app.pkg()));
        head.addView(names, new LinearLayout.LayoutParams(0, -2, 1));
        root.addView(head);

        LinearLayout buttons = new LinearLayout(a);
        buttons.setPadding(0, px(16), 0, px(8));
        MaterialButton start = new MaterialButton(a);
        start.setText(R.string.start);
        start.setOnClickListener(v -> start(app));
        buttons.addView(start);
        MaterialButton uninstall = new MaterialButton(a, null, com.google.android.material.R.attr.materialButtonOutlinedStyle);
        uninstall.setId(R.id.uninstall);
        uninstall.setText(R.string.uninstall);
        uninstall.setOnClickListener(v -> a.openSystemPage(new Intent(Intent.ACTION_DELETE, Uri.parse("package:" + app.pkg()))));
        LinearLayout.LayoutParams gap = new LinearLayout.LayoutParams(-2, -2);
        gap.setMarginStart(px(8));
        buttons.addView(uninstall, gap);
        root.addView(buttons);

        row(R.string.version, p.versionName + " (" + p.getLongVersionCode() + ")");
        row(R.string.target_sdk, String.valueOf(ai.targetSdkVersion));
        row(R.string.architecture, Apps.architecture(a, ai));
        row(R.string.installed, date(p.lastUpdateTime));
        boolean usage = Apps.usageAccess(a);
        row(R.string.last_started, !usage ? a.getString(R.string.unknown)
                : app.lastStarted() > 0 ? date(app.lastStarted()) : a.getString(R.string.never));
        if (!usage) {
            Intent settingsPage = new Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS, Uri.parse("package:" + a.getPackageName()));
            if (settingsPage.resolveActivity(a.getPackageManager()) != null) {      // no button without a page behind it
                MaterialButton grant = textButton(R.string.usage_access);
                grant.setOnClickListener(v -> a.openSystemPage(settingsPage));
                root.addView(grant);
            }
        }
        String status = a.getString(ai.enabled ? R.string.status_enabled : R.string.status_disabled);
        if ((ai.flags & ApplicationInfo.FLAG_STOPPED) != 0) status += ", " + a.getString(R.string.status_stopped);
        TextView state = row(R.string.status, status);

        // what Android keeps for the app, on Android's own pages in the starter's window (no copy of them here): App info
        // (Settings, with its storage, Clear storage and Clear cache, Force stop), the permissions (PermissionController),
        // the notifications (Settings) and, for an app that may ask to install apps, «Install unknown apps» (Settings)
        section(R.string.android_pages);
        page(R.id.app_info, R.string.app_info, new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:" + app.pkg())));
        MaterialButton permissions = textButton(R.string.permissions);
        permissions.setId(R.id.change_permissions);
        permissions.setOnClickListener(v -> permissionsPage(app.pkg()));
        root.addView(permissions, new LinearLayout.LayoutParams(-2, -2));
        page(R.id.notifications, R.string.notifications, new Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(Settings.EXTRA_APP_PACKAGE, app.pkg()));
        if (requests(p, "android.permission.REQUEST_INSTALL_PACKAGES") && !app.pkg().equals(a.getPackageName()))
            page(R.id.install_other_apps, R.string.install_other_apps,
                    new Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + app.pkg())));

        // what the system keeps for this app besides Android; nothing of it is shown where it does not exist
        LinearLayout own = new LinearLayout(a);
        own.setOrientation(LinearLayout.VERTICAL);
        root.addView(own);
        a.config.execute(() -> {
            AppSettings s = a.settings.get(app.pkg());
            if (s != null) {
                a.ui.post(() -> {
                    if (s.preparing()) state.setText(R.string.preparing);
                    LinearLayout page = into;
                    into = own;
                    settings(app, s);
                    into = page;
                });
            }
        });
    }

    private void settings(Apps.App app, AppSettings s) {
        if (s.menuEntry() != null) {
            label(R.string.menu_entry);
            MaterialButton entry = new MaterialButton(a, null, com.google.android.material.R.attr.materialButtonOutlinedStyle);
            entry.setText(s.menuEntry() ? R.string.menu_remove : R.string.menu_add);
            entry.setOnClickListener(v -> {
                entry.setEnabled(false);
                a.message(a.getString(R.string.menu_updating));
                a.config.execute(() -> {
                    Boolean now = a.settings.menu(app.pkg(), !s.menuEntry());
                    a.ui.post(() -> {
                        if (now == null) a.message(a.getString(R.string.menu_failed, app.label()));
                        show(app);
                    });
                });
            });
            into.addView(entry, new LinearLayout.LayoutParams(-2, -2));
        }
        section(R.string.appearance);   // as 0.9.5: the window bar, then the Android version
        label(R.string.window_bar);
        String[] barValues = new String[AppSettings.BARS.length + 1];
        barValues[0] = "";      // none of its own: the one of all apps (the starter's menu)
        System.arraycopy(AppSettings.BARS, 0, barValues, 1, AppSettings.BARS.length);
        String[] barLabels = new String[barValues.length];
        barLabels[0] = a.getString(R.string.bar_default);
        for (int i = 1; i < barValues.length; i++) barLabels[i] = a.getString(AppSettings.BAR_LABELS[i - 1]);
        radio(barLabels, barValues, s.bar() == null ? "" : s.bar(), v -> save(app.pkg(), "bar", v.isEmpty() ? null : v));
        label(R.string.android_version);
        String[] sdkValues = new String[AppSettings.SDK_CHOICES.length + 1];
        String[] sdkLabels = new String[sdkValues.length];
        sdkValues[0] = "0";
        sdkLabels[0] = a.getString(R.string.sdk_standard);
        for (int i = 0; i < AppSettings.SDK_CHOICES.length; i++) {
            int sdk = AppSettings.SDK_CHOICES[i];
            sdkValues[i + 1] = String.valueOf(sdk);
            sdkLabels[i + 1] = "Android " + (sdk - 20) + " (SDK " + sdk + ")";
        }
        radio(sdkLabels, sdkValues, String.valueOf(s.sdk()), v -> save(app.pkg(), "sdk", v.equals("0") ? null : v));

        section(R.string.input);
        toggle(R.string.mouse_as_touch, s.mouseAsTouch(), on -> save(app.pkg(), "mouse", on ? "1" : null));
        toggle(R.string.mouse_gestures, s.gestures(), on -> save(app.pkg(), "gestures", on ? null : "0"));
        into.addView(secondary(a.getString(R.string.mouse_gestures_hint)));

        // the debug app of ActivityManager, as the developer options' «Select debug app»: one app at a time
        section(R.string.debug);
        into.addView(secondary(a.getString(R.string.debug_hint)));
        String debugApp = Apps.debugApp(a);
        MaterialSwitch debug = toggle(R.string.debug_app, app.pkg().equals(debugApp), null);
        debug.setId(R.id.debug_app);
        debug.setOnCheckedChangeListener((x, on) -> {
            debug.setEnabled(false);
            a.work.execute(() -> {
                boolean done = Apps.debugApp(on ? app.pkg() : null);
                a.ui.post(() -> {
                    if (!done) a.message(a.getString(R.string.debug_app_failed, app.label()));
                    show(app);
                });
            });
        });
    }

    private static boolean requests(PackageInfo p, String permission) {
        return p.requestedPermissions != null && java.util.Arrays.asList(p.requestedPermissions).contains(permission);
    }

    /** A text button that opens one of Android's pages; none where the system has no activity for it. */
    private void page(int id, int label, Intent intent) {
        if (intent.resolveActivity(a.getPackageManager()) == null) return;
        MaterialButton b = textButton(label);
        b.setId(id);
        b.setOnClickListener(v -> a.openSystemPage(intent));
        root.addView(b, new LinearLayout.LayoutParams(-2, -2));
    }

    private void start(Apps.App app) {
        Intent launch = a.getPackageManager().getLaunchIntentForPackage(app.pkg());
        if (launch == null) {
            a.message(a.getString(R.string.cannot_start, app.label()));
            return;
        }
        a.startActivity(launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
    }

    /** The app's page of PermissionController (Settings.ACTION_APP_PERMISSIONS_SETTINGS, hidden; LAUNCH_PERMISSION_SETTINGS) in
     *  the starter's task, as every page here (no NEW_TASK): it is shown in the starter's window and Back comes back here.
     *  Without it, the app's page of the system's settings, which leads there. */
    private void permissionsPage(String pkg) {
        try {
            a.startActivity(new Intent("android.settings.APP_PERMISSIONS_SETTINGS").putExtra(Intent.EXTRA_PACKAGE_NAME, pkg));
        } catch (android.content.ActivityNotFoundException | SecurityException e) {
            a.openSystemPage(new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:" + pkg)));
        }
    }

    private void save(String pkg, String key, String value) {
        a.config.execute(() -> a.settings.put(pkg, key, value));
    }

    private void radio(String[] labels, String[] values, String current, java.util.function.Consumer<String> chosen) {
        RadioGroup g = new RadioGroup(a);
        for (int i = 0; i < labels.length; i++) {
            MaterialRadioButton b = new MaterialRadioButton(a);
            b.setId(View.generateViewId());
            b.setText(labels[i]);
            g.addView(b);
            if (values[i].equals(current)) g.check(b.getId());
            String v = values[i];
            b.setOnCheckedChangeListener((x, on) -> {
                if (on) chosen.accept(v);
            });
        }
        into.addView(g);
    }

    private MaterialSwitch toggle(int label, boolean on, java.util.function.Consumer<Boolean> changed) {
        MaterialSwitch s = new MaterialSwitch(a);
        s.setText(label);
        s.setChecked(on);
        if (changed != null) s.setOnCheckedChangeListener((x, v) -> changed.accept(v));
        into.addView(s, new LinearLayout.LayoutParams(-1, -2));
        return s;
    }

    private void section(int title) {
        MaterialDivider d = new MaterialDivider(a);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
        lp.topMargin = px(16);
        into.addView(d, lp);
        TextView t = text(a.getString(title), com.google.android.material.R.attr.textAppearanceTitleMedium);
        t.setPadding(0, px(16), 0, px(8));
        into.addView(t);
    }

    private void label(int title) {
        TextView t = text(a.getString(title), com.google.android.material.R.attr.textAppearanceLabelLarge);
        t.setPadding(0, px(8), 0, 0);
        into.addView(t);
    }

    private TextView row(int label, String value) {
        LinearLayout r = new LinearLayout(a);
        r.setPadding(0, px(6), 0, px(6));
        TextView l = secondary(a.getString(label));
        r.addView(l, new LinearLayout.LayoutParams(px(140), -2));
        TextView v = text(value, com.google.android.material.R.attr.textAppearanceBodyLarge);
        v.setTextIsSelectable(true);
        r.addView(v, new LinearLayout.LayoutParams(0, -2, 1));
        into.addView(r);
        return v;
    }

    private MaterialButton textButton(int label) {
        MaterialButton b = new MaterialButton(a, null, com.google.android.material.R.attr.borderlessButtonStyle);
        b.setText(label);
        return b;
    }

    private TextView text(String s, int appearanceAttr) {
        TextView t = new TextView(a);
        t.setText(s);
        android.util.TypedValue tv = new android.util.TypedValue();
        a.getTheme().resolveAttribute(appearanceAttr, tv, true);
        t.setTextAppearance(tv.resourceId);
        return t;
    }

    private TextView secondary(String s) {
        TextView t = text(s, com.google.android.material.R.attr.textAppearanceBodyMedium);
        android.util.TypedValue tv = new android.util.TypedValue();
        a.getTheme().resolveAttribute(com.google.android.material.R.attr.colorOnSurfaceVariant, tv, true);
        t.setTextColor(tv.data);
        return t;
    }

    private String date(long millis) {
        return DateUtils.formatDateTime(a, millis,
                DateUtils.FORMAT_SHOW_DATE | DateUtils.FORMAT_SHOW_YEAR | DateUtils.FORMAT_SHOW_TIME);
    }

    private int px(int dpValue) {
        return Math.round(dpValue * dp);
    }
}

package io.github.jimbambuli.ahl.settings;

import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.os.Build;
import android.os.Bundle;
import android.provider.Settings;
import android.text.Editable;
import android.text.TextWatcher;
import android.view.View;
import android.view.ViewGroup;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.core.widget.NestedScrollView;

import com.google.android.material.button.MaterialButton;
import com.google.android.material.dialog.MaterialAlertDialogBuilder;
import com.google.android.material.textfield.TextInputEditText;
import com.google.android.material.textfield.TextInputLayout;

import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.TreeSet;

/** The page Troubleshooting: an app's error report, live log, crashes, debugger start, developer options, world restart and cache clearing. */
final class TroubleshootingPage extends Page {
    static final int LOG_LINES = 200;

    private String pkg;
    private boolean polling;
    private long logNext = -1;
    private final ArrayList<String> lines = new ArrayList<>();
    private String filter = "";
    private TextView log;
    private NestedScrollView logBox;

    TroubleshootingPage(MainActivity activity) {
        super(activity);
    }

    @Override
    int id() {
        return R.id.shown_troubleshooting;
    }

    @Override
    CharSequence title() {
        return a.getString(R.string.page_troubleshooting);
    }

    @Override
    View create(ViewGroup parent) {
        pkg = PerformancePage.chosen(a);
        logNext = -1;
        lines.clear();
        NestedScrollView page = Ui.page(a);
        LinearLayout column = Ui.column(page);
        PerformancePage.chooser(a, column, pkg, a::reshow);

        Ui.next(Ui.card(column), R.id.check_computer, a.getString(R.string.check_entry), a.getString(R.string.check_text),
                v -> a.push(new CheckPage(a)));

        Ui.heading(column, R.string.report);
        LinearLayout r = Ui.card(column);
        if (pkg != null) Ui.next(r, R.id.report_app, a.getString(R.string.report_app, PerformancePage.label(a, pkg)),
                a.getString(R.string.report_text), v -> a.createReport(pkg));
        Ui.next(r, R.id.report_world, a.getString(R.string.report_world), a.getString(R.string.report_world_text),
                v -> a.createReport(null));
        PerformancePage.measure.execute(() -> {
            Boolean verbose = a.settings.verboseLogs(a.getPackageName());
            a.ui.post(() -> {
                if (verbose == null || a.page() != this) return;
                ((View) Ui.toggle(r, a.getString(R.string.verbose_logs), a.getString(R.string.verbose_logs_hint), verbose,
                        on -> MainActivity.config.execute(() -> a.settings.verboseLogs(a.getPackageName(), on))).getParent())
                        .setId(R.id.verbose_logs);
            });
        });

        if (pkg != null) {
            Ui.heading(column, R.string.trouble_crashes);
            LinearLayout c = Ui.card(column);
            TextView none = Ui.note(c, a.getString(R.string.loading));
            PerformancePage.measure.execute(() -> {
                List<Diagnostics.Crash> l2 = Diagnostics.crashes(a, pkg);
                a.ui.post(() -> {
                    if (a.page() != this) return;
                    if (l2.isEmpty()) {
                        none.setText(R.string.trouble_no_crashes);
                        return;
                    }
                    c.removeView(none);
                    int i = 0;
                    for (Diagnostics.Crash x : l2) {
                        String when = android.text.format.DateFormat.getMediumDateFormat(a).format(x.time) + " "
                                + android.text.format.DateFormat.getTimeFormat(a).format(x.time);
                        LinearLayout row = Ui.next(c, i++ == 0 ? R.id.crash_first : 0,
                                a.getString(x.hang() ? R.string.trouble_hang : R.string.trouble_crash) + " · " + when, x.what(),
                                v -> stack(x));
                        row.setTag(x.tag);
                    }
                });
            });

            Ui.heading(column, R.string.trouble_log);
            LinearLayout l = Ui.card(column);
            TextInputLayout box = new TextInputLayout(a, null, com.google.android.material.R.attr.textInputOutlinedStyle);
            box.setHint(a.getString(R.string.trouble_log_filter));
            TextInputEditText in = new TextInputEditText(box.getContext());
            in.setId(R.id.log_filter);
            in.setSingleLine(true);
            box.addView(in);
            LinearLayout.LayoutParams bl = new LinearLayout.LayoutParams(-1, -2);
            bl.setMargins(Ui.dp(a, 16), Ui.dp(a, 8), Ui.dp(a, 16), 0);
            l.addView(box, bl);
            in.addTextChangedListener(new TextWatcher() {
                @Override
                public void beforeTextChanged(CharSequence s, int st, int c, int af) {
                }

                @Override
                public void onTextChanged(CharSequence s, int st, int b, int c) {
                }

                @Override
                public void afterTextChanged(Editable e) {
                    filter = e.toString();
                    showLog();
                }
            });
            log = new TextView(a);
            log.setId(R.id.log_text);
            log.setTypeface(android.graphics.Typeface.MONOSPACE);
            log.setTextSize(11);
            log.setPadding(Ui.dp(a, 16), Ui.dp(a, 8), Ui.dp(a, 16), Ui.dp(a, 8));
            // a box of its own height that scrolls both ways, kept at its end while new lines come
            logBox = new NestedScrollView(a);
            android.widget.HorizontalScrollView h = new android.widget.HorizontalScrollView(a);
            h.addView(log);
            logBox.addView(h);
            l.addView(logBox, new LinearLayout.LayoutParams(-1, Ui.dp(a, 320)));
            MaterialButton copy = new MaterialButton(a, null, com.google.android.material.R.attr.materialButtonOutlinedStyle);
            copy.setId(R.id.log_copy);
            copy.setText(R.string.trouble_log_copy);
            copy.setOnClickListener(v -> {
                a.getSystemService(ClipboardManager.class).setPrimaryClip(ClipData.newPlainText(pkg, log.getText()));
                a.message(a.getString(R.string.trouble_log_copied));
            });
            LinearLayout.LayoutParams cl = new LinearLayout.LayoutParams(-2, -2);
            cl.setMargins(Ui.dp(a, 16), 0, Ui.dp(a, 16), Ui.dp(a, 8));
            l.addView(copy, cl);

            Ui.heading(column, R.string.debug);
            LinearLayout d = Ui.card(column);
            boolean debuggable = false;
            try {
                debuggable = (a.getPackageManager().getApplicationInfo(pkg, 0).flags & ApplicationInfo.FLAG_DEBUGGABLE) != 0;
            } catch (PackageManager.NameNotFoundException e) {
                // gone
            }
            if (debuggable) {
                Ui.next(d, R.id.debug_start, a.getString(R.string.trouble_debug_start), a.getString(R.string.trouble_debug_text),
                        v -> debugStart());
            } else {
                Ui.note(d, a.getString(R.string.trouble_debug_not));
            }
        }

        Ui.heading(column, R.string.trouble_android);
        LinearLayout an = Ui.card(column);
        // off until «Build number» in Android's About is tapped seven times
        if (Settings.Global.getInt(a.getContentResolver(), Settings.Global.DEVELOPMENT_SETTINGS_ENABLED, 0) != 0)
            Ui.android(a, an, R.id.aosp_developer, a.getString(R.string.trouble_developer), a.getString(R.string.trouble_developer_text),
                    new Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS));
        else
            Ui.android(a, an, R.id.aosp_device_info, a.getString(R.string.trouble_developer), a.getString(R.string.trouble_developer_off),
                    new Intent(Settings.ACTION_DEVICE_INFO_SETTINGS));

        Ui.heading(column, R.string.trouble_restart_title);
        LinearLayout rs = Ui.card(column);
        Ui.next(rs, R.id.world_restart, a.getString(R.string.trouble_restart), a.getString(R.string.trouble_restart_text),
                v -> confirmRestart(false));
        Ui.next(rs, R.id.world_clear_cache, a.getString(R.string.trouble_clear), a.getString(R.string.trouble_clear_text),
                v -> confirmRestart(true));

        Ui.heading(column, R.string.trouble_world);
        LinearLayout w = Ui.card(column);
        Ui.fact(w, a.getString(R.string.about_runtime), a.prop("runtime"));
        Ui.fact(w, a.getString(R.string.app_name), a.versionName() + " (" + a.getString(R.string.build_commit) + ")");
        String digitalis = a.prop("digitalis"), bt = a.prop("binary_translation");
        Ui.fact(w, "Digitalis", bt.equals(a.getString(R.string.unknown)) ? digitalis : digitalis + " (binary_translation " + bt + ")");
        Ui.fact(w, "ART", a.prop("art"));
        Ui.fact(w, "AOSP", "Android " + Build.VERSION.RELEASE + " (API " + Build.VERSION.SDK_INT + "), " + Build.ID
                + ", " + a.getString(R.string.trouble_patch, Build.VERSION.SECURITY_PATCH));
        TextView hals = Ui.fact(w, a.getString(R.string.trouble_hals), a.getString(R.string.loading));
        TextView paths = Ui.fact(w, a.getString(R.string.trouble_paths), a.getString(R.string.loading));
        TextView features = Ui.fact(w, a.getString(R.string.trouble_features), a.getString(R.string.loading));
        PerformancePage.measure.execute(() -> {
            String[] all = a.settings.services(a.getPackageName());
            if (all == null) all = Diagnostics.services();
            String h = hals(all), p = paths(all), f = features();
            a.ui.post(() -> {
                hals.setText(h);
                paths.setText(p);
                features.setText(f);
            });
        });

        Ui.heading(column, R.string.self_test);
        TextView values = Ui.note(Ui.card(column), a.getString(R.string.loading));
        values.setTypeface(android.graphics.Typeface.MONOSPACE);
        values.setTextIsSelectable(true);
        MainActivity.work.execute(() -> {
            String t = a.selfTest();
            a.ui.post(() -> values.setText(t.substring(t.indexOf('\n') + 1)));
        });
        if (pkg != null) startLog();
        return page;
    }

    @Override
    void resumed() {
        if (pkg != null) startLog();
    }

    @Override
    void gone() {
        polling = false;
    }

    private void startLog() {
        if (polling) return;
        polling = true;
        a.ui.post(poll);
    }

    private final Runnable poll = new Runnable() {
        @Override
        public void run() {
            if (!polling || a.page() != TroubleshootingPage.this || a.isDestroyed()
                    || !a.getLifecycle().getCurrentState().isAtLeast(androidx.lifecycle.Lifecycle.State.RESUMED)) {
                polling = false;
                return;
            }
            String p = pkg;
            long from = logNext;
            MainActivity.config.execute(() -> {
                Bundle b = a.settings.log(p, from);
                a.ui.post(() -> {
                    // (from: the answer before this one had the same lines)
                    if (b == null || !p.equals(pkg) || from != logNext || a.page() != TroubleshootingPage.this) return;
                    String t = b.getString("text", "");
                    logNext = b.getLong("next", logNext);
                    if (t.isEmpty()) return;
                    for (String l : t.split("\n")) if (!l.isEmpty()) lines.add(l);
                    while (lines.size() > 4 * LOG_LINES) lines.remove(0);
                    showLog();
                });
            });
            a.ui.postDelayed(this, 1000);
        }
    };

    private void showLog() {
        if (log == null) return;
        String f = filter.toLowerCase(Locale.ROOT);
        ArrayList<String> shown = new ArrayList<>();
        for (int i = lines.size() - 1; i >= 0 && shown.size() < LOG_LINES; i--)
            if (f.isEmpty() || lines.get(i).toLowerCase(Locale.ROOT).contains(f)) shown.add(0, lines.get(i));
        String text = String.join("\n", shown);
        if (text.contentEquals(log.getText())) return;
        boolean atEnd = !logBox.canScrollVertically(1);
        log.setText(text);
        if (atEnd) logBox.post(() -> logBox.scrollTo(0, log.getHeight()));  // fullScroll would move the focus, and the page
    }

    private void stack(Diagnostics.Crash x) {
        TextView t = new TextView(a);
        t.setText(x.text);
        t.setTypeface(android.graphics.Typeface.MONOSPACE);
        t.setTextSize(11);
        t.setTextIsSelectable(true);
        t.setPadding(Ui.dp(a, 24), Ui.dp(a, 8), Ui.dp(a, 24), Ui.dp(a, 8));
        NestedScrollView s = new NestedScrollView(a);
        android.widget.HorizontalScrollView h = new android.widget.HorizontalScrollView(a);
        h.addView(t);
        s.addView(h);
        s.setId(R.id.crash_stack);
        new MaterialAlertDialogBuilder(a).setTitle(x.what()).setView(s)
                .setNeutralButton(R.string.trouble_log_copy, (d, w) -> {
                    a.getSystemService(ClipboardManager.class).setPrimaryClip(ClipData.newPlainText(pkg, x.text));
                    a.message(a.getString(R.string.trouble_log_copied));
                })
                .setPositiveButton(android.R.string.ok, null).show();
    }

    /** Starts the app waiting for a debugger (`am start -D`): debug app for its next start only, not persistent. */
    private void debugStart() {
        MainActivity.work.execute(() -> {
            boolean ok = Apps.debugApp(pkg, true, false);
            Intent i = a.getPackageManager().getLaunchIntentForPackage(pkg);
            a.ui.post(() -> {
                if (!ok || i == null) {
                    a.message(a.getString(R.string.debug_app_failed, PerformancePage.label(a, pkg)));
                    return;
                }
                a.startActivity(i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
                a.message(a.getString(R.string.trouble_debug_started));
            });
        });
    }

    private void confirmRestart(boolean clear) {
        new MaterialAlertDialogBuilder(a).setTitle(clear ? R.string.trouble_clear_q : R.string.trouble_restart_q)
                .setMessage(clear ? R.string.trouble_clear_confirm : R.string.trouble_restart_confirm)
                .setNegativeButton(android.R.string.cancel, null)
                .setPositiveButton(clear ? R.string.trouble_clear : R.string.trouble_restart, (d, w) ->
                        MainActivity.config.execute(() -> {
                            if (!a.settings.restart(a.getPackageName(), clear))
                                a.ui.post(() -> a.message(a.getString(R.string.trouble_restart_failed)));
                        }))
                .show();
    }

    private static String hals(String[] services) {
        TreeSet<String> s = new TreeSet<>();
        for (String n : services) {
            if (!n.startsWith("android.hardware.") && !n.startsWith("vendor.")) continue;
            int slash = n.indexOf('/');
            s.add(slash > 0 ? n.substring(0, slash) : n);
        }
        return s.isEmpty() ? "–" : String.join("\n", s);
    }

    private String paths(String[] services) {
        StringBuilder b = new StringBuilder();
        java.util.regex.Matcher m = java.util.regex.Pattern.compile("(?m)^GLES: (.+)$").matcher(Diagnostics.dump("SurfaceFlinger"));
        b.append(a.getString(R.string.trouble_graphics)).append(": ").append(m.find() ? m.group(1) : "–").append('\n');
        TreeSet<String> modules = new TreeSet<>();
        for (String n : services) if (n.startsWith("android.hardware.audio.core.IModule/")) modules.add(n.substring(n.indexOf('/') + 1));
        String audio = modules.isEmpty() ? "–" : String.join(", ", modules);
        b.append(a.getString(R.string.trouble_sound)).append(": ").append(audio);
        java.util.List<String> limits = a.settings.limits(a.getPackageName());
        if (limits != null && limits.contains("sound")) b.append(" (").append(a.getString(R.string.trouble_no_sound_server)).append(')');
        return b.toString();
    }

    private String features() {
        TreeSet<String> s = new TreeSet<>();
        for (android.content.pm.FeatureInfo f : a.getPackageManager().getSystemAvailableFeatures())
            if (f.name != null) s.add(f.name.replaceFirst("^android\\.hardware\\.", "") + (f.version != 0 ? " " + f.version : ""));
        return s.size() + ": " + String.join(", ", s);
    }
}

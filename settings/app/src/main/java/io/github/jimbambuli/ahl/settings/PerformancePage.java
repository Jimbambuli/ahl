package io.github.jimbambuli.ahl.settings;

import android.app.ActivityManager;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.graphics.Typeface;
import android.icu.text.MeasureFormat;
import android.icu.util.Measure;
import android.icu.util.MeasureUnit;
import android.text.SpannableStringBuilder;
import android.text.Spanned;
import android.text.style.ForegroundColorSpan;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.core.widget.NestedScrollView;

import com.google.android.material.button.MaterialButton;
import com.google.android.material.color.MaterialColors;

import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** The page Performance: an app (or AHL itself, without the apps) and the machine, live, while the page is shown (Monitor); recordings, the app's game mode, and its single values. */
final class PerformancePage extends Page {
    // one dump at a time; a slow one does not hold up other pages' work
    static final ExecutorService measure = Executors.newSingleThreadExecutor();
    private static final int NARROW_DP = 720;
    /** AHL and Android without the apps, by the name of Android's own package. */
    private static final String SYSTEM = "android";
    private static boolean details;   // opened, while AHL Settings runs

    private String pkg;   // null: none, or system
    private boolean system;
    private Monitor monitor;
    private PerformanceDetails single;
    private LinearLayout hero, values, figures;   // the head: the app, its values (the rate, the three figures, the button)
    private TextView about, fps, average, low, latency, load, latencyText, fpsText;
    private MaterialButton record;
    private Ring gpu, cpu, vram, ram, temp, power, start;
    private Curve fpsCurve, timeCurve, loadCurve, latencyCurve;
    private String facts = "";   // what the head says of the app
    private boolean asked;

    PerformancePage(MainActivity activity) {
        super(activity);
    }

    @Override
    int id() {
        return R.id.shown_performance;
    }

    @Override
    CharSequence title() {
        return a.getString(R.string.page_performance);
    }

    /** The app both pages show: the one chosen last, else the first running (stays chosen after a crash). */
    static String chosen(MainActivity a) {
        String p = a.remembered().getString("diagnosed", null);
        if (p != null && installed(a, p)) return p;
        List<String> r = running(a);
        if (r.isEmpty()) return null;
        a.remembered().edit().putString("diagnosed", r.get(0)).apply();
        return r.get(0);
    }

    static boolean installed(MainActivity a, String p) {
        try {
            a.getPackageManager().getApplicationInfo(p, 0);
            return true;
        } catch (PackageManager.NameNotFoundException e) {
            return false;
        }
    }

    /** The apps the user installed that have a process now (REAL_GET_TASKS: all of them), not AHL Settings. */
    static List<String> running(MainActivity a) {
        List<String> l = new ArrayList<>();
        List<ActivityManager.RunningAppProcessInfo> ps = a.getSystemService(ActivityManager.class).getRunningAppProcesses();
        if (ps == null) return l;
        for (ActivityManager.RunningAppProcessInfo p : ps) {
            if (p.pkgList == null) continue;
            for (String n : p.pkgList) {
                if (n.equals(a.getPackageName()) || l.contains(n)) continue;
                try {
                    ApplicationInfo ai = a.getPackageManager().getApplicationInfo(n, 0);
                    if ((ai.flags & ApplicationInfo.FLAG_SYSTEM) == 0) l.add(n);
                } catch (PackageManager.NameNotFoundException e) {
                    // gone meanwhile
                }
            }
        }
        return l;
    }

    static String label(android.content.Context a, String p) {
        if (p == null) return a.getString(R.string.perf_no_app);
        try {
            return a.getPackageManager().getApplicationLabel(a.getPackageManager().getApplicationInfo(p, 0)).toString();
        } catch (PackageManager.NameNotFoundException e) {
            return p;
        }
    }

    /** The row «App» of the page Troubleshooting: a click chooses. */
    static TextView chooser(MainActivity a, LinearLayout column, String pkg, Runnable changed) {
        LinearLayout r = Ui.next(Ui.card(column), R.id.perf_app, a.getString(R.string.perf_app), label(a, pkg), v -> choose(a, false, changed));
        return (TextView) ((LinearLayout) r.getChildAt(0)).getChildAt(1);
    }

    /**
     * Chooses among the apps installed, those running first. measure: for this page, with AHL itself; not those without a window of
     * their own that do not run (they have logs and crashes, but nothing to measure).
     */
    private static void choose(MainActivity a, boolean measure, Runnable changed) {
        MainActivity.work.execute(() -> {
            Set<String> run = new HashSet<>(running(a));
            run.add(a.getPackageName());
            String now = measure && ofSystem(a) ? SYSTEM : a.remembered().getString("diagnosed", null);
            List<Apps.App> apps = Apps.load(a);
            if (measure) apps.removeIf(x -> !run.contains(x.pkg()) && !x.pkg().equals(now) && a.getPackageManager().getLaunchIntentForPackage(x.pkg()) == null);
            Apps.App top = measure ? new Apps.App(SYSTEM, a.getString(R.string.perf_system), a.getDrawable(R.mipmap.ic_launcher), null, 0, -1) : null;
            a.ui.post(() -> {
                if (a.isDestroyed() || a.picker != null) return;
                AppPicker.show(a, top, apps, run, now, pkg -> {
                    if (pkg.equals(SYSTEM)) a.remembered().edit().putBoolean("measure_system", true).apply();
                    else a.remembered().edit().remove("measure_system").putString("diagnosed", pkg).apply();
                    changed.run();
                });
            });
        });
    }

    private static boolean ofSystem(MainActivity a) {
        return a.remembered().getBoolean("measure_system", false);
    }

    private static final float BLUE = 215, GREEN = 150;

    /** A strong colour of that hue, for a line on the light or the dark theme's cards. */
    private static int strong(MainActivity a, float hue) {
        boolean light = MaterialColors.isColorLight(Ui.color(a, com.google.android.material.R.attr.colorSurface));
        return android.graphics.Color.HSVToColor(light ? new float[]{hue, 0.9f, 0.68f} : new float[]{hue, 0.66f, 0.96f});
    }

    private static float hue(MainActivity a) {
        float[] hsv = new float[3];
        android.graphics.Color.colorToHSV(Ui.color(a, androidx.appcompat.R.attr.colorPrimary), hsv);
        return hsv[1] < 0.04f ? GREEN : hsv[0];   // (a grey accent)
    }

    /** The graphics' and the frames' colour: the theme's own. */
    static int first(MainActivity a) {
        return strong(a, hue(a));
    }

    /** The processor's: blue, or green beside a blue theme. */
    private static int second(MainActivity a) {
        float away = Math.abs(hue(a) - BLUE);
        return strong(a, Math.min(away, 360 - away) < 50 ? GREEN : BLUE);
    }

    @Override
    View create(ViewGroup parent) {
        stopWatching();
        system = ofSystem(a);
        pkg = system ? null : chosen(a);
        monitor = Monitor.of(a, system ? SYSTEM : pkg != null ? pkg : a.getPackageName());
        facts = "";
        asked = false;
        int first = first(a), second = second(a), amber = strong(a, 40), red = strong(a, 12);
        NestedScrollView page = Ui.page(a);
        LinearLayout column = Ui.column(page);

        head(column);
        if (system) {
            Tiles three = new Tiles(a, 0, w -> w >= 420 ? 3 : 2);
            three.add(start = new Ring(a, R.string.perf_start, amber, R.id.ring_start), 1);
            three.add(ram = new Ring(a, R.string.perf_ram, second, R.id.ring_ram), 1);
            three.add(cpu = new Ring(a, R.string.perf_cpu, second, R.id.ring_cpu), 1);
            ringCard(column, three);
            show();
            monitor.watch(each);
            return page;
        }

        Tiles rings = new Tiles(a, 0, w -> w >= 840 ? 6 : w >= 420 ? 3 : 2);
        rings.add(gpu = new Ring(a, R.string.perf_gpu, first, R.id.ring_gpu), 1);
        rings.add(cpu = new Ring(a, R.string.perf_cpu, second, R.id.ring_cpu), 1);
        rings.add(vram = new Ring(a, R.string.perf_vram, first, R.id.ring_vram), 1);
        rings.add(ram = new Ring(a, R.string.perf_ram, second, R.id.ring_ram), 1);
        rings.add(temp = new Ring(a, R.string.perf_temperature, amber, R.id.ring_temp), 1);
        rings.add(power = new Ring(a, R.string.perf_power, red, R.id.ring_power), 1);
        ringCard(column, rings);

        Tiles tiles = new Tiles(a, 12, w -> w >= NARROW_DP ? 6 : 1);
        if (pkg != null) {
            tiles.add(tile(a.getString(R.string.perf_curve_fps), fpsText = text(R.string.perf_last_minute), fpsCurve = new Curve(a, "FPS", 170, first)), 4);
            tiles.add(tile(a.getString(R.string.perf_curve_time), text(R.string.perf_time_text), timeCurve = new Curve(a, "ms", 170, amber)), 2);
        }
        load = text(R.string.perf_last_minute);
        tiles.add(tile(a.getString(R.string.perf_load), load, loadCurve = new Curve(a, "%", 150, first, second)), pkg != null ? 4 : 6);
        if (pkg != null) {
            tiles.add(tile(a.getString(R.string.perf_latency), latencyText = text(R.string.perf_no_input), latencyCurve = new Curve(a, "ms", 150, second)), 2);
            LinearLayout modes = new LinearLayout(a);
            modes.setOrientation(LinearLayout.VERTICAL);
            new GameProfile(a, pkg, modes);
            LinearLayout both = new LinearLayout(a);
            both.setOrientation(LinearLayout.VERTICAL);
            both.addView(modes);
            Ui.line(both);
            LinearLayout choices = new LinearLayout(a);
            choices.setOrientation(LinearLayout.VERTICAL);
            new DisplayChoices(a, pkg, choices);
            both.addView(choices);
            tiles.add(tile(a.getString(R.string.perf_profile, label(a, pkg)), null, both), 3);
        }
        tiles.add(history(), pkg != null ? 3 : 6);
        column.addView(tiles, new LinearLayout.LayoutParams(-1, -2));

        single = null;
        if (pkg != null) {
            LinearLayout below = new LinearLayout(a);
            below.setOrientation(LinearLayout.VERTICAL);
            LinearLayout more = Ui.card(column);
            gapAbove(more, 12);
            android.widget.ImageView sign = new android.widget.ImageView(a);
            sign.setImageResource(R.drawable.ic_expand);
            sign.setImageTintList(android.content.res.ColorStateList.valueOf(Ui.color(a, com.google.android.material.R.attr.colorOnSurfaceVariant)));
            sign.setRotation(details ? 180 : 0);
            Ui.row(more, a.getString(R.string.perf_details), a.getString(R.string.perf_details_text), sign, v -> {
                details = !details;
                sign.setRotation(details ? 180 : 0);
                showDetails(below);
            }).setId(R.id.perf_details);
            column.addView(below, new LinearLayout.LayoutParams(-1, -2));
            showDetails(below);
        }
        show();
        monitor.watch(each);
        return page;
    }

    private static void ringCard(LinearLayout column, Tiles rings) {
        LinearLayout card = Ui.card(column);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
        int around = Ui.dp(column.getContext(), 8);
        lp.setMargins(around, around, around, around);
        card.addView(rings, lp);
        gap(card);
    }

    private void showDetails(LinearLayout below) {
        below.removeAllViews();
        single = details ? new PerformanceDetails(a, pkg) : null;
        if (single != null) single.create(below);
    }

    private static void gapAbove(LinearLayout rows, int dp) {
        ((LinearLayout.LayoutParams) ((View) rows.getParent()).getLayoutParams()).topMargin = Ui.dp(rows.getContext(), dp);
    }

    private static void gap(LinearLayout rows) {
        ((LinearLayout.LayoutParams) ((View) rows.getParent()).getLayoutParams()).bottomMargin = Ui.dp(rows.getContext(), 12);
    }

    private TextView text(int s) {
        TextView t = Ui.secondary(a, a.getString(s));
        t.setTextSize(13);
        return t;
    }

    /** A card with its title, a line at the title's end (or none), and below them the content. */
    private View tile(CharSequence title, View end, View content) {
        LinearLayout holder = new LinearLayout(a);
        holder.setOrientation(LinearLayout.VERTICAL);
        LinearLayout rows = Ui.card(holder);
        View card = holder.getChildAt(0);
        holder.removeView(card);
        LinearLayout head = new LinearLayout(a);
        head.setGravity(Gravity.CENTER_VERTICAL);
        head.setPadding(Ui.dp(a, 16), Ui.dp(a, 12), Ui.dp(a, 16), Ui.dp(a, 10));
        TextView t = Ui.text(a, title, com.google.android.material.R.attr.textAppearanceTitleMedium);
        t.setTypeface(Typeface.create(t.getTypeface(), 700, false));
        head.addView(t, new LinearLayout.LayoutParams(end == null ? -1 : -2, -2));
        if (end instanceof TextView e) {
            e.setGravity(Gravity.END);
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(0, -2, 1);
            lp.setMarginStart(Ui.dp(a, 12));
            head.addView(end, lp);
        }
        rows.addView(head, new LinearLayout.LayoutParams(-1, -2));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, content instanceof Curve ? content.getMinimumHeight() : -2);
        if (content instanceof Curve) lp.setMargins(Ui.dp(a, 16), 0, Ui.dp(a, 16), Ui.dp(a, 14));
        else lp.bottomMargin = Ui.dp(a, 6);
        rows.addView(content, lp);
        return card;
    }

    /** The app, its frame rate large, average, 1 % low and latency, the button to record. */
    private void head(LinearLayout column) {
        hero = new LinearLayout(a);
        android.graphics.drawable.GradientDrawable card = new android.graphics.drawable.GradientDrawable();
        card.setColor(Ui.color(a, com.google.android.material.R.attr.colorSurfaceContainer));
        card.setCornerRadius(Ui.size(a, R.dimen.card_corner));
        hero.setBackground(card);
        hero.setGravity(Gravity.BOTTOM);
        hero.setPadding(Ui.dp(a, 20), Ui.dp(a, 20), Ui.dp(a, 20), Ui.dp(a, 18));
        LinearLayout app = new LinearLayout(a);
        app.setOrientation(LinearLayout.VERTICAL);
        app.setId(R.id.perf_app);
        app.setFocusable(true);
        app.setClickable(true);
        app.setOnClickListener(v -> choose(a, true, a::reshow));
        TextView name = Ui.text(a, system ? a.getString(R.string.perf_system) : label(a, pkg), com.google.android.material.R.attr.textAppearanceHeadlineMedium);
        name.setTypeface(Typeface.create(name.getTypeface(), 700, false));
        name.setMaxLines(2);
        name.setEllipsize(android.text.TextUtils.TruncateAt.END);
        android.graphics.drawable.Drawable open = a.getDrawable(R.drawable.ic_expand);
        open.setTint(Ui.color(a, com.google.android.material.R.attr.colorOnSurfaceVariant));
        name.setCompoundDrawablesRelativeWithIntrinsicBounds(null, null, open, null);
        app.addView(name, new LinearLayout.LayoutParams(-2, -2));
        about = Ui.secondary(a, "");
        app.addView(about, new LinearLayout.LayoutParams(-2, -2));
        about.setText(system ? a.getString(R.string.perf_system_text) : pkg == null ? a.getString(R.string.perf_none_running) : "");
        hero.addView(app);

        fps = average = low = latency = null;
        record = null;
        values = null;
        if (pkg != null) {
            values = new LinearLayout(a);
            values.setGravity(Gravity.BOTTOM);
            LinearLayout now = new LinearLayout(a);
            fps = Ui.text(a, "–", com.google.android.material.R.attr.textAppearanceDisplayLarge);
            fps.setTextSize(76);
            fps.setIncludeFontPadding(false);
            fps.setTypeface(Typeface.create(fps.getTypeface(), 800, false));
            fps.setTextColor(first(a));
            fps.setId(R.id.perf_now);
            TextView unit = Ui.text(a, "FPS", com.google.android.material.R.attr.textAppearanceTitleLarge);
            unit.setTypeface(Typeface.create(unit.getTypeface(), 700, false));
            unit.setPadding(Ui.dp(a, 8), 0, 0, 0);
            now.addView(fps);
            now.addView(unit);
            values.addView(now);
            figures = new LinearLayout(a);
            average = figure(figures, a.getString(R.string.perf_average), R.id.perf_average);
            low = figure(figures, a.getString(R.string.perf_low), R.id.perf_low);
            latency = figure(figures, a.getString(R.string.perf_latency), R.id.perf_latency);
            values.addView(figures);
            record = new MaterialButton(a);
            record.setId(R.id.perf_record);
            record.setBackgroundTintList(android.content.res.ColorStateList.valueOf(first(a)));
            record.setTextColor(MaterialColors.isColorLight(first(a)) ? 0xff101010 : 0xffffffff);
            record.setOnClickListener(v -> record());
            values.addView(record);
            hero.addView(values);
        }
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
        lp.bottomMargin = Ui.dp(a, 12);
        column.addView(hero, lp);
        arrange(0);
        column.addOnLayoutChangeListener((v, l, t, r, b, ol, ot, or, ob) -> {
            if (r - l != or - ol) v.post(() -> arrange(hero.getWidth() - hero.getPaddingLeft() - hero.getPaddingRight()));
        });
    }

    /** The head within room pixels: all in one line, else the values below the app, else those below each other too. */
    private void arrange(int room) {
        TextView name = (TextView) ((ViewGroup) hero.getChildAt(0)).getChildAt(0);
        int most = Ui.dp(a, 280), gap = Ui.dp(a, 32);
        name.setMaxWidth(Integer.MAX_VALUE);
        about.setMaxWidth(Integer.MAX_VALUE);
        if (values == null) return;
        int three = 0;
        for (int i = 0; i < figures.getChildCount(); i++) three += figureWidth((ViewGroup) figures.getChildAt(i)) + Ui.dp(a, 28);
        String running = "■  " + a.getString(R.string.perf_stop) + "  0:00:00";
        int button = record.getPaddingLeft() + record.getPaddingRight()
                + (int) Math.ceil(Math.max(width(record, running), width(record, "●  " + a.getString(R.string.perf_record))));
        int wants = (int) Math.ceil(width(fps, "888")) + wants(((ViewGroup) values.getChildAt(0)).getChildAt(1)) + gap + three + gap + button;
        boolean line = room >= wants, all = room >= wants + gap + Math.min(most, Math.max(wants(name), wants(about)));
        if (all) {
            name.setMaxWidth(most);
            about.setMaxWidth(most);
        }
        hero.setOrientation(all ? LinearLayout.HORIZONTAL : LinearLayout.VERTICAL);
        LinearLayout.LayoutParams lp = all ? new LinearLayout.LayoutParams(0, -2, 1) : new LinearLayout.LayoutParams(-1, -2);
        lp.setMargins(all ? gap : 0, all ? 0 : Ui.dp(a, 10), 0, 0);
        values.setLayoutParams(lp);
        values.setOrientation(line ? LinearLayout.HORIZONTAL : LinearLayout.VERTICAL);
        for (int i = 0; i < values.getChildCount(); i++) {
            lp = i == 1 && line ? new LinearLayout.LayoutParams(0, -2, 1) : new LinearLayout.LayoutParams(i == 1 ? -1 : -2, -2);   // the figures take the rest, the button stands at the end
            if (i > 0) lp.setMargins(line ? gap : 0, line ? 0 : Ui.dp(a, i == 2 ? 16 : 10), 0, 0);
            values.getChildAt(i).setLayoutParams(lp);
        }
        // figures wider than the head share it: a long name breaks between its words, not within them
        boolean share = !line && three > room;
        for (int i = 0; i < figures.getChildCount(); i++) {
            lp = share ? new LinearLayout.LayoutParams(0, -2, 1) : new LinearLayout.LayoutParams(-2, -2);
            lp.setMarginEnd(Ui.dp(a, share ? 12 : 28));
            figures.getChildAt(i).setLayoutParams(lp);
        }
    }

    private static float width(TextView v, String text) {
        return v.getPaint().measureText(text);
    }

    private static int wants(View v) {
        v.measure(View.MeasureSpec.UNSPECIFIED, View.MeasureSpec.UNSPECIFIED);
        return v.getMeasuredWidth();
    }

    /** Of its name or its longest value: the values change, the arrangement does not. */
    private static int figureWidth(ViewGroup figure) {
        return Math.max(wants(figure.getChildAt(1)), (int) Math.ceil(width((TextView) figure.getChildAt(0), "888 ms")));
    }

    private TextView figure(LinearLayout row, String name, int id) {
        LinearLayout f = new LinearLayout(a);
        f.setOrientation(LinearLayout.VERTICAL);
        TextView v = Ui.text(a, "–", com.google.android.material.R.attr.textAppearanceHeadlineSmall);
        v.setTextSize(25);
        v.setTypeface(Typeface.create(v.getTypeface(), 700, false));
        v.setId(id);
        f.addView(v);
        TextView n = Ui.secondary(a, name);
        n.setTextSize(13);
        f.addView(n);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-2, -2);
        lp.setMarginEnd(Ui.dp(a, 28));
        row.addView(f, lp);
        return v;
    }

    private void record() {
        if (Monitor.recorded() != null) {
            Recording r = RecordService.stop(a);
            if (r == null) a.message(a.getString(R.string.perf_no_frames));
            else a.push(new RecordingPage(a, r));
        } else {
            RecordService.start(a, pkg);
        }
        show();
    }

    /** The newest recordings of the app (without one: of all), and the way to all of them. */
    private View history() {
        LinearLayout rows = new LinearLayout(a);
        rows.setOrientation(LinearLayout.VERTICAL);
        List<Recording> l = Recording.all(a);
        int n = 0;
        for (Recording r : l) {
            if (pkg != null && !r.pkg.equals(pkg)) continue;
            if (n++ == 3) break;
            RecordingPage.row(a, rows, r, pkg == null);
        }
        if (n == 0) Ui.note(rows, a.getString(R.string.perf_no_history));
        TextView all = null;
        if (!l.isEmpty()) {
            all = text(R.string.perf_all);
            all.setId(R.id.perf_all);
            all.setTextColor(Ui.color(a, androidx.appcompat.R.attr.colorPrimary));
            all.setFocusable(true);
            all.setOnClickListener(v -> a.push(new RecordingPage(a, null)));
        }
        return tile(a.getString(R.string.perf_history), all, rows);
    }

    @Override
    void resumed() {
        if (monitor != null) monitor.watch(each);
    }

    @Override
    void gone() {
        stopWatching();
    }

    private void stopWatching() {
        if (monitor != null) monitor.unwatch(each);
    }

    private final Runnable each = this::second;

    private void second() {
        if (a.page() != this || a.isDestroyed() || !a.getLifecycle().getCurrentState().isAtLeast(androidx.lifecycle.Lifecycle.State.RESUMED)) {
            stopWatching();
            return;
        }
        show();
        Monitor.Sample s = monitor.last();
        if (s == null) return;
        if (single != null) single.second(monitor.answer, s);
        // what does not change while the app runs: once per page
        if (pkg != null && s.pss < 0 || asked) return;
        asked = true;
        String p = pkg;
        measure.execute(() -> {
            String f = "";
            if (p != null) {
                try {
                    String code = Apps.architecture(a, a.getPackageManager().getApplicationInfo(p, 0));
                    if (!code.equals(a.getString(R.string.java_only))) f = code;
                } catch (PackageManager.NameNotFoundException e) {
                    // gone meanwhile
                }
            }
            String said = f;
            a.ui.post(() -> {
                if (!p(p)) return;
                facts = said;
                show();
            });
        });
    }

    private boolean p(String was) {
        return a.page() == this && java.util.Objects.equals(was, pkg);
    }

    static String number(float v, int digits) {
        return String.format(Locale.getDefault(), "%." + digits + "f", v);
    }

    private String percent(float v) {
        return Float.isNaN(v) ? "–" : number(v, v < 9.95f && v != Math.rint(v) ? 1 : 0);
    }

    /** A value and its unit: «870», «MB», «1.4», «GB». */
    private static String[] size(long bytes) {
        return bytes < 1 << 30 ? new String[]{String.valueOf(bytes >> 20), "MB"} : new String[]{gb(bytes), "GB"};
    }

    private static String gb(long bytes) {
        float v = bytes / (float) (1 << 30);
        return number(v, v < 99.95f ? 1 : 0);
    }

    private void show() {
        Monitor.Sample s = monitor.last();
        boolean fresh = s != null && s.at > 0;
        if (pkg != null) showApp(fresh ? s : new Monitor.Sample());
        if (!fresh) return;
        if (system) {
            showSystem(s);
            return;
        }
        // an app without a window draws with no card
        String none = a.getString(pkg == null || s.window ? R.string.perf_not_told : s.pss < 0 ? R.string.perf_not_running : R.string.perf_no_window);
        String card = s.card == null ? "" : DisplayChoices.cardName(a, s.card, s.processor).replaceFirst("^(AMD )?Radeon ", "").replaceFirst("^(AMD|Intel|NVIDIA) (?=.{4})", "");
        if (s.asleep) gpu.none(a.getString(R.string.perf_asleep));
        else if (Float.isNaN(s.gpu)) gpu.none(none);
        else gpu.set(percent(s.gpu), "%", (s.gpuOfApps ? a.getString(R.string.perf_apps_only) : card)
                + (Float.isNaN(s.appGpu) || pkg == null ? "" : "\n" + a.getString(R.string.perf_app_share, percent(s.appGpu) + " %")), s.gpu / 100);
        String threads = a.getString(R.string.perf_threads, s.cpus);
        if (Float.isNaN(s.cpu)) cpu.none(threads);
        else cpu.set(percent(s.cpu), "%", threads + (Float.isNaN(s.appCpu) || pkg == null ? "" : "\n" + a.getString(R.string.perf_app_share, percent(s.appCpu) + " %")), s.cpu / 100);

        if (s.vramTotal > 0 && s.vram >= 0) vram.set(gb(s.vram), a.getString(R.string.perf_of, gb(s.vramTotal) + " GB"),
                s.vramApp >= 0 && pkg != null ? a.getString(R.string.perf_app_share, String.join(" ", size(s.vramApp))) : card, s.vram / (float) s.vramTotal);
        else if (s.vramApp > 0 || s.lentApp > 0) vram.set(size(s.vramApp + s.lentApp)[0], size(s.vramApp + s.lentApp)[1], a.getString(s.vramApp > 0 ? R.string.perf_this_app : R.string.perf_lent), Float.NaN);
        else vram.none(s.asleep ? a.getString(R.string.perf_asleep) : none);

        ActivityManager.MemoryInfo m = new ActivityManager.MemoryInfo();
        a.getSystemService(ActivityManager.class).getMemoryInfo(m);
        if (pkg == null) ram.set(gb(m.totalMem - m.availMem), a.getString(R.string.perf_of, gb(m.totalMem) + " GB"), a.getString(R.string.perf_whole), 1 - m.availMem / (float) m.totalMem);
        else if (s.pss < 0) ram.none(a.getString(R.string.perf_not_running));
        else ram.set(size(s.pss)[0], size(s.pss)[1], a.getString(R.string.perf_this_app) + "\n" + a.getString(R.string.perf_of, gb(m.totalMem) + " GB"), s.pss / (float) m.totalMem);

        String fan = s.fan < 0 ? "" : s.fan == 0 ? a.getString(R.string.perf_fan_off) : a.getString(R.string.perf_fan, s.fan);
        String ofCpu = Float.isNaN(s.cpuTemp) ? "" : a.getString(R.string.perf_cpu_temp, number(s.cpuTemp, 0));
        if (!Float.isNaN(s.temp)) temp.set(number(s.temp, 0), "°C", fan.isEmpty() || ofCpu.isEmpty() ? fan + ofCpu : fan + "\n" + ofCpu, s.temp / (s.tempMax > 0 ? s.tempMax : 100));
        else if (!Float.isNaN(s.cpuTemp)) temp.set(number(s.cpuTemp, 0), "°C", a.getString(R.string.perf_cpu), s.cpuTemp / 100);
        else temp.none(none);
        if (!Float.isNaN(s.power)) power.set(number(s.power, 0), s.powerMax > 0 ? a.getString(R.string.perf_of, number(s.powerMax, 0) + " W") : "W", a.getString(R.string.perf_gpu), s.powerMax > 0 ? s.power / s.powerMax : Float.NaN);
        else power.none(s.asleep ? a.getString(R.string.perf_asleep) : none);

        int first = first(a), second = second(a);
        SpannableStringBuilder b = new SpannableStringBuilder();
        legend(b, first, a.getString(R.string.perf_gpu) + " " + percent(s.gpu) + " %");
        b.append("   ");
        legend(b, second, a.getString(R.string.perf_cpu) + " " + percent(s.cpu) + " %");
        load.setText(b);
        loadCurve.set(100, new float[]{25, 50, 75, 100}, monitor.curve(x -> x.gpu), monitor.curve(x -> x.cpu));
    }

    private void showSystem(Monitor.Sample s) {
        String none = a.getString(R.string.unknown);
        about.setText((s.startedMs < 0 ? "" : a.getString(R.string.perf_since, time(s.startedMs / 1000)) + " · ") + a.getString(R.string.perf_system_text));
        if (s.startMs < 0) start.none(none);
        else start.set(number(s.startMs / 1000f, 1), a.getString(R.string.perf_seconds), a.getString(R.string.perf_start_text), Float.NaN);
        ActivityManager.MemoryInfo m = new ActivityManager.MemoryInfo();
        a.getSystemService(ActivityManager.class).getMemoryInfo(m);
        if (s.pss < 0) ram.none(none);
        else ram.set(size(s.pss)[0], size(s.pss)[1], a.getString(R.string.perf_with_apps, String.join(" ", size(s.pssWithApps))) + "\n"
                + a.getString(R.string.perf_of, gb(m.totalMem) + " GB"), s.pss / (float) m.totalMem);
        String threads = a.getString(R.string.perf_threads, s.cpus);
        if (Float.isNaN(s.appCpu)) cpu.none(s.pss < 0 ? none : threads);
        else cpu.set(percent(s.appCpu), "%", threads, s.appCpu / 100);
    }

    private static void legend(SpannableStringBuilder b, int color, String text) {
        int from = b.length();
        b.append("● ");
        b.setSpan(new ForegroundColorSpan(color), from, from + 1, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE);
        b.append(text);
    }

    private void showApp(Monitor.Sample s) {
        FrameStats minute = monitor.minute();
        boolean on = s.pss >= 0;
        about.setText(!on ? a.getString(R.string.perf_not_running) : (!s.window ? a.getString(R.string.perf_no_window) : s.startedMs < 0 ? "" : a.getString(R.string.perf_since, time(s.startedMs / 1000)))
                + (facts.isEmpty() ? "" : " · " + facts));
        fps.setText(Float.isNaN(s.fps) || !on ? "–" : number(s.fps, 0));
        fpsText.setText(on && s.drawn > s.fps + 1 ? a.getString(R.string.perf_drawn, Math.round(s.drawn)) : a.getString(R.string.perf_last_minute));
        average.setText(minute.count() == 0 ? "–" : number(minute.average(), 0));
        low.setText(minute.count() == 0 ? "–" : number(minute.low(), 0));
        float l = monitor.latency();
        latency.setText(Float.isNaN(l) ? "–" : number(l, 0) + " ms");
        Monitor r = Monitor.recorded();
        record.setText(r == null ? "●  " + a.getString(R.string.perf_record) : "■  " + a.getString(R.string.perf_stop) + "  " + android.text.format.DateUtils.formatElapsedTime(r.recording.runningS()));
        record.setEnabled(on || r != null);

        float hz = a.getDisplay() == null ? 60 : a.getDisplay().getMode().getRefreshRate();
        float[] rate = monitor.curve(500_000, false), times = monitor.curve(250_000, true);
        float top = Curve.round(Math.max(hz, most(rate)) * 0.98f);
        fpsCurve.set(top, new float[]{top / 4, top / 2, top * 3 / 4, top}, rate);
        float period = 1000 / hz, typical = minute.count() == 0 ? period : 1000 / minute.average();
        float high = Curve.round(Math.min(most(times), 4 * typical));
        high = Math.max(high, Curve.round(2.2f * typical));
        timeCurve.set(high, new float[]{high / 2, high}, times);
        latencyText.setText(Float.isNaN(l) ? a.getString(R.string.perf_no_input) : a.getString(R.string.perf_latency_text, Curve.number(l)));
        float[] late = monitor.latencyCurve();
        float wait = Curve.round(Math.max(20, most(late)));
        latencyCurve.set(wait, new float[]{wait / 2, wait}, late);
    }

    private static float most(float[] v) {
        float m = 0;
        for (int i = 1; i < v.length; i += 2) if (v[i] > m) m = v[i];
        return m;
    }

    /** «24 min», «1 hr 5 min», «40 sec» in the user's language. */
    static String time(long s) {
        MeasureFormat f = MeasureFormat.getInstance(Locale.getDefault(), MeasureFormat.FormatWidth.SHORT);
        if (s < 60) return f.format(new Measure(s, MeasureUnit.SECOND));
        if (s < 3600) return f.format(new Measure(s / 60, MeasureUnit.MINUTE));
        return f.formatMeasures(new Measure(s / 3600, MeasureUnit.HOUR), new Measure(s / 60 % 60, MeasureUnit.MINUTE));
    }
}

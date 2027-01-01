package io.github.jimbambuli.ahl.settings;

import android.appwidget.AppWidgetHost;
import android.content.BroadcastReceiver;
import android.content.ClipData;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.view.DragEvent;
import android.view.Gravity;
import android.view.View;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.activity.EdgeToEdge;
import androidx.activity.OnBackPressedCallback;
import androidx.activity.result.ActivityResultLauncher;
import androidx.activity.result.contract.ActivityResultContracts;
import androidx.annotation.NonNull;
import androidx.appcompat.app.AppCompatActivity;
import androidx.core.graphics.Insets;
import androidx.core.view.ViewCompat;
import androidx.core.view.WindowInsetsCompat;
import androidx.slidingpanelayout.widget.SlidingPaneLayout;

import com.google.android.material.dialog.MaterialAlertDialogBuilder;
import com.google.android.material.snackbar.Snackbar;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** AHL Settings: list of pages and the page shown, side by side from 720 dp as in AOSP Settings. */
public class MainActivity extends AppCompatActivity {
    /** The list's pages in their order, the same in every language; group: pages of one subject, set apart by a gap. A planned one is not shown yet. */
    enum Section {
        APPS(R.id.page_apps, R.string.page_apps, R.drawable.ic_page_apps, 1, false),
        GOOGLE(R.id.page_google, R.string.page_google, R.drawable.ic_page_google, 1, false),
        UPDATES(R.id.page_updates, R.string.page_updates, R.drawable.ic_page_updates, 1, false),
        DISPLAY(R.id.page_display, R.string.page_display, R.drawable.ic_page_display, 2, false),
        INPUT(R.id.page_input, R.string.page_input, R.drawable.ic_page_input, 2, false),
        DESKTOP(R.id.page_desktop, R.string.page_desktop, R.drawable.ic_page_desktop, 2, false),
        DEVICES(R.id.page_devices, R.string.page_devices, R.drawable.ic_page_devices, 3, false),
        LOCATION(R.id.page_location, R.string.location, R.drawable.ic_page_location, 3, false),
        PRIVACY(R.id.page_privacy, R.string.page_privacy, R.drawable.ic_page_privacy, 3, false),
        PERFORMANCE(R.id.page_performance, R.string.page_performance, R.drawable.ic_page_performance, 4, false),
        STORAGE(R.id.page_storage, R.string.page_storage, R.drawable.ic_page_storage, 4, false),
        TROUBLESHOOTING(R.id.page_troubleshooting, R.string.page_troubleshooting, R.drawable.ic_page_troubleshooting, 4, false),
        ABOUT(R.id.page_about, R.string.about, R.drawable.ic_page_about, 5, false);

        final int id, title, icon, group;
        final boolean planned;

        Section(int id, int title, int icon, int group, boolean planned) {
            this.id = id;
            this.title = title;
            this.icon = icon;
            this.group = group;
            this.planned = planned;
        }
    }

    // process-wide: the activity is relaunched (density, language) while work runs
    static final ExecutorService work = Executors.newSingleThreadExecutor();
    // per-app settings calls may wait for the desktop; keep them off the list's path
    static final ExecutorService config = Executors.newSingleThreadExecutor();
    private static MainActivity shown;
    final Handler ui = new Handler(Looper.getMainLooper());
    AppSettingsStore settings;
    private Panes panes;
    private FrameLayout pageView;
    private TextView pageTitle;
    private Section section;
    private Quit quit;
    private final ArrayDeque<Page> pages = new ArrayDeque<>();  // shown page first
    private final List<View> navRows = new ArrayList<>();
    String selected;  // app whose details are shown, for a restart
    private android.content.SharedPreferences remembered;
    private OnBackPressedCallback back;
    private Snackbar limitsBar;  // the self-test's message, while shown
    private Snackbar installBar;  // the installation under way
    private final ActivityResultLauncher<String[]> pick =
            registerForActivityResult(new ActivityResultContracts.OpenMultipleDocuments(), Installs::install);

    /** The broker reports an app crash (ApplicationExitInfo reason, exit code or signal) and may hand over a PendingIntent for its logs. */
    static final String ACTION_APP_ENDED = "io.github.jimbambuli.ahl.settings.APP_ENDED";
    static final String EXTRA_PACKAGE = "package", EXTRA_REASON = "reason", EXTRA_EXIT_CODE = "exit_code", EXTRA_SIGNAL = "signal",
            EXTRA_OPEN_LOGS = "open_logs";

    private final BroadcastReceiver appEnded = new BroadcastReceiver() {
        @Override
        public void onReceive(Context c, Intent i) {
            crashed(i.getStringExtra(EXTRA_PACKAGE), i.getStringExtra(EXTRA_REASON), i.getIntExtra(EXTRA_EXIT_CODE, -1), i.getIntExtra(EXTRA_SIGNAL, 0),
                    i.getParcelableExtra(EXTRA_OPEN_LOGS, android.app.PendingIntent.class));
        }
    };

    private final BroadcastReceiver packages = new BroadcastReceiver() {
        @Override
        public void onReceive(Context c, Intent i) {
            for (Page p : pages) p.packagesChanged();
        }
    };

    @Override
    protected void onCreate(Bundle state) {
        EdgeToEdge.enable(this);
        super.onCreate(state);
        shown = this;
        Installs.start(this);
        remembered = getSharedPreferences("window-state", MODE_PRIVATE);
        selected = state != null ? state.getString("selected") : remembered.getString("selected", null);
        settings = new AppSettingsStore(getContentResolver());
        setContentView(R.layout.activity_main);
        if (state == null) new AppWidgetHost(this, 1024).deleteHost();  // widgets placed by a version that showed them
        if (state == null) selfTestAtStart();
        panes = findViewById(R.id.panes);
        ViewCompat.setOnApplyWindowInsetsListener(panes, (v, insets) -> {
            Insets bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() | WindowInsetsCompat.Type.displayCutout());
            v.setPadding(bars.left, bars.top, bars.right, bars.bottom);
            return WindowInsetsCompat.CONSUMED;
        });
        pageView = findViewById(R.id.page);
        pageTitle = findViewById(R.id.page_title);
        ((TextView) findViewById(R.id.head_version)).setText(getString(R.string.head_version, ahlVersion()));
        findViewById(R.id.back).setOnClickListener(v -> goBack());
        panes.setOnDragListener(this::onDrag);
        nav();

        back = new OnBackPressedCallback(false) {
            @Override
            public void handleOnBackPressed() {
                goBack();
            }
        };
        getOnBackPressedDispatcher().addCallback(this, back);
        panes.addPanelSlideListener(new SlidingPaneLayout.SimplePanelSlideListener() {
            @Override
            public void onPanelOpened(@NonNull View p) {
                updateBack();
            }

            @Override
            public void onPanelClosed(@NonNull View p) {
                quit.load();
                updateBack();
            }
        });
        panes.addOnLayoutChangeListener((v, l, t, r, b, ol, ot, or, ob) -> updateBack());

        registerReceiver(appEnded, new IntentFilter(ACTION_APP_ENDED), RECEIVER_NOT_EXPORTED);
        IntentFilter pf = new IntentFilter();
        pf.addAction(Intent.ACTION_PACKAGE_ADDED);
        pf.addAction(Intent.ACTION_PACKAGE_CHANGED);
        pf.addAction(Intent.ACTION_PACKAGE_REMOVED);
        pf.addAction(Intent.ACTION_PACKAGE_DATA_CLEARED);
        pf.addDataScheme("package");
        registerReceiver(packages, pf, RECEIVER_EXPORTED);

        // recreate (e.g. light/dark) keeps the page
        Section s = Section.APPS;
        try {
            s = Section.valueOf(state != null ? state.getString("section", "APPS") : remembered.getString("section", "APPS"));
        } catch (IllegalArgumentException e) {
            // a page of another version
        }
        if (s.planned) s = Section.APPS;
        // "section" is written from the first start on: a world with it, or with apps, has been in use
        boolean first = state == null && !remembered.contains("section") && plain(getIntent()) && !Apps.byUser(this, List.of());
        open(s, state != null && state.getBoolean("page_open"));
        if (first || state != null && state.getBoolean("first_steps")) {
            pages.push(new FirstStepsPage(this));
            show(pages.peek());
            if (first) panes.openPane();
            updateBack();
        }
        if (state != null && selected != null && s == Section.APPS) AppsPage.reopen(this, selected);
        handleView(getIntent());
        Installs.shown(this);
        if (state == null) {
            Installs.opened();
            AhlUpdate.opened(this);
        }
    }

    private void nav() {
        LinearLayout nav = findViewById(R.id.nav);
        int group = 1;
        for (Section s : Section.values()) {
            if (s.planned) continue;
            if (s == Section.ABOUT) Ui.line(nav);
            else if (s.group != group) nav.addView(new android.widget.Space(this), new LinearLayout.LayoutParams(-1, Ui.size(this, R.dimen.nav_gap)));
            group = s.group;
            LinearLayout r = navRow(nav, s.id, s.icon, Ui.text(this, getString(s.title), com.google.android.material.R.attr.textAppearanceBodyLarge), v -> open(s, true));
            r.setTag(s);
            navRows.add(r);
        }
        quit = new Quit(this);
        LinearLayout texts = new LinearLayout(this);
        texts.setOrientation(LinearLayout.VERTICAL);
        texts.addView(Ui.text(this, getString(R.string.quit), com.google.android.material.R.attr.textAppearanceBodyLarge));
        texts.addView(quit.why);
        navRow(nav, R.id.quit, R.drawable.ic_quit, texts, v -> quit.ask());
    }

    private LinearLayout navRow(LinearLayout nav, int id, int image, View text, View.OnClickListener click) {
        LinearLayout r = new LinearLayout(this);
        r.setId(id);
        r.setGravity(Gravity.CENTER_VERTICAL);
        r.setMinimumHeight(Ui.size(this, R.dimen.nav_row));
        r.setPadding(Ui.dp(this, 16), 0, Ui.dp(this, 24), 0);
        r.setBackgroundResource(R.drawable.nav_background);
        r.setFocusable(true);
        r.setClickable(true);
        ImageView icon = new ImageView(this);
        icon.setImageResource(image);
        icon.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        r.addView(icon, new LinearLayout.LayoutParams(Ui.dp(this, 24), Ui.dp(this, 24)));
        text.setPadding(Ui.dp(this, 12), 0, 0, 0);
        r.addView(text, new LinearLayout.LayoutParams(0, -2, 1));
        r.setOnClickListener(click);
        nav.addView(r, new LinearLayout.LayoutParams(-1, -2));
        return r;
    }

    void open(Section s, boolean show) {
        if (s != section) {
            while (!pages.isEmpty()) pages.pop().gone();
            section = s;
            remembered.edit().putString("section", s.name()).apply();
            Page p = create(s);
            pages.push(p);
            show(p);
        } else {
            while (pages.size() > 1) pop();
        }
        for (View r : navRows) r.setActivated(r.getTag() == s);
        if (show) panes.openPane();
        updateBack();
    }

    private Page create(Section s) {
        switch (s) {
            case LOCATION: return new LocationPage(this);
            case INPUT: return new InputPage(this);
            case DEVICES: return new DevicesPage(this);
            case DISPLAY: return new DisplayPage(this);
            case PRIVACY: return new PrivacyPage(this);
            case GOOGLE: return new GooglePage(this);
            case DESKTOP: return new DesktopPage(this);
            case PERFORMANCE: return new PerformancePage(this);
            case TROUBLESHOOTING: return new TroubleshootingPage(this);
            case STORAGE: return new StoragePage(this);
            case UPDATES: return new UpdatesPage(this);
            case ABOUT: return new AboutPage(this);
            default: return new AppsPage(this);
        }
    }

    void push(Page p) {
        pages.push(p);
        show(p);
        panes.openPane();
        updateBack();
    }

    void close(Page p) {
        if (pages.peek() != p || pages.size() < 2) return;
        pop();
        updateBack();
    }

    private void pop() {
        pages.pop().gone();
        show(pages.peek());
    }

    private void show(Page p) {
        if (p.showsSetup() && limitsBar != null) limitsBar.dismiss();
        pageView.removeAllViews();
        View v = p.create(pageView);
        v.setId(p.id());
        pageView.addView(v, new FrameLayout.LayoutParams(-1, -1));
        pageTitle.setText(p.title());
    }

    void reshow() {
        Page p = pages.peek();
        if (p != null) show(p);
    }

    Page page() {
        return pages.peek();
    }

    /** Back: the page below, else (narrow window) the page list. */
    private void goBack() {
        if (pages.size() > 1) {
            pop();
            updateBack();
        } else if (panes.isSlideable()) {
            panes.closePane();
        }
    }

    private void updateBack() {
        boolean over = panes.isSlideable();
        // SlidingPaneLayout leaves the list visible under the page: Tab and screen readers would go to it
        View list = findViewById(R.id.list_pane);
        if (!over) list.setVisibility(View.VISIBLE);
        else if (panes.isOpen()) list.setVisibility(View.INVISIBLE);
        boolean can = pages.size() > 1 || (over && panes.isOpen());
        back.setEnabled(can);
        findViewById(R.id.back).setVisibility(can ? View.VISIBLE : View.GONE);
    }

    @Override
    protected void onNewIntent(@NonNull Intent intent) {
        super.onNewIntent(intent);
        handleView(intent);
        Installs.opened();
        AhlUpdate.opened(this);
    }

    /** Started as an app, not for a file, a page or a setup. */
    private static boolean plain(Intent i) {
        return i.getData() == null && !i.hasExtra("page") && !by(i, ".Setup");
    }

    /** Started by this alias, which only holders of INSTALL_PACKAGES may start: the shell. */
    private static boolean by(Intent i, String alias) {
        return i.getComponent() != null && i.getComponent().getClassName().endsWith(alias);
    }

    /** A file opened on the desktop (alias Open), or Aurora Store or microG to set up (alias Setup). */
    private void handleView(Intent intent) {
        if (by(intent, ".Setup")) {
            boolean microg = "microg".equals(intent.getStringExtra("setup"));
            Installs.setup(microg ? Installs.MICROG_NAME : Installs.AURORA_NAME, microg, false,
                    intent.getParcelableExtra("answer", android.os.Messenger.class));
            intent.setComponent(getComponentName());
            return;
        }
        String page = intent.getStringExtra("page");  // a page by name, `am start --es page STORAGE`
        if (page != null) {
            for (Section s : Section.values()) if (!s.planned && s.name().equalsIgnoreCase(page)) open(s, true);
            intent.removeExtra("page");
        }
        if (by(intent, ".Open") && intent.getData() != null) {
            Installs.confirm(List.of(intent.getData()));
            intent.setComponent(getComponentName());
        }
    }

    @Override
    protected void onSaveInstanceState(@NonNull Bundle out) {
        super.onSaveInstanceState(out);
        out.putString("selected", selected);
        out.putString("section", section.name());
        out.putBoolean("page_open", panes.isOpen());
        out.putBoolean("first_steps", pages.peek() instanceof FirstStepsPage);
    }

    void selected(String pkg) {
        selected = pkg;
        remembered.edit().putString("selected", pkg).apply();
    }

    android.content.SharedPreferences remembered() {
        return remembered;
    }

    @Override
    protected void onResume() {
        super.onResume();
        Page p = pages.peek();
        if (p != null) p.resumed();
    }

    /** Back from another window: what runs may be another. */
    @Override
    public void onWindowFocusChanged(boolean focus) {
        super.onWindowFocusChanged(focus);
        if (focus) quit.load();
    }

    void loadRunning() {
        quit.load();
    }

    /** Why AHL runs, on the open page too. */
    void running(String why) {
        Page p = pages.peek();
        if (p != null) p.running(why);
    }

    @Override
    protected void onDestroy() {
        unregisterReceiver(packages);
        unregisterReceiver(appEnded);
        while (!pages.isEmpty()) pages.pop().gone();
        if (shown == this) shown = null;
        Installs.gone(this);
        super.onDestroy();
    }

    void pickApks() {
        try {
            pick.launch(new String[]{"*/*"});
        } catch (android.content.ActivityNotFoundException e) {
            message(getString(R.string.no_file_picker));
        }
    }

    /** AHL's version, as installed; an older runtime does not tell it */
    String ahlVersion() {
        String v = prop("version");
        return v.equals(getString(R.string.unknown)) ? versionName() : v;
    }

    /** this app's version */
    String versionName() {
        try {
            return getPackageManager().getPackageInfo(getPackageName(), 0).versionName;
        } catch (PackageManager.NameNotFoundException e) {
            return getString(R.string.unknown);
        }
    }

    View picker;   // the open AppPicker's

    /** `dumpsys activity top` (tests): window texts the view dump leaves out, one per line: id, class, [x]/[o] switch state, text. */
    @Override
    public void dump(@NonNull String prefix, java.io.FileDescriptor fd, @NonNull java.io.PrintWriter writer, String[] args) {
        super.dump(prefix, fd, writer, args);
        writer.println(prefix + "AHL Settings texts:");
        texts(prefix + "  ", getWindow().getDecorView(), "-", writer);
        if (picker != null) texts(prefix + "  ", picker, "-", writer);
    }

    private void texts(String prefix, View v, String near, java.io.PrintWriter w) {
        if (v.getVisibility() != View.VISIBLE) return;
        if (v.getId() != View.NO_ID) {
            try {
                near = getResources().getResourceEntryName(v.getId());
            } catch (android.content.res.Resources.NotFoundException e) {
                // a generated id keeps the parent's name
            }
        }
        if (v instanceof TextView t && (t.getText().length() > 0 || t instanceof android.widget.CompoundButton)) {
            String state = t instanceof android.widget.CompoundButton c ? " [" + (c.isChecked() ? "x" : "o") + (c.isEnabled() ? "]" : "-]") : "";
            w.println(prefix + near + " " + v.getClass().getSimpleName() + state + " " + t.getText().toString().replace("\n", "\\n"));
        }
        if (v instanceof android.view.ViewGroup g) for (int i = 0; i < g.getChildCount(); i++) texts(prefix, g.getChildAt(i), near, w);
    }

    String prop(String name) {
        try {
            String v = (String) Class.forName("android.os.SystemProperties").getMethod("get", String.class)
                    .invoke(null, "ro.ahl.build." + name);
            if (v != null && !v.isEmpty()) return v;
        } catch (ReflectiveOperationException e) {
            // not this runtime
        }
        return getString(R.string.unknown);
    }

    /** The runtime's self-test: its ro.ahl.* properties (not ro.ahl.build.*) via getprop, since no API lists them. */
    String selfTest() {
        StringBuilder b = new StringBuilder(getString(R.string.self_test));
        int n = b.length();
        try {
            Process p = new ProcessBuilder("/system/bin/getprop").start();
            try (java.io.BufferedReader r = new java.io.BufferedReader(
                    new java.io.InputStreamReader(p.getInputStream(), java.nio.charset.StandardCharsets.UTF_8))) {
                for (String l; (l = r.readLine()) != null;) {
                    int e = l.indexOf("]: [");
                    if (!l.startsWith("[ro.ahl.") || l.startsWith("[ro.ahl.build.") || e < 0 || !l.endsWith("]")) continue;
                    b.append('\n').append(l, 8, e).append(": ").append(l, e + 4, l.length() - 1);
                }
            }
            p.waitFor();
        } catch (java.io.IOException e) {
            // no getprop: not this runtime
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
        return b.length() > n ? b.toString() : b.append('\n').append(getString(R.string.self_test_none)).toString();
    }

    /** Self-test at start: says in one sentence what the world runs without, again only when that has changed since the user's OK. */
    private void selfTestAtStart() {
        work.execute(() -> {
            Backups.ended(this, t -> remembered.edit().putString("backup", t).apply(), remembered.getString("backup", null));
            List<String> limits = settings.limits(getPackageName());
            if (limits == null) return;
            String known = String.join(",", limits);
            if (known.equals(remembered.getString("limits", ""))) return;
            if (limits.isEmpty()) { remembered.edit().remove("limits").apply(); return; }
            String text = limitsText(limits);
            if (text == null) return;
            android.util.Log.i("AhlSettings", "self-test: " + limits);
            ui.post(() -> {
                if (isDestroyed() || shown == null || shown.page() instanceof FirstStepsPage) return;  // that page shows them itself
                Snackbar b = Snackbar.make(shown.panes, text, Snackbar.LENGTH_INDEFINITE)
                        .setAction(android.R.string.ok, v -> limitsRead(known));
                TextView t = b.getView().findViewById(com.google.android.material.R.id.snackbar_text);
                if (t != null) t.setMaxLines(6);
                b.show();
                shown.limitsBar = b;
            });
        });
    }

    /** The world's limits in a sentence, null if there are none to tell. */
    private String limitsText(List<String> limits) {
        List<String> parts = new ArrayList<>();
        for (String l : limits) {
            int r = l.equals("sound") ? R.string.limit_sound : l.equals("gpu") ? R.string.limit_gpu
                    : l.equals("isolated") ? R.string.limit_isolated : l.equals("apps") ? R.string.limit_apps : 0;
            if (r != 0) parts.add(getString(r));
        }
        return parts.isEmpty() ? null : getString(R.string.limits, String.join(", ", parts));
    }

    /** Hands over the world's limits: as they are remembered, and in a sentence (null: none). */
    void limits(java.util.function.BiConsumer<String, String> to) {
        config.execute(() -> {
            List<String> limits = settings.limits(getPackageName());
            if (limits == null) return;
            String text = limitsText(limits);
            ui.post(() -> {
                if (!isDestroyed()) to.accept(String.join(",", limits), text);
            });
        });
    }

    /** The user has read these limits: told again only when they change. */
    void limitsRead(String known) {
        remembered.edit().putString("limits", known).apply();
    }

    /** The app's error report (null: the world's): the broker's zip, shown before it is saved. */
    void createReport(String pkg) {
        work.execute(() -> {
            byte[] zip = settings.report(pkg != null ? pkg : getPackageName());
            String[] named = zip == null ? null : contents(zip);
            ui.post(() -> {
                if (isDestroyed()) return;
                if (named == null) { message(getString(R.string.report_none)); return; }
                android.text.SpannableStringBuilder m = new android.text.SpannableStringBuilder(getString(R.string.report_text)).append("\n\n");
                int from = m.length();
                m.append(named[1]);
                m.setSpan(new android.text.style.TypefaceSpan("monospace"), from, m.length(), android.text.Spanned.SPAN_EXCLUSIVE_EXCLUSIVE);
                new MaterialAlertDialogBuilder(this).setTitle(R.string.report).setMessage(m)
                        .setNegativeButton(android.R.string.cancel, null)
                        .setPositiveButton(R.string.report_save, (d, w) -> saveReport(zip, named[0] + ".zip")).show();
            });
        });
    }

    private static String[] contents(byte[] zip) {
        try (java.util.zip.ZipInputStream z = new java.util.zip.ZipInputStream(new java.io.ByteArrayInputStream(zip))) {
            for (java.util.zip.ZipEntry e; (e = z.getNextEntry()) != null; ) {
                if (!e.getName().endsWith("/CONTENTS.txt")) continue;
                return new String[]{e.getName().substring(0, e.getName().indexOf('/')), new String(z.readAllBytes(), java.nio.charset.StandardCharsets.UTF_8)};
            }
        } catch (java.io.IOException e) {
            // not a zip
        }
        return null;
    }

    private void saveReport(byte[] zip, String name) {
        saveFile(zip, name, R.string.report, R.string.report_saved, R.string.report_not_saved);
    }

    /** Lets the user save it where the desktop's file dialog says. */
    void saveFile(byte[] data, String name, int title, int saved, int notSaved) {
        android.os.Messenger answer = new android.os.Messenger(new Handler(Looper.getMainLooper(), m -> {
            if (m.what == 0) message(getString(saved));
            else if (m.what == 2) message(getString(notSaved, name));
            return true;
        }));
        work.execute(() -> {
            if (!settings.save(getPackageName(), data, name, getString(title), answer))
                ui.post(() -> message(getString(notSaved, name)));
        });
    }

    void confirmSetup(int title, int text, String name, boolean microg) {
        new MaterialAlertDialogBuilder(this).setTitle(title).setMessage(text)
                .setNegativeButton(R.string.not_now, null)
                .setPositiveButton(R.string.set_up, (d, w) -> Installs.setup(name, microg, false)).show();
    }

    void confirmMicrogUpdate() {
        new MaterialAlertDialogBuilder(this).setTitle(R.string.update_microg_q).setMessage(R.string.update_microg_text)
                .setNegativeButton(R.string.not_now, null)
                .setPositiveButton(R.string.update, (d, w) -> Installs.setup(Installs.MICROG_NAME, true, true)).show();
    }

    private boolean onDrag(View v, DragEvent e) {
        switch (e.getAction()) {
            case DragEvent.ACTION_DRAG_STARTED:
                return e.getClipDescription() != null && e.getClipDescription().getMimeTypeCount() > 0;
            case DragEvent.ACTION_DROP:
                if (requestDragAndDropPermissions(e) == null) return false;
                ClipData clip = e.getClipData();
                List<Uri> uris = new ArrayList<>();
                for (int i = 0; clip != null && i < clip.getItemCount(); i++) {
                    if (clip.getItemAt(i).getUri() != null) uris.add(clip.getItemAt(i).getUri());
                }
                if (uris.stream().allMatch(u -> Installs.DESKTOP_FILES.equals(u.getAuthority()))) Installs.install(uris);
                else Installs.confirm(uris);   // out of an app's window: it chose what to give
                return !uris.isEmpty();
            default:
                return true;
        }
    }

    String crashMeaning(String reason, int exitCode, int signal) {
        if (reason == null) return null;
        switch (reason) {
            case "crash": return getString(R.string.exit_10);
            case "anr": return getString(R.string.crash_anr);
            case "low_memory": return getString(R.string.crash_low_memory);
            case "native":
                if (signal <= 0 && exitCode > 128) signal = exitCode - 128;
                return getString(R.string.sig_other, signal);
            default: return null;
        }
    }

    private void crashed(String pkg, String reason, int exitCode, int signal, android.app.PendingIntent openLogs) {
        String meaning = crashMeaning(reason, exitCode, signal);
        if (meaning == null || pkg == null) return;
        String label = pkg;
        try {
            label = getPackageManager().getApplicationLabel(getPackageManager().getApplicationInfo(pkg, 0)).toString();
        } catch (PackageManager.NameNotFoundException ignored) {
            // the package name stands for the app
        }
        MaterialAlertDialogBuilder d = new MaterialAlertDialogBuilder(this).setTitle(getString(R.string.crashed, label))
                .setMessage(meaning).setNegativeButton(R.string.close, null);
        if (openLogs != null) {
            d.setPositiveButton(R.string.open_logs, (x, w) -> {
                try {
                    openLogs.send();
                } catch (android.app.PendingIntent.CanceledException e) {
                    message(getString(R.string.cannot_open_logs));
                }
            });
        }
        d.show();
    }

    /** A page of the system: a message, not a crash, when no activity handles it. */
    void openSystemPage(Intent page) {
        try {
            startActivity(page);
        } catch (android.content.ActivityNotFoundException e) {
            message(getString(R.string.no_system_page));
        }
    }

    /** An address in the desktop's browser. */
    void browse(String address) {
        openSystemPage(new Intent(Intent.ACTION_VIEW, android.net.Uri.parse(address)));
    }

    /** An app was installed: the page Apps shows its details. */
    void installed(String pkg) {
        for (Page p : pages) p.packagesChanged();
        if (pkg != null && section == Section.APPS && pages.size() == 1) AppsPage.reopen(this, pkg);
    }

    /** The daily look found a newer microG: its row on the pages that have it, else a message that leads there. */
    void newerMicrog() {
        if (section == Section.GOOGLE || section == Section.UPDATES) page().packagesChanged();
        else message(getString(R.string.google_newer), R.string.page_google, () -> open(Section.GOOGLE, true));
    }

    /** The window shown, null if there is none. */
    static MainActivity shown() {
        return shown;
    }

    static void message(String text) {
        if (shown != null) Snackbar.make(shown.panes, text, Snackbar.LENGTH_LONG).show();
    }

    /** Shown until the installation ends (null); a short message takes its place for a while. */
    void installing(String text) {
        if (text == null) {
            if (installBar != null) installBar.dismiss();
            installBar = null;
            return;
        }
        if (installBar != null) {
            installBar.setText(text);
            return;
        }
        installBar = Snackbar.make(panes, text, Snackbar.LENGTH_INDEFINITE).addCallback(new Snackbar.Callback() {
            @Override
            public void onDismissed(Snackbar b, int event) {
                if (b != installBar || event != DISMISS_EVENT_CONSECUTIVE) return;
                installBar = null;
                ui.postDelayed(Installs::showWorking, 3000);
            }
        });
        TextView t = installBar.getView().findViewById(com.google.android.material.R.id.snackbar_text);
        if (t != null) t.setMaxLines(4);
        installBar.show();
    }

    static void message(String text, int action, Runnable run) {
        if (shown != null) Snackbar.make(shown.panes, text, Snackbar.LENGTH_LONG).setAction(action, v -> run.run()).show();
    }
}

package io.github.jimbambuli.ahl.settings;

import android.content.BroadcastReceiver;
import android.content.ClipData;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageInfo;
import android.content.pm.PackageInstaller;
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

import java.io.File;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** AHL Settings: list of pages and the page shown, side by side from 720 dp as in AOSP Settings. */
public class MainActivity extends AppCompatActivity {
    /** The list's pages; a planned one is not shown yet. */
    enum Section {
        APPS(R.id.page_apps, R.string.page_apps, R.drawable.ic_page_apps, true, false),
        LOCATION(R.id.page_location, R.string.location, R.drawable.ic_page_location, true, false),
        INPUT(R.id.page_input, R.string.page_input, R.drawable.ic_page_input, false, false),
        DEVICES(R.id.page_devices, R.string.page_devices, R.drawable.ic_page_devices, false, false),
        DISPLAY(R.id.page_display, R.string.page_display, R.drawable.ic_page_display, true, false),
        PRIVACY(R.id.page_privacy, R.string.page_privacy, R.drawable.ic_page_privacy, false, false),
        GOOGLE(R.id.page_google, R.string.page_google, R.drawable.ic_page_google, true, false),
        DESKTOP(R.id.page_desktop, R.string.page_desktop, R.drawable.ic_page_desktop, false, false),
        PERFORMANCE(R.id.page_performance, R.string.page_performance, R.drawable.ic_page_performance, true, false),
        TROUBLESHOOTING(R.id.page_troubleshooting, R.string.page_troubleshooting, R.drawable.ic_page_troubleshooting, false, false),
        STORAGE(R.id.page_storage, R.string.page_storage, R.drawable.ic_page_storage, true, false),
        UPDATES(R.id.page_updates, R.string.page_updates, R.drawable.ic_page_updates, false, false),
        ABOUT(R.id.page_about, R.string.about, R.drawable.ic_page_about, true, false);

        final int id, title, icon;
        final boolean group, planned;

        Section(int id, int title, int icon, boolean group, boolean planned) {
            this.id = id;
            this.title = title;
            this.icon = icon;
            this.group = group;
            this.planned = planned;
        }
    }

    // of the process, not of one activity: it is relaunched (another density, language ...) while work runs, and the work
    // begun before ends after that
    static final ExecutorService work = Executors.newSingleThreadExecutor();
    // the calls to the system's provider of the per-app settings (AppSettingsStore): it may wait for the desktop (its
    // portal: menu entries), and the list, data sizes and permissions do not wait behind that
    static final ExecutorService config = Executors.newSingleThreadExecutor();
    private static MainActivity shown;  // the newest
    final Handler ui = new Handler(Looper.getMainLooper());
    AppSettingsStore settings;
    private SlidingPaneLayout panes;
    private FrameLayout pageView;
    private TextView pageTitle;
    private Section section;
    private final ArrayDeque<Page> pages = new ArrayDeque<>();   // the shown page first, the ones it lies over after it
    private final List<View> navRows = new ArrayList<>();
    String selected;                   // the app whose details are shown (Apps), for a new start of the activity
    private android.content.SharedPreferences remembered;    // what the window remembers: the page, sort order and app
    private OnBackPressedCallback back;
    private static final java.util.ArrayDeque<File> setupQueue = new java.util.ArrayDeque<>();
    private static File setupDir;      // the downloaded setup APKs while they are installed
    private static String setupName;   // the setup under way (Aurora Store, microG), for its outcome
    private static String setupFailure;   // why it failed (English, for the log), or null
    private Runnable afterSetup;       // an install that waits for microG's setup (microgFirst)
    private static String openAfter;   // installed from outside (VIEW): Open is offered once it is installed

    private final ActivityResultLauncher<String[]> pick =
            registerForActivityResult(new ActivityResultContracts.OpenMultipleDocuments(), this::install);

    private final BroadcastReceiver installStatus = new BroadcastReceiver() {
        @Override
        public void onReceive(Context c, Intent i) {
            onInstallStatus(i);
        }
    };

    /** The broker tells that an app crashed (reason: crash, native, anr or low_memory, as Android's ApplicationExitInfo has
     *  it; exit code, or the signal that ended it) and may hand over a PendingIntent that opens the folder with the app's logs. */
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
        EdgeToEdge.enable(this);   // status and navigation bar icons follow light/dark
        super.onCreate(state);
        shown = this;
        remembered = getSharedPreferences("window-state", MODE_PRIVATE);
        selected = state != null ? state.getString("selected") : remembered.getString("selected", null);
        settings = new AppSettingsStore(getContentResolver());
        setContentView(R.layout.activity_main);
        if (state == null) Widgets.restore(this);   // the widgets of the last session, each in its window
        if (state == null) selfTestAtStart();
        panes = findViewById(R.id.panes);
        ViewCompat.setOnApplyWindowInsetsListener(panes, (v, insets) -> {
            Insets bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() | WindowInsetsCompat.Type.displayCutout());
            v.setPadding(bars.left, bars.top, bars.right, bars.bottom);
            return WindowInsetsCompat.CONSUMED;
        });
        pageView = findViewById(R.id.page);
        pageTitle = findViewById(R.id.page_title);
        ((TextView) findViewById(R.id.head_version)).setText(getString(R.string.head_version, versionName()));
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
                updateBack();
            }
        });
        panes.addOnLayoutChangeListener((v, l, t, r, b, ol, ot, or, ob) -> updateBack());

        registerReceiver(installStatus, new IntentFilter(Installer.ACTION_STATUS), RECEIVER_NOT_EXPORTED);
        registerReceiver(appEnded, new IntentFilter(ACTION_APP_ENDED), RECEIVER_NOT_EXPORTED);
        IntentFilter pf = new IntentFilter();
        pf.addAction(Intent.ACTION_PACKAGE_ADDED);
        pf.addAction(Intent.ACTION_PACKAGE_CHANGED);
        pf.addAction(Intent.ACTION_PACKAGE_REMOVED);
        pf.addAction(Intent.ACTION_PACKAGE_DATA_CLEARED);
        pf.addDataScheme("package");
        registerReceiver(packages, pf, RECEIVER_EXPORTED);

        // the page of the last time (Apps the first time); recreated (e.g. light/dark switch): the page stays open
        Section s = Section.APPS;
        try {
            s = Section.valueOf(state != null ? state.getString("section", "APPS") : remembered.getString("section", "APPS"));
        } catch (IllegalArgumentException e) {
            // a page of another version
        }
        if (s.planned) s = Section.APPS;
        open(s, state != null && state.getBoolean("page_open"));
        if (state != null && selected != null && s == Section.APPS) AppsPage.reopen(this, selected);
        handleView(getIntent());
    }

    /** The list of pages: a row per section that is there, groups divided by a gap. */
    private void nav() {
        LinearLayout nav = findViewById(R.id.nav);
        boolean first = true;
        for (Section s : Section.values()) {
            if (s.planned) continue;
            LinearLayout r = new LinearLayout(this);
            r.setId(s.id);
            r.setGravity(Gravity.CENTER_VERTICAL);
            r.setMinimumHeight(Ui.dp(this, 52));
            r.setPadding(Ui.dp(this, 16), 0, Ui.dp(this, 24), 0);
            r.setBackgroundResource(R.drawable.nav_background);
            r.setFocusable(true);
            r.setClickable(true);
            ImageView icon = new ImageView(this);
            icon.setImageResource(s.icon);
            icon.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
            r.addView(icon, new LinearLayout.LayoutParams(Ui.dp(this, 24), Ui.dp(this, 24)));
            TextView t = Ui.text(this, getString(s.title), com.google.android.material.R.attr.textAppearanceLabelLarge);
            t.setPadding(Ui.dp(this, 12), 0, 0, 0);
            r.addView(t, new LinearLayout.LayoutParams(0, -2, 1));
            r.setOnClickListener(v -> open(s, true));
            r.setTag(s);
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
            lp.topMargin = !first && s.group ? Ui.dp(this, 12) : 0;
            first = false;
            nav.addView(r, lp);
            navRows.add(r);
        }
    }

    /** Shows the section's page (the pages over it close); show: on a narrow window it comes over the list. */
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

    /** Shows the page over the one shown. */
    void push(Page p) {
        pages.push(p);
        show(p);
        panes.openPane();
        updateBack();
    }

    /** Closes the page if it is shown over another. */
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
        pageView.removeAllViews();
        View v = p.create(pageView);
        v.setId(p.id());
        pageView.addView(v, new FrameLayout.LayoutParams(-1, -1));
        pageTitle.setText(p.title());
    }

    /** The page shown made again (what it shows changed). */
    void reshow() {
        Page p = pages.peek();
        if (p != null) show(p);
    }

    /** The page shown, or null. */
    Page page() {
        return pages.peek();
    }

    /** Back: the page below the shown one, else (narrow window) the list of pages. */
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
        boolean can = pages.size() > 1 || (over && panes.isOpen());
        back.setEnabled(can);
        findViewById(R.id.back).setVisibility(can ? View.VISIBLE : View.GONE);
    }

    @Override
    protected void onNewIntent(@NonNull Intent intent) {
        super.onNewIntent(intent);
        handleView(intent);
    }

    /** Opened from the file manager («double-click»): ask, then install that file; or to set up Aurora Store or microG (the command
     *  line, the activity alias Setup: only for holders of INSTALL_PACKAGES). */
    private void handleView(Intent intent) {
        if (intent.getComponent() != null && intent.getComponent().getClassName().endsWith(".Setup")) {
            boolean microg = "microg".equals(intent.getStringExtra("setup"));
            setup(microg ? "microG" : "Aurora Store", microg);
            intent.setComponent(getComponentName());
            return;
        }
        String page = intent.getStringExtra("page");   // a page by its name (Section), as `am start -n ... --es page STORAGE`
        if (page != null) {
            for (Section s : Section.values()) if (!s.planned && s.name().equalsIgnoreCase(page)) open(s, true);
            intent.removeExtra("page");
        }
        if (Intent.ACTION_VIEW.equals(intent.getAction()) && intent.getData() != null) {
            confirmView(intent.getData());
            intent.setAction(Intent.ACTION_MAIN);
        }
    }

    @Override
    protected void onSaveInstanceState(@NonNull Bundle out) {
        super.onSaveInstanceState(out);
        out.putString("selected", selected);
        out.putString("section", section.name());
        out.putBoolean("page_open", panes.isOpen());
    }

    /** The app whose details are shown (null: none), remembered for the next start. */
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
        Page p = pages.peek();      // usage access or permissions may have been changed in the system settings
        if (p != null) p.resumed();
    }

    @Override
    protected void onDestroy() {
        unregisterReceiver(installStatus);
        unregisterReceiver(packages);
        unregisterReceiver(appEnded);
        while (!pages.isEmpty()) pages.pop().gone();
        if (shown == this) shown = null;
        super.onDestroy();
    }

    /** Picks APK files to install (Android's file picker). */
    void pickApks() {
        try {
            pick.launch(new String[]{"*/*"});
        } catch (android.content.ActivityNotFoundException e) {   // no file picker (DocumentsUI) in the system
            message(getString(R.string.no_file_picker));
        }
    }

    String versionName() {
        try {
            return getPackageManager().getPackageInfo(getPackageName(), 0).versionName;
        } catch (PackageManager.NameNotFoundException e) {
            return getString(R.string.unknown);
        }
    }

    /** `dumpsys activity top` (tests, ahl-debug): the window's texts, which the view dump leaves out, one line each: the id of the
     *  view or of the nearest parent that has one, its class, [x] (on) or [o] (off) for a switch, [x-] or [o-] if it is
     *  disabled, the text (line breaks as \\n). */
    @Override
    public void dump(@NonNull String prefix, java.io.FileDescriptor fd, @NonNull java.io.PrintWriter writer, String[] args) {
        super.dump(prefix, fd, writer, args);
        writer.println(prefix + "AHL Settings texts:");
        texts(prefix + "  ", getWindow().getDecorView(), "-", writer);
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

    /** A runtime system property ro.ahl.build.NAME (android.os.SystemProperties, hidden), else «unknown». */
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

    /** The runtime's self-test: its system properties ro.ahl.* (but ro.ahl.build.*, the versions), one line "NAME: VALUE" each
     *  with the value as the runtime reports it, all there are (a new one shows without a change here). Listed by AOSP's
     *  getprop, as an app runs it on a device: no API of the platform lists system properties. */
    String selfTest() {
        StringBuilder b = new StringBuilder(getString(R.string.self_test));
        int n = b.length();
        try {
            Process p = new ProcessBuilder("/system/bin/getprop").start();
            try (java.io.BufferedReader r = new java.io.BufferedReader(
                    new java.io.InputStreamReader(p.getInputStream(), java.nio.charset.StandardCharsets.UTF_8))) {
                for (String l; (l = r.readLine()) != null;) {      // [NAME]: [VALUE]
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

    /** The self-test at the start (PZ I7): what the world runs without, in one sentence, instead of failing silently. */
    private void selfTestAtStart() {
        work.execute(() -> {
            List<String> limits = settings.limits(getPackageName());
            if (limits == null || limits.isEmpty()) return;
            List<String> parts = new ArrayList<>();
            for (String l : limits) {
                int r = l.equals("sound") ? R.string.limit_sound : l.equals("gpu") ? R.string.limit_gpu
                        : l.equals("portal") ? R.string.limit_portal : l.equals("isolated") ? R.string.limit_isolated : 0;
                if (r != 0) parts.add(getString(r));
            }
            if (parts.isEmpty()) return;
            String text = getString(R.string.limits, String.join(", ", parts));
            android.util.Log.i("AhlSettings", "self-test: " + limits);
            ui.post(() -> {
                if (isDestroyed() || shown == null) return;
                Snackbar b = Snackbar.make(shown.panes, text, Snackbar.LENGTH_INDEFINITE).setAction(android.R.string.ok, v -> { });
                TextView t = b.getView().findViewById(com.google.android.material.R.id.snackbar_text);
                if (t != null) t.setMaxLines(6);   // the whole sentence
                b.show();
            });
        });
    }

    /** The error report of the app (null: of the world): the broker's zip, its contents shown before it is saved where the
     *  user picks it in the desktop's file dialog. */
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

    /** The zip's folder name and its CONTENTS.txt, or null. */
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

    /** Saved by the broker where the user picks it (the desktop's file dialog); the answer comes as a message. */
    private void saveReport(byte[] zip, String name) {
        android.os.Messenger answer = new android.os.Messenger(new Handler(Looper.getMainLooper(), m -> {
            if (m.what == 0) message(getString(R.string.report_saved));
            else if (m.what == 2) message(getString(R.string.report_not_saved, name));
            return true;
        }));
        work.execute(() -> {
            if (!settings.save(getPackageName(), zip, name, getString(R.string.report), answer))
                ui.post(() -> message(getString(R.string.report_not_saved, name)));
        });
    }

    void confirmSetup(int title, int text, String name, boolean microg) {
        new MaterialAlertDialogBuilder(this).setTitle(title).setMessage(text)
                .setNegativeButton(R.string.not_now, null)
                .setPositiveButton(R.string.set_up, (d, w) -> setup(name, microg)).show();
    }

    /** Downloads and checks Aurora Store or the missing microG packages, then installs them one after the other:
     *  the next session is committed only when the previous one has its result (two open confirmations at once
     *  leave one of them unanswered, seen on the emulator 29.11.2026). */
    private void setup(String name, boolean microg) {
        if (setupDir != null) return;           // a setup is still running
        message(getString(R.string.setting_up));
        File dir = new File(getCacheDir(), "setup-" + System.nanoTime());
        setupDir = dir;
        setupName = name;
        setupFailure = null;
        work.execute(() -> {
            try {
                if (!dir.mkdirs()) throw new java.io.IOException("cannot create " + dir);
                List<File> apks = new ArrayList<>();
                if (microg) {
                    byte[] index = Setup.microgIndex();
                    for (String pkg : Setup.MICROG) if (!installed(pkg)) apks.add(Setup.microg(this, pkg, index, dir));
                } else {
                    apks.add(Setup.aurora(this, dir));
                }
                ui.post(() -> {
                    setupQueue.addAll(apks);
                    commitNextSetup();
                });
            } catch (java.io.IOException | RuntimeException e) {
                ui.post(() -> {
                    setupFailure = String.valueOf(e.getMessage());
                    // the whole text, the reason in the starter's language; the details as they came (English)
                    new MaterialAlertDialogBuilder(this).setTitle(getString(R.string.cannot_setup, name, getString(setupReason(e))))
                            .setMessage(e.getMessage()).setPositiveButton(android.R.string.ok, null).show();
                    endSetup();
                });
            }
        });
    }

    /** why a setup failed, in words of the starter (Setup's and the network's exceptions) */
    private static int setupReason(Exception e) {
        if (e instanceof java.net.UnknownHostException || e instanceof java.net.ConnectException
                || e instanceof java.net.SocketTimeoutException || e instanceof javax.net.ssl.SSLException) return R.string.setup_reason_network;
        String m = String.valueOf(e.getMessage());
        if (m.contains("checksum") || m.contains("not signed") || m.contains("is not ")) return R.string.setup_reason_check;
        if (m.contains("incompletely") || m.contains("ended early") || m.contains("larger than expected") || m.contains("HTTP")) return R.string.setup_reason_download;
        return R.string.setup_reason_other;
    }

    private void commitNextSetup() {
        File apk = setupQueue.poll();
        if (apk == null) {
            endSetup();
            return;
        }
        String pkg = apk.getName().replaceFirst("\\.apk$", "");
        work.execute(() -> {
            try {
                Installer.commit(this, List.of(apk), pkg, true, false);
            } catch (java.io.IOException | RuntimeException e) {
                ui.post(() -> {
                    if (setupFailure == null) setupFailure = pkg + ": " + e.getMessage();
                    message(getString(R.string.cannot_install, pkg, e.getMessage()));
                    commitNextSetup();
                });
            }
        });
    }

    private void endSetup() {
        // its outcome in the log, where the command line waits for it (ahl --setup-microg, --setup-aurora)
        if (setupName != null) android.util.Log.i("AhlSettings", "setup " + setupName + (setupFailure == null ? ": done" : ": failed: " + setupFailure));
        if (setupName != null && setupFailure == null && "microG".equals(setupName)) offerReinstall();
        setupName = null;
        Runnable then = afterSetup;   // the app that waited for microG, after its setup (whatever came of it)
        afterSetup = null;
        if (then != null) then.run();
        setupQueue.clear();
        if (setupDir != null) {
            File dir = setupDir;
            work.execute(() -> Installer.deleteTree(dir));
        }
        setupDir = null;
    }

    private boolean installed(String pkg) {
        return Apps.installed(this, pkg);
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
                install(uris);
                return !uris.isEmpty();
            default:
                return true;
        }
    }

    /** Installs the picked or dropped files: one APK, split APKs together, or one bundle. */
    void install(List<Uri> uris) {
        if (uris == null || uris.isEmpty()) return;
        String name = Installer.displayName(getContentResolver(), uris.get(0));
        message(getString(R.string.installing));
        work.execute(() -> {
            File dir = new File(getCacheDir(), "install-" + System.nanoTime());
            boolean asking = false;
            try {
                List<File> apks = Installer.prepare(this, uris, dir);
                PackageInfo p = Installer.base(getPackageManager(), apks);
                String label = p != null ? getPackageManager().getApplicationLabel(p.applicationInfo).toString() : name;
                if (Installer.only32Bit(apks)) {
                    ui.post(() -> message(getString(R.string.only_32bit, label)));
                } else if (p != null && Installer.old(p)) {
                    asking = true;
                    ui.post(() -> askOld(apks, dir, label));
                } else if (Installer.usesGms(getPackageManager(), apks) && !installed(Setup.GMS)) {
                    asking = true;
                    ui.post(() -> microgFirst(() -> commitAsked(apks, dir, label, false), () -> Installer.deleteTree(dir)));
                } else {
                    Installer.commit(this, apks, name, false, false);
                    ui.post(() -> message(getString(R.string.preparing)));
                }
            } catch (java.io.IOException | RuntimeException e) {
                ui.post(() -> message(getString(R.string.cannot_install, name, e.getMessage())));
            } finally {
                if (!asking) Installer.deleteTree(dir);
            }
        });
    }

    /** Built for an old Android version: installed only when the user says so. */
    private void askOld(List<File> apks, File dir, String label) {
        boolean[] yes = {false};
        new MaterialAlertDialogBuilder(this).setTitle(getString(R.string.old_target_q, label)).setMessage(R.string.old_target_text)
                .setNegativeButton(android.R.string.cancel, null)
                .setPositiveButton(R.string.install_anyway, (d, w) -> {
                    yes[0] = true;
                    commitAsked(apks, dir, label, true);
                })
                .setOnDismissListener(d -> {
                    if (!yes[0]) work.execute(() -> Installer.deleteTree(dir));
                }).show();
    }

    /** After the user said yes: the parts go to Android, then the copies go. */
    private void commitAsked(List<File> apks, File dir, String label, boolean old) {
        message(getString(R.string.installing));
        work.execute(() -> {
            try {
                Installer.commit(this, apks, label, false, old);
            } catch (java.io.IOException | RuntimeException e) {
                ui.post(() -> message(getString(R.string.cannot_install, label, e.getMessage())));
            } finally {
                Installer.deleteTree(dir);
            }
        });
    }

    /** An APK opened from outside (VIEW, a double click in the file manager), as Android's PackageInstaller: first the
     *  question with the app's name, icon and version (Install, or Update when it is installed), afterwards Open. */
    private void confirmView(Uri uri) {
        String name = Installer.displayName(getContentResolver(), uri);
        work.execute(() -> {
            File dir = new File(getCacheDir(), "install-" + System.nanoTime());
            try {
                List<File> apks = Installer.prepare(this, List.of(uri), dir);
                PackageManager pm = getPackageManager();
                PackageInfo info = Installer.base(pm, apks);
                if (info == null) throw new java.io.IOException("not an APK");
                CharSequence label = pm.getApplicationLabel(info.applicationInfo);
                if (Installer.only32Bit(apks)) {
                    Installer.deleteTree(dir);
                    ui.post(() -> message(getString(R.string.only_32bit, label)));
                    return;
                }
                android.graphics.drawable.Drawable icon = pm.getApplicationIcon(info.applicationInfo);
                boolean update = installed(info.packageName);
                boolean gms = Installer.usesGms(pm, apks) && !installed(Setup.GMS);
                ui.post(() -> askInstall(apks, dir, info, label.toString(), icon, update, gms));
            } catch (java.io.IOException | RuntimeException e) {
                Installer.deleteTree(dir);
                ui.post(() -> message(getString(R.string.cannot_install, name, e.getMessage())));
            }
        });
    }

    private void askInstall(List<File> apks, File dir, PackageInfo p, String label, android.graphics.drawable.Drawable icon,
            boolean update, boolean gms) {
        boolean[] yes = {false};
        boolean old = Installer.old(p);   // built for an old Android version: said in the same question
        String version = p.versionName != null ? p.versionName : String.valueOf(p.getLongVersionCode());
        new MaterialAlertDialogBuilder(this).setIcon(icon)
                .setTitle(getString(update ? R.string.update_q : R.string.install_q, label))
                .setMessage(getString(R.string.version) + " " + version + (old ? "\n\n" + getString(R.string.old_target_text) : ""))
                .setNegativeButton(android.R.string.cancel, null)
                .setPositiveButton(old ? R.string.install_anyway : update ? R.string.update : R.string.install, (d, w) -> {
                    yes[0] = true;
                    openAfter = p.packageName;
                    if (gms) microgFirst(() -> commitAsked(apks, dir, label, old), () -> work.execute(() -> Installer.deleteTree(dir)));
                    else commitAsked(apks, dir, label, old);
                })
                .setOnDismissListener(d -> {
                    if (!yes[0]) work.execute(() -> Installer.deleteTree(dir));
                }).show();
    }

    /** An app that uses Google services, microG missing: asked before the app is installed, because an app gets the
     *  permissions microG defines only when microG is there before it (AOSP grants a permission at an app's installation
     *  only when it is defined then). Set up: microG first, then install; Not now: install. Cancel: nothing (dropped). */
    private void microgFirst(Runnable install, Runnable dropped) {
        boolean[] chosen = {false};
        new MaterialAlertDialogBuilder(this).setTitle(R.string.microg_offer_q).setMessage(R.string.microg_first_text)
                .setNegativeButton(R.string.not_now, (d, w) -> { chosen[0] = true; install.run(); })
                .setPositiveButton(R.string.set_up, (d, w) -> {
                    chosen[0] = true;
                    if (setupDir != null) { install.run(); return; }   // a setup is still running
                    afterSetup = install;
                    setup("microG", true);
                })
                .setOnDismissListener(d -> { if (!chosen[0]) dropped.run(); }).show();
    }

    /** After an install from outside: Done or Open (Android's InstallSuccess). */
    private void offerOpen(String pkg, String label) {
        Intent launch = getPackageManager().getLaunchIntentForPackage(pkg);
        MaterialAlertDialogBuilder d = new MaterialAlertDialogBuilder(this).setTitle(getString(R.string.installed_app, label))
                .setNegativeButton(R.string.done, null);
        if (launch != null) d.setPositiveButton(R.string.open, (x, w) -> startActivity(launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)));
        d.show();
    }

    private void onInstallStatus(Intent i) {
        int status = i.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE);
        String name = i.getStringExtra(Installer.EXTRA_NAME);
        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
            Intent confirm = i.getParcelableExtra(Intent.EXTRA_INTENT, Intent.class);
            if (confirm != null) startActivity(confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
            return;
        }
        if (i.getBooleanExtra(Installer.EXTRA_SETUP, false)) {
            if (status != PackageInstaller.STATUS_SUCCESS && setupFailure == null) {
                String r = i.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE);
                setupFailure = name + ": " + (status == PackageInstaller.STATUS_FAILURE_ABORTED ? "not confirmed" : r == null ? "status " + status : r);
            }
            ui.post(this::commitNextSetup);
        }
        if (status == PackageInstaller.STATUS_SUCCESS) {
            String pkg = i.getStringExtra(PackageInstaller.EXTRA_PACKAGE_NAME);
            String label = name;
            try {
                label = getPackageManager().getApplicationLabel(getPackageManager().getApplicationInfo(pkg, 0)).toString();
            } catch (android.content.pm.PackageManager.NameNotFoundException | NullPointerException ignored) {
                // fall back to the file name
            }
            message(getString(R.string.installed_app, label));
            for (Page p : pages) p.packagesChanged();
            if (pkg != null && section == Section.APPS && pages.size() == 1) AppsPage.reopen(this, pkg);   // its details, as before
            // what it says it needs (uses-feature required) and this system lacks: Android installs it all the same (the
            // stores filter by it), so it is said here
            String missing = pkg == null ? null : missingFeatures(pkg);
            if (missing != null) {
                android.util.Log.i("AhlSettings", pkg + " needs features this system lacks: " + missing);
                new MaterialAlertDialogBuilder(this).setTitle(getString(R.string.installed_app, label))
                        .setMessage(getString(R.string.missing_features, label, missing)).setPositiveButton(android.R.string.ok, null).show();
            }
            if (pkg != null && pkg.equals(openAfter)) {
                openAfter = null;
                offerOpen(pkg, label);
            }
            return;
        }
        String reason = i.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE);
        if (status == PackageInstaller.STATUS_FAILURE_ABORTED) return;      // the user said no
        if (reason != null && reason.contains("INSTALL_FAILED_MISSING_SPLIT")) {
            message(getString(R.string.missing_split, name));
        } else {
            message(getString(R.string.cannot_install, name, reason == null ? "status " + status : reason));
        }
    }

    /** Apps installed before microG that ask for a normal permission microG defines and lack it: a permission is granted at an
     *  app's installation only when it is defined then (AOSP); installed again, they get it. The system's apps are not named
     *  (the user cannot install them again). Said once, after microG was set up. */
    private void offerReinstall() {
        PackageManager pm = getPackageManager();
        List<String> names = new ArrayList<>();
        for (PackageInfo p : pm.getInstalledPackages(PackageManager.PackageInfoFlags.of(PackageManager.GET_PERMISSIONS))) {
            if (p.applicationInfo == null || (p.applicationInfo.flags & android.content.pm.ApplicationInfo.FLAG_SYSTEM) != 0
                    || Setup.MICROG.contains(p.packageName) || p.requestedPermissions == null) continue;
            for (int i = 0; i < p.requestedPermissions.length; i++) {
                if ((p.requestedPermissionsFlags[i] & PackageInfo.REQUESTED_PERMISSION_GRANTED) != 0) continue;
                if (normalOfMicrog(pm, p.requestedPermissions[i])) {
                    names.add(pm.getApplicationLabel(p.applicationInfo).toString());
                    break;
                }
            }
        }
        if (names.isEmpty()) return;
        android.util.Log.i("AhlSettings", "without microG's permissions: " + names);
        new MaterialAlertDialogBuilder(this).setTitle(getResources().getQuantityString(R.plurals.microg_reinstall_q, names.size()))
                .setMessage(getResources().getQuantityString(R.plurals.microg_reinstall_text, names.size(), String.join(", ", names)))
                .setPositiveButton(android.R.string.ok, null).show();
    }

    private static boolean normalOfMicrog(PackageManager pm, String permission) {
        try {
            android.content.pm.PermissionInfo pi = pm.getPermissionInfo(permission, 0);
            return Setup.MICROG.contains(pi.packageName) && pi.getProtection() == android.content.pm.PermissionInfo.PROTECTION_NORMAL;
        } catch (PackageManager.NameNotFoundException e) {
            return false;
        }
    }

    /** The features the app requires (uses-feature, required) that this system does not have, or null. */
    private String missingFeatures(String pkg) {
        try {
            PackageInfo p = getPackageManager().getPackageInfo(pkg, PackageManager.PackageInfoFlags.of(PackageManager.GET_CONFIGURATIONS));
            List<String> m = new ArrayList<>();
            if (p.reqFeatures != null) for (android.content.pm.FeatureInfo f : p.reqFeatures) {
                if (f.name == null || (f.flags & android.content.pm.FeatureInfo.FLAG_REQUIRED) == 0) continue;   // a GL version or optional
                if (!getPackageManager().hasSystemFeature(f.name, f.version)) m.add(f.name);
            }
            return m.isEmpty() ? null : String.join(", ", m);
        } catch (PackageManager.NameNotFoundException e) {
            return null;
        }
    }

    /** What the crash means, from Android's reason; null: no crash (the broker tells crashes only). */
    String crashMeaning(String reason, int exitCode, int signal) {
        if (reason == null) return null;
        switch (reason) {
            case "crash": return getString(R.string.exit_10);
            case "anr": return getString(R.string.crash_anr);
            case "low_memory": return getString(R.string.crash_low_memory);
            case "native":
                if (signal <= 0 && exitCode > 128) signal = exitCode - 128;
                switch (signal) {
                    case 11: return getString(R.string.sig_segv);
                    case 6: return getString(R.string.sig_abrt);
                    default: return getString(R.string.sig_other, signal);
                }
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

    /** A page of the system (Settings, the package installer): a message, not a crash, when no activity of the system
     *  handles it. */
    void openSystemPage(Intent page) {
        try {
            startActivity(page);
        } catch (android.content.ActivityNotFoundException e) {
            message(getString(R.string.no_system_page));
        }
    }

    void message(String text) {
        if (shown != null) Snackbar.make(shown.panes, text, Snackbar.LENGTH_LONG).show();
    }
}

package io.github.jimbambuli.apkstarter;

import android.content.BroadcastReceiver;
import android.content.ClipData;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageInfo;
import android.content.pm.PackageInstaller;
import android.content.pm.PackageManager;
import android.content.pm.VersionedPackage;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.text.Editable;
import android.text.TextWatcher;
import android.view.DragEvent;
import android.view.LayoutInflater;
import android.view.MenuItem;
import android.view.View;
import android.view.ViewGroup;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.PopupMenu;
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
import androidx.recyclerview.widget.LinearLayoutManager;
import androidx.recyclerview.widget.RecyclerView;
import androidx.slidingpanelayout.widget.SlidingPaneLayout;

import com.google.android.material.checkbox.MaterialCheckBox;
import com.google.android.material.dialog.MaterialAlertDialogBuilder;
import com.google.android.material.materialswitch.MaterialSwitch;
import com.google.android.material.snackbar.Snackbar;

import java.io.File;
import java.text.Collator;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.Locale;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** The app list (search, sort) and the details of the selected app: side by side on wide windows, one after the
 *  other on narrow ones (SlidingPaneLayout). */
public class MainActivity extends AppCompatActivity {
    private static final int SORT_NAME = 0, SORT_STARTED = 1, SORT_INSTALLED = 2, SORT_SIZE = 3;

    // of the process, not of one activity: it is relaunched (another density, language ...) while work runs, and the work
    // begun before ends after that
    static final ExecutorService work = Executors.newSingleThreadExecutor();
    // the calls to the system's provider of the per-app settings (AppSettingsStore): it may wait for the desktop (its
    // portal: menu entries), and the list, data sizes and permissions do not wait behind that
    static final ExecutorService config = Executors.newSingleThreadExecutor();
    private static MainActivity shown;  // the newest
    final Handler ui = new Handler(Looper.getMainLooper());
    AppSettingsStore settings;
    private Boolean background;         // the services are kept ready; null: not here, or not known yet
    private AppSettings own;            // this app's settings: the window bar and Back of all apps; null: not here, or not known yet
    private SlidingPaneLayout panes;
    private DetailPane detail;
    private final Adapter adapter = new Adapter();
    private TextView empty;
    private List<Apps.App> all = List.of();
    private boolean loaded;     // the list was read at least once (before that, the selection is left alone)
    private String query = "";
    private int sort = SORT_NAME;
    private String selected;
    private android.content.SharedPreferences remembered;    // what the window remembers: sort order and selected app
    private OnBackPressedCallback closeDetail;
    private static final java.util.ArrayDeque<File> setupQueue = new java.util.ArrayDeque<>();
    private static File setupDir;      // the downloaded setup APKs while they are installed
    private static String setupName;   // the setup under way (Aurora Store, microG), for its outcome
    private static String setupFailure;   // why it failed (English, for the log), or null
    private Runnable afterSetup;       // an install that waits for microG's setup (microgFirst)
    private static String openAfter;   // installed from outside (VIEW): Open is offered once it is installed

    private final ActivityResultLauncher<String[]> pick =
            registerForActivityResult(new ActivityResultContracts.OpenMultipleDocuments(), this::install);
    private String report;   // the error report the user saw, until it is saved
    private final ActivityResultLauncher<String> saveReport =
            registerForActivityResult(new ActivityResultContracts.CreateDocument("text/plain"), this::saveReport);

    private final BroadcastReceiver installStatus = new BroadcastReceiver() {
        @Override
        public void onReceive(Context c, Intent i) {
            onInstallStatus(i);
        }
    };

    /** The broker tells that an app's process ended other than normally (exit code, or the signal that ended it) and
     *  may hand over a PendingIntent that opens the folder with the app's logs. */
    static final String ACTION_APP_ENDED = "io.github.jimbambuli.apkstarter.APP_ENDED";
    static final String EXTRA_PACKAGE = "package", EXTRA_EXIT_CODE = "exit_code", EXTRA_SIGNAL = "signal",
            EXTRA_OPEN_LOGS = "open_logs";

    private final BroadcastReceiver appEnded = new BroadcastReceiver() {
        @Override
        public void onReceive(Context c, Intent i) {
            crashed(i.getStringExtra(EXTRA_PACKAGE), i.getIntExtra(EXTRA_EXIT_CODE, -1), i.getIntExtra(EXTRA_SIGNAL, 0),
                    i.getParcelableExtra(EXTRA_OPEN_LOGS, android.app.PendingIntent.class));
        }
    };

    private final BroadcastReceiver packages = new BroadcastReceiver() {
        @Override
        public void onReceive(Context c, Intent i) {
            reload();
        }
    };

    @Override
    protected void onCreate(Bundle state) {
        EdgeToEdge.enable(this);   // status and navigation bar icons follow light/dark
        super.onCreate(state);
        shown = this;
        remembered = getSharedPreferences("window-state", MODE_PRIVATE);
        sort = Math.max(0, Math.min(SORT_SIZE, remembered.getInt("sort", SORT_NAME)));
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
        detail = new DetailPane(this, findViewById(R.id.detail));
        findViewById(R.id.back).setOnClickListener(v -> panes.closePane());

        RecyclerView list = findViewById(R.id.list);
        list.setLayoutManager(new LinearLayoutManager(this));
        list.setAdapter(adapter);
        empty = findViewById(R.id.empty);
        ((EditText) findViewById(R.id.search)).addTextChangedListener(new TextWatcher() {
            @Override
            public void beforeTextChanged(CharSequence s, int a, int b, int c) {
            }

            @Override
            public void onTextChanged(CharSequence s, int a, int b, int c) {
            }

            @Override
            public void afterTextChanged(Editable s) {
                query = s.toString().trim().toLowerCase(Locale.ROOT);
                show();
            }
        });
        findViewById(R.id.fab).setOnClickListener(v -> {
            try {
                pick.launch(new String[]{"*/*"});
            } catch (android.content.ActivityNotFoundException e) {   // no file picker (DocumentsUI) in the system
                message(getString(R.string.no_file_picker));
            }
        });
        findViewById(R.id.menu_button).setOnClickListener(this::menu);
        panes.setOnDragListener(this::onDrag);

        closeDetail = new OnBackPressedCallback(false) {
            @Override
            public void handleOnBackPressed() {
                panes.closePane();
            }
        };
        getOnBackPressedDispatcher().addCallback(this, closeDetail);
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

        IntentFilter st = new IntentFilter(Installer.ACTION_STATUS);
        st.addAction(ACTION_UNINSTALL_STATUS);
        registerReceiver(installStatus, st, RECEIVER_NOT_EXPORTED);
        registerReceiver(appEnded, new IntentFilter(ACTION_APP_ENDED), RECEIVER_NOT_EXPORTED);
        IntentFilter pf = new IntentFilter();
        pf.addAction(Intent.ACTION_PACKAGE_ADDED);
        pf.addAction(Intent.ACTION_PACKAGE_CHANGED);
        pf.addAction(Intent.ACTION_PACKAGE_REMOVED);
        pf.addAction(Intent.ACTION_PACKAGE_DATA_CLEARED);
        pf.addDataScheme("package");
        registerReceiver(packages, pf, RECEIVER_EXPORTED);
        if (state != null && selected != null) panes.openPane();    // recreated (e.g. light/dark switch): details stay open
        handleView(getIntent());
    }

    /** Back closes the details only when they lie over the list (narrow window). */
    private void updateBack() {
        boolean over = panes.isSlideable();
        closeDetail.setEnabled(over && panes.isOpen());
        findViewById(R.id.back).setVisibility(over ? View.VISIBLE : View.INVISIBLE);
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
        if (Intent.ACTION_VIEW.equals(intent.getAction()) && intent.getData() != null) {
            confirmView(intent.getData());
            intent.setAction(Intent.ACTION_MAIN);
        }
    }

    @Override
    protected void onSaveInstanceState(@NonNull Bundle out) {
        super.onSaveInstanceState(out);
        out.putString("selected", selected);
    }

    @Override
    protected void onResume() {
        super.onResume();
        reload();       // usage access or permissions may have been changed in the system settings
    }

    @Override
    protected void onDestroy() {
        unregisterReceiver(installStatus);
        unregisterReceiver(packages);
        unregisterReceiver(appEnded);
        if (shown == this) shown = null;
        super.onDestroy();
    }

    void reload() {
        work.execute(() -> {
            List<Apps.App> apps = Apps.load(this);
            ui.post(() -> {
                if (isDestroyed()) return;
                all = apps;
                loaded = true;
                show();
            });
        });
        config.execute(() -> {
            AppSettings mine = settings.get(getPackageName());
            Boolean kept = settings.background(getPackageName());
            ui.post(() -> {
                if (isDestroyed()) return;
                background = kept;
                own = mine;
            });
        });
    }

    private void show() {
        List<Apps.App> shown = new ArrayList<>();
        for (Apps.App a : all) {
            if (query.isEmpty() || a.label().toLowerCase(Locale.ROOT).contains(query) || a.pkg().contains(query)) {
                shown.add(a);
            }
        }
        Collator byName = Collator.getInstance();
        Comparator<Apps.App> name = (x, y) -> byName.compare(x.label(), y.label());
        shown.sort(switch (sort) {
            case SORT_INSTALLED -> Comparator.comparingLong((Apps.App a) -> -a.info().lastUpdateTime).thenComparing(name);
            case SORT_STARTED -> Comparator.comparingLong((Apps.App a) -> -a.lastStarted()).thenComparing(name);
            case SORT_SIZE -> Comparator.comparingLong((Apps.App a) -> -Math.max(0, a.size())).thenComparing(name);
            default -> name;
        });
        adapter.set(shown);
        empty.setVisibility(shown.isEmpty() ? View.VISIBLE : View.GONE);
        empty.setText(all.isEmpty() ? getString(R.string.empty) + "\n\n" + getString(R.string.empty_drop)
                : getString(R.string.no_match));
        if (!loaded) return;
        Apps.App sel = null;
        for (Apps.App a : all) if (a.pkg().equals(selected)) sel = a;
        if (sel == null && !all.isEmpty() && !panes.isSlideable()) sel = shown.isEmpty() ? null : shown.get(0);
        selected = sel == null ? null : sel.pkg();
        remembered.edit().putString("selected", selected).apply();
        detail.show(sel);
        if (sel == null && panes.isSlideable()) panes.closePane();
    }

    private void select(Apps.App a) {
        selected = a.pkg();
        adapter.notifyDataSetChanged();
        detail.show(a);
        panes.openPane();
    }

    private void menu(View anchor) {
        PopupMenu m = new PopupMenu(this, anchor);
        m.inflate(R.menu.main);
        int[] ids = {R.id.sort_name, R.id.sort_started, R.id.sort_installed, R.id.sort_size};
        m.getMenu().findItem(ids[sort]).setChecked(true);
        m.getMenu().findItem(R.id.background).setVisible(background != null);
        m.getMenu().findItem(R.id.window_bar).setTitle(getString(R.string.window_bar) + "…").setVisible(own != null);
        m.setOnMenuItemClickListener(this::onMenu);
        m.show();
    }

    private boolean onMenu(MenuItem item) {
        int id = item.getItemId();
        if (id == R.id.sort_name || id == R.id.sort_installed || id == R.id.sort_started || id == R.id.sort_size) {
            sort = id == R.id.sort_name ? SORT_NAME : id == R.id.sort_started ? SORT_STARTED
                    : id == R.id.sort_installed ? SORT_INSTALLED : SORT_SIZE;
            remembered.edit().putInt("sort", sort).apply();
            show();
        } else if (id == R.id.add_widget) {
            startActivity(new Intent(this, AddWidgetActivity.class));
        } else if (id == R.id.get_apps) {
            confirmSetup(R.string.setup_aurora_q, R.string.setup_aurora_text, "Aurora Store", false);
        } else if (id == R.id.microg) {
            confirmSetup(R.string.setup_microg_q, R.string.setup_microg_text, "microG", true);
        } else if (id == R.id.autofill) {
            startActivity(new Intent(this, AutofillActivity.class));
        } else if (id == R.id.background) {
            background();
        } else if (id == R.id.window_bar) {
            windowBar();
        } else if (id == R.id.report) {
            createReport();
        } else if (id == R.id.about) {
            new MaterialAlertDialogBuilder(this).setTitle(R.string.app_name)
                    .setMessage(getString(R.string.about_text) + "\n\n" + versions() + "\n\n" + selfTest())
                    .setPositiveButton(android.R.string.ok, null).show();
        } else {
            return false;
        }
        return true;
    }

    /** What this app and the runtime are built from: the app's version and commit, the runtime's system properties
     *  ro.ahl.build.* (its build: commit, Digitalis, the AOSP revision of ART) and the AOSP build id (Build.ID). */
    private String versions() {
        String version;
        try {
            version = getPackageManager().getPackageInfo(getPackageName(), 0).versionName;
        } catch (PackageManager.NameNotFoundException e) {
            version = getString(R.string.unknown);
        }
        String digitalis = prop("digitalis"), bt = prop("binary_translation");
        return getString(R.string.about_versions, version, getString(R.string.build_commit), prop("runtime"),
                bt.equals(getString(R.string.unknown)) ? digitalis : digitalis + " (binary_translation " + bt + ")",
                Build.ID + " (art " + prop("art") + ")");
    }

    /** A runtime system property ro.ahl.build.NAME (android.os.SystemProperties, hidden), else «unknown». */
    private String prop(String name) {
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
    private String selfTest() {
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

    /** The switch that keeps the Android services ready (off unless the user wants it). */
    private void background() {
        MaterialSwitch s = new MaterialSwitch(this);
        s.setText(R.string.background);
        s.setChecked(background);
        s.setOnCheckedChangeListener((x, on) -> {
            background = on;
            config.execute(() -> settings.background(getPackageName(), on));
        });
        FrameLayout f = new FrameLayout(this);
        int p = Math.round(24 * getResources().getDisplayMetrics().density);
        f.setPadding(p, p / 3, p, 0);
        f.addView(s, new FrameLayout.LayoutParams(-1, -2));
        new MaterialAlertDialogBuilder(this).setTitle(R.string.app_name).setMessage(R.string.background_hint).setView(f)
                .setPositiveButton(R.string.close, null).show();
    }

    /** The window bar of all apps (the starter's own; an app's own choice in its details comes first) and what else is
     *  Back: the swipe from a window's edge and a keyboard shortcut (the mouse's back side button always is). The runtime tells the desktop's side of the windows at once. */
    private void windowBar() {
        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        android.widget.RadioGroup g = new android.widget.RadioGroup(this);
        String current = own.bar() == null ? "back" : own.bar();      // none chosen: the runtime's default, with Back
        for (int i = 0; i < AppSettings.BARS.length; i++) {
            com.google.android.material.radiobutton.MaterialRadioButton b = new com.google.android.material.radiobutton.MaterialRadioButton(this);
            b.setId(View.generateViewId());
            b.setText(AppSettings.BAR_LABELS[i]);
            g.addView(b);
            String v = AppSettings.BARS[i];
            if (v.equals(current)) g.check(b.getId());
            b.setOnCheckedChangeListener((x, on) -> {
                if (on) put("bar", v);
            });
        }
        box.addView(g);
        TextView back = new TextView(this);
        back.setText(R.string.back);
        back.setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_TitleSmall);
        back.setPadding(0, Math.round(16 * getResources().getDisplayMetrics().density), 0, 0);
        box.addView(back);
        MaterialSwitch swipe = new MaterialSwitch(this);
        swipe.setText(R.string.back_swipe);
        swipe.setChecked(own.backSwipe());
        swipe.setOnCheckedChangeListener((x, on) -> put("backswipe", on ? "1" : null));
        box.addView(swipe, new LinearLayout.LayoutParams(-1, -2));
        com.google.android.material.button.MaterialButton key = new com.google.android.material.button.MaterialButton(this, null,
                com.google.android.material.R.attr.borderlessButtonStyle);
        key.setText(getString(R.string.back_key, BackKey.label(this, own.backKey())));
        key.setOnClickListener(v -> BackKey.ask(this, own.backKey(), chosen -> config.execute(() -> {
            boolean ok = settings.set(getPackageName(), "backkey", chosen);
            AppSettings mine = settings.get(getPackageName());
            ui.post(() -> {
                if (isDestroyed()) return;
                if (mine != null) own = mine;
                key.setText(getString(R.string.back_key, BackKey.label(this, own.backKey())));
                if (!ok) android.widget.Toast.makeText(this, R.string.back_key_taken, android.widget.Toast.LENGTH_LONG).show();
            });
        })));
        box.addView(key, new LinearLayout.LayoutParams(-2, -2));
        TextView side = new TextView(this);
        side.setText(R.string.back_side_button);
        side.setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_BodySmall);
        box.addView(side, new LinearLayout.LayoutParams(-1, -2));
        android.widget.ScrollView scroll = new android.widget.ScrollView(this);
        int p = Math.round(24 * getResources().getDisplayMetrics().density);
        scroll.setPadding(p, p / 3, p, 0);
        scroll.addView(box);
        new MaterialAlertDialogBuilder(this).setTitle(R.string.window_bar).setMessage(R.string.bar_all).setView(scroll)
                .setPositiveButton(R.string.close, null).show();
    }

    /** One of the starter's own settings (AppConfig: bar, backswipe, backkey); value null: the default. */
    private void put(String key, String value) {
        config.execute(() -> {
            settings.put(getPackageName(), key, value);
            AppSettings mine = settings.get(getPackageName());
            ui.post(() -> {
                if (!isDestroyed() && mine != null) own = mine;
            });
        });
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
            android.util.Log.i("ApkStarter", "self-test: " + limits);
            ui.post(() -> {
                if (isDestroyed() || shown == null) return;
                Snackbar b = Snackbar.make(shown.panes, text, Snackbar.LENGTH_INDEFINITE).setAction(android.R.string.ok, v -> { });
                TextView t = b.getView().findViewById(com.google.android.material.R.id.snackbar_text);
                if (t != null) t.setMaxLines(6);   // the whole sentence
                b.show();
            });
        });
    }

    /** The error report (PZ I6): the broker's report of this world and its last minutes, shown in full before it is saved. */
    private void createReport() {
        work.execute(() -> {
            String text = settings.report(getPackageName());
            ui.post(() -> {
                if (isDestroyed()) return;
                if (text == null) { message(getString(R.string.report_none)); return; }
                report = text;
                // the note, then the report itself in the dialog's message (it scrolls, the buttons stay in view)
                android.text.SpannableStringBuilder m = new android.text.SpannableStringBuilder(getString(R.string.report_text)).append("\n\n");
                int from = m.length();
                m.append(text);
                m.setSpan(new android.text.style.TypefaceSpan("monospace"), from, m.length(), android.text.Spanned.SPAN_EXCLUSIVE_EXCLUSIVE);
                m.setSpan(new android.text.style.RelativeSizeSpan(0.8f), from, m.length(), android.text.Spanned.SPAN_EXCLUSIVE_EXCLUSIVE);
                new MaterialAlertDialogBuilder(this).setTitle(R.string.report).setMessage(m)
                        .setNegativeButton(android.R.string.cancel, null)
                        .setPositiveButton(R.string.report_save, (d, w) -> saveReport.launch("apk-starter-report.txt")).show();
            });
        });
    }

    private void saveReport(Uri to) {
        String text = report;
        report = null;
        if (to == null || text == null) return;
        work.execute(() -> {
            try (java.io.OutputStream o = getContentResolver().openOutputStream(to, "wt")) {
                if (o == null) throw new java.io.IOException(String.valueOf(to));
                o.write(text.getBytes(java.nio.charset.StandardCharsets.UTF_8));
                ui.post(() -> message(getString(R.string.report_saved)));
            } catch (java.io.IOException | RuntimeException e) {
                ui.post(() -> message(getString(R.string.report_not_saved, String.valueOf(e.getMessage()))));
            }
        });
    }

    private void confirmSetup(int title, int text, String name, boolean microg) {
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
        // its outcome in the log, where the command line waits for it (apk-starter --setup-microg, --setup-aurora)
        if (setupName != null) android.util.Log.i("ApkStarter", "setup " + setupName + (setupFailure == null ? ": done" : ": failed: " + setupFailure));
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
        try {
            getPackageManager().getPackageInfo(pkg, 0);
            return true;
        } catch (android.content.pm.PackageManager.NameNotFoundException e) {
            return false;
        }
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

    /** PackageManager.DELETE_KEEP_DATA (hidden constant, public flag argument of PackageInstaller.uninstall). */
    private static final int DELETE_KEEP_DATA = 0x1;
    static final String ACTION_UNINSTALL_STATUS = "io.github.jimbambuli.apkstarter.UNINSTALL_STATUS";

    /** Uninstall: as the system's installer (DELETE_PACKAGES) after asking here; otherwise the system asks. */
    void uninstall(String pkg, CharSequence label) {
        if (checkSelfPermission(android.Manifest.permission.DELETE_PACKAGES) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            openSystemPage(new Intent(Intent.ACTION_DELETE, Uri.parse("package:" + pkg)));
            return;
        }
        askUninstall(this, pkg, label, () -> { });
    }

    static void askUninstall(android.app.Activity a, String pkg, CharSequence label, Runnable done) {
        MaterialCheckBox purge = new MaterialCheckBox(a);
        purge.setText(R.string.uninstall_purge);
        FrameLayout box = new FrameLayout(a);
        int pad = Math.round(24 * a.getResources().getDisplayMetrics().density);
        box.setPadding(pad, pad / 2, pad, 0);
        box.addView(purge);
        new MaterialAlertDialogBuilder(a).setTitle(a.getString(R.string.uninstall_q, label)).setMessage(R.string.uninstall_text)
                .setView(box)
                .setPositiveButton(R.string.uninstall_ok, (d, w) -> {
                    Intent status = new Intent(ACTION_UNINSTALL_STATUS).setPackage(a.getPackageName())
                            .putExtra(Installer.EXTRA_NAME, label.toString());
                    android.app.PendingIntent p = android.app.PendingIntent.getBroadcast(a, pkg.hashCode(), status,
                            android.app.PendingIntent.FLAG_UPDATE_CURRENT | android.app.PendingIntent.FLAG_MUTABLE);
                    // the app's data stays unless asked for (as «apk-starter uninstall» without --purge)
                    a.getPackageManager().getPackageInstaller().uninstall(
                            new VersionedPackage(pkg, PackageManager.VERSION_CODE_HIGHEST),
                            purge.isChecked() ? 0 : DELETE_KEEP_DATA, p.getIntentSender());
                })
                .setNegativeButton(R.string.not_now, null).setOnDismissListener(d -> done.run()).show();
    }

    private void onInstallStatus(Intent i) {
        int status = i.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE);
        String name = i.getStringExtra(Installer.EXTRA_NAME);
        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
            Intent confirm = i.getParcelableExtra(Intent.EXTRA_INTENT, Intent.class);
            if (confirm != null) startActivity(confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
            return;
        }
        if (ACTION_UNINSTALL_STATUS.equals(i.getAction())) {
            if (status == PackageInstaller.STATUS_SUCCESS) {
                message(getString(R.string.uninstalled_app, name));
                reload();           // an uninstall that keeps the data sends no FULLY_REMOVED
            } else if (status != PackageInstaller.STATUS_FAILURE_ABORTED) {
                String reason = i.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE);
                message(getString(R.string.cannot_uninstall, name, reason == null ? "status " + status : reason));
            }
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
            selected = pkg;
            String label = name;
            try {
                label = getPackageManager().getApplicationLabel(getPackageManager().getApplicationInfo(pkg, 0)).toString();
            } catch (android.content.pm.PackageManager.NameNotFoundException | NullPointerException ignored) {
                // fall back to the file name
            }
            message(getString(R.string.installed_app, label));
            reload();
            // what it says it needs (uses-feature required) and this system lacks: Android installs it all the same (the
            // stores filter by it), so it is said here
            String missing = pkg == null ? null : missingFeatures(pkg);
            if (missing != null) {
                android.util.Log.i("ApkStarter", pkg + " needs features this system lacks: " + missing);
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

    /** Apps that use Google services and were installed before microG: they lack the permissions microG defines (a
     *  permission is granted at an app's installation only when it is defined then, AOSP), and get them when installed
     *  again. Said once, after microG was set up. */
    private void offerReinstall() {
        long since;
        try {
            since = getPackageManager().getPackageInfo(Setup.GMS, 0).firstInstallTime;
        } catch (PackageManager.NameNotFoundException e) {
            return;
        }
        List<String> names = new ArrayList<>();
        for (PackageInfo p : getPackageManager().getInstalledPackages(PackageManager.PackageInfoFlags.of(PackageManager.GET_META_DATA))) {
            boolean gms = p.applicationInfo != null && p.applicationInfo.metaData != null
                    && p.applicationInfo.metaData.containsKey("com.google.android.gms.version");
            if (gms && !Setup.MICROG.contains(p.packageName) && p.firstInstallTime < since)
                names.add(getPackageManager().getApplicationLabel(p.applicationInfo).toString());
        }
        if (names.isEmpty()) return;
        android.util.Log.i("ApkStarter", "installed before microG: " + names);
        new MaterialAlertDialogBuilder(this).setTitle(R.string.microg_reinstall_q)
                .setMessage(getString(R.string.microg_reinstall_text, String.join(", ", names)))
                .setPositiveButton(android.R.string.ok, null).show();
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

    /** What the end of an app means; null for a normal end (exit code 0, or ended by SIGTERM). Android's runtime ends an
     *  app with an uncaught exception with exit code 10. */
    String crashMeaning(int exitCode, int signal) {
        if (signal == 0 && exitCode > 128 && exitCode < 128 + 65) signal = exitCode - 128;
        if ((signal == 0 && exitCode == 0) || signal == 15) return null;
        if (signal == 0 && exitCode < 0) return null;       // nothing known about the end
        if (signal == 0) {
            return exitCode == 10 ? getString(R.string.exit_10) : getString(R.string.exit_other, exitCode);
        }
        switch (signal) {
            case 11: return getString(R.string.sig_segv);
            case 6: return getString(R.string.sig_abrt);
            case 9: return getString(R.string.sig_kill);
            default: return getString(R.string.sig_other, signal);
        }
    }

    private void crashed(String pkg, int exitCode, int signal, android.app.PendingIntent openLogs) {
        String meaning = crashMeaning(exitCode, signal);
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

    private final class Adapter extends RecyclerView.Adapter<Adapter.Row> {
        private List<Apps.App> apps = List.of();

        void set(List<Apps.App> a) {
            apps = a;
            notifyDataSetChanged();
        }

        @NonNull
        @Override
        public Row onCreateViewHolder(@NonNull ViewGroup parent, int type) {
            return new Row(LayoutInflater.from(parent.getContext()).inflate(R.layout.item_app, parent, false));
        }

        @Override
        public void onBindViewHolder(@NonNull Row r, int pos) {
            Apps.App a = apps.get(pos);
            r.icon.setImageDrawable(a.icon());
            r.label.setText(a.label());
            r.sub.setText(a.info().versionName == null ? a.pkg() : a.info().versionName);
            r.itemView.setActivated(a.pkg().equals(selected) && !panes.isSlideable());
            r.itemView.setOnClickListener(v -> select(a));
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

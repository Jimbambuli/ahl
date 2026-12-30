package io.github.jimbambuli.ahl.settings;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.SharedPreferences;
import android.content.pm.PackageInfo;
import android.content.pm.PackageInstaller;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;
import android.os.Message;
import android.os.Messenger;
import android.os.RemoteException;

import androidx.appcompat.app.AlertDialog;

import com.google.android.material.dialog.MaterialAlertDialogBuilder;

import java.io.File;
import java.io.IOException;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.function.Function;

/** What AHL Settings installs: Aurora Store and microG (setup) and APK files. It belongs to the process and goes on without a window; a window only shows it. All on the main thread but the work itself. */
final class Installs {
    static final String AURORA_NAME = "Aurora Store", MICROG_NAME = "microG";
    /** The provider of the desktop's files: opened there, or dropped from there. */
    static final String DESKTOP_FILES = "io.github.jimbambuli.ahl.desktopfiles.documents";
    /** A thread for each file or setup: one that waits for a server or for an app that does not answer keeps nothing else waiting. */
    private static final ExecutorService work = Executors.newCachedThreadPool();
    private static final Handler ui = new Handler(Looper.getMainLooper());
    private static Context app;

    private static final ArrayDeque<File> setupQueue = new ArrayDeque<>();
    private static File setupDir;  // downloaded setup APKs during install
    private static String setupName;  // setup under way, for its outcome
    private static String setupFailure;  // English, for the log
    private static boolean setupUpdate;  // the setup under way updates the installed microG instead of installing it
    private static final List<Messenger> setupAsked = new ArrayList<>();  // who waits for its outcome
    private static Runnable afterSetup;  // install waiting for microG's setup
    private static String openAfter;  // asked about by confirm: Open is offered afterwards
    /** What the last check for microG updates found (null: not asked yet); the page lists those still newer than what is installed. */
    static List<Setup.Update> microgUpdates;
    private static boolean microgChecking;

    /** Bytes of the file being downloaded; size -1: unknown. */
    record Loaded(long bytes, long size) {
    }

    static Loaded setupLoaded;  // null: no download under way
    static boolean setupInstalling;  // the setup's downloads are done
    static final Map<String, String> setupFailed = new HashMap<>();  // setup by name: why its last try failed, for the user

    private Installs() {
    }

    /** At the first window of the process: from now on the results of installs arrive, with a window or without. */
    static void start(Context c) {
        if (app != null) return;
        app = c.getApplicationContext();
        app.registerReceiver(new BroadcastReceiver() {
            @Override
            public void onReceive(Context x, Intent i) {
                onInstallStatus(i);
            }
        }, new IntentFilter(Installer.ACTION_STATUS), Context.RECEIVER_NOT_EXPORTED);
        app.getPackageManager().getPackageInstaller().registerSessionCallback(new PackageInstaller.SessionCallback() {
            @Override
            public void onCreated(int id) {
            }

            @Override
            public void onBadgingChanged(int id) {
            }

            @Override
            public void onActiveChanged(int id, boolean active) {
                showWorking();
            }

            @Override
            public void onProgressChanged(int id, float progress) {
                showWorking();
            }

            @Override
            public void onFinished(int id, boolean success) {
                showWorking();
            }
        }, ui);
        // what a process that ended during a download or an install left
        File[] left = app.getCacheDir().listFiles((d, n) -> n.startsWith("setup-") || n.startsWith("install-"));
        if (left != null && left.length > 0) work.execute(() -> {
            for (File f : left) Installer.deleteTree(f);
        });
    }

    /** The window names the app Android installs right now: it compiles it too, which takes a large one minutes. A session that waits for the user's answer is not active. */
    static void showWorking() {
        work.execute(() -> {
            String name = null;
            for (PackageInstaller.SessionInfo s : app.getPackageManager().getPackageInstaller().getMySessions()) {
                if (s.isCommitted() && s.isActive()) name = String.valueOf(s.getAppLabel());
            }
            String label = name;
            ui.post(() -> {
                MainActivity w = MainActivity.shown();
                if (w == null) return;
                String of = !setupInstalling ? label : label == null || setupShown() ? null : setupName;
                w.installing(of == null ? null : app.getString(R.string.installing_app, of));
            });
        });
    }

    // --- dialogs

    /** A dialog, which outlasts the window it was made for: made again for the next one unless answered or closed. */
    private static final class Question {
        final Function<MainActivity, MaterialAlertDialogBuilder> make;
        final Runnable closed;  // after an answer too; null: nothing to do
        MainActivity window;
        AlertDialog dialog;

        Question(Function<MainActivity, MaterialAlertDialogBuilder> make, Runnable closed) {
            this.make = make;
            this.closed = closed;
        }

        void show(MainActivity w) {
            window = w;
            open.add(this);
            dialog = make.apply(w).setOnDismissListener(d -> {
                open.remove(this);
                if (closed != null) closed.run();
            }).create();
            dialog.getWindow().setHideOverlayWindows(true);
            dialog.show();
        }
    }

    private static final ArrayDeque<Question> waiting = new ArrayDeque<>();
    private static final List<Question> open = new ArrayList<>();

    private static void ask(Function<MainActivity, MaterialAlertDialogBuilder> make, Runnable closed) {
        waiting.add(new Question(make, closed));
        MainActivity w = MainActivity.shown();
        if (w != null) shown(w);
    }

    /** A window is there: what waits for one is asked now. */
    static void shown(MainActivity w) {
        while (!w.isFinishing() && !waiting.isEmpty()) waiting.poll().show(w);
        showWorking();
    }

    /** The window ends. The user closed it: its dialogs are closed too; it is only made anew (another theme or language): they wait for the new one. */
    static void gone(MainActivity w) {
        for (Question q : new ArrayList<>(open)) {
            if (q.window != w) continue;
            if (!w.isFinishing()) {
                q.dialog.setOnDismissListener(null);
                open.remove(q);
                waiting.add(q);
            }
            q.dialog.dismiss();
        }
    }

    private static MaterialAlertDialogBuilder dialog(MainActivity w, String title) {
        return new MaterialAlertDialogBuilder(w).setTitle(title);
    }

    // --- microG's updates

    /** The daily look for microG's updates: "daily" (off by default), "asked" (when), "found" (PACKAGE CODE VERSION). */
    private static SharedPreferences daily() {
        return app.getSharedPreferences("microg-updates", Context.MODE_PRIVATE);
    }

    static boolean dailyOn() {
        return daily().getBoolean("daily", false);
    }

    static void setDaily(boolean on) {
        daily().edit().putBoolean("daily", on).apply();
    }

    /** AHL Settings is opened: looks for microG's updates if the user wants it daily and a day has passed. Without a network nothing is asked. */
    static void opened() {
        if (!dailyOn() || !Setup.due(System.currentTimeMillis(), daily().getLong("asked", 0))
                || !Apps.installed(app, Setup.GMS) && !Apps.installed(app, Setup.VENDING)
                || app.getSystemService(android.net.ConnectivityManager.class).getActiveNetwork() == null) return;
        checkMicrog(true);
    }

    /** Asks the microG repository which of the installed microG packages have a newer version: on the user's tap, or quietly (opened): only news are told. */
    static void checkMicrog(boolean quiet) {
        if (microgChecking || setupDir != null) return;
        microgChecking = true;
        if (quiet) daily().edit().putLong("asked", System.currentTimeMillis()).apply();
        else MainActivity.message(app.getString(R.string.checking));
        work.execute(() -> {
            try {
                List<Setup.Update> found = Setup.microgUpdates(Setup.microgIndex(Setup.MICROG_SOURCE), Installs::installedCode);
                ui.post(() -> {
                    microgChecking = false;
                    microgUpdates = found;
                    daily().edit().putStringSet("found", found.stream().map(u -> u.pkg() + " " + u.release().code() + " " + u.release().version())
                            .collect(java.util.stream.Collectors.toSet())).apply();
                    MainActivity w = MainActivity.shown();
                    if (w == null) return;
                    if (!quiet) w.reshow();
                    else if (!found.isEmpty()) w.newerMicrog();
                });
            } catch (IOException | RuntimeException e) {
                ui.post(() -> {
                    microgChecking = false;
                    if (!quiet) ask(w -> dialog(w, w.getString(R.string.cannot_check, w.getString(setupReason(e))))
                            .setMessage(e.getMessage()).setPositiveButton(android.R.string.ok, null), null);
                });
            }
        });
    }

    private static long installedCode(String pkg) {
        try {
            return app.getPackageManager().getPackageInfo(pkg, 0).getLongVersionCode();
        } catch (PackageManager.NameNotFoundException e) {
            return -1;
        }
    }

    /** The checked updates that are still newer than what is installed now. */
    static List<Setup.Update> pendingMicrogUpdates() {
        List<Setup.Update> pending = new ArrayList<>();
        if (microgUpdates == null && daily().contains("found")) {   // told before AHL's restart; the update asks for the files anew
            microgUpdates = new ArrayList<>();
            for (String f : daily().getStringSet("found", java.util.Set.of())) {
                String[] p = f.split(" ", 3);
                microgUpdates.add(new Setup.Update(p[0], -1, new Setup.Release("", "", Long.parseLong(p[1]), p[2])));
            }
        }
        if (microgUpdates != null) for (Setup.Update u : microgUpdates) if (u.release().code() > installedCode(u.pkg())) pending.add(u);
        return pending;
    }

    // --- setup

    /** Downloads Aurora Store or the missing microG packages and installs them in turn: the next session is committed only after the previous result (two open confirmations leave one unanswered). */
    static void setup(String name, boolean microg, boolean update) {
        setup(name, microg, update, null);
    }

    /** asked: the command line, told how it ended (null: nobody). */
    static void setup(String name, boolean microg, boolean update, Messenger asked) {
        if (setupDir != null) {           // a setup is still running
            if (asked != null && name.equals(setupName)) setupAsked.add(asked);
            else if (asked != null) tell(asked, "setup " + name + ": failed: the setup of " + setupName + " is under way");
            return;
        }
        if (asked != null) setupAsked.add(asked);
        setupUpdate = update;
        if (!setupShown()) MainActivity.message(app.getString(R.string.setting_up));
        File dir = new File(app.getCacheDir(), "setup-" + System.nanoTime());
        setupDir = dir;
        setupName = name;
        setupFailure = null;
        setupFailed.remove(name);
        long[] told = {0};
        Setup.progress = (bytes, size) -> {
            long now = android.os.SystemClock.uptimeMillis();
            if (now - told[0] < 100 && bytes != size) return;
            told[0] = now;
            ui.post(() -> {
                if (setupDir != dir || setupInstalling) return;
                setupLoaded = new Loaded(bytes, size);
                setupChanged();
            });
        };
        setupChanged();
        work.execute(() -> {
            try {
                if (!dir.mkdirs()) throw new IOException("cannot create " + dir);
                List<File> apks = new ArrayList<>();
                if (microg) {
                    byte[] index = Setup.microgIndex(Setup.MICROG_SOURCE);
                    Setup.Verifier verify = Setup.verifier(app, Setup.MICROG_SOURCE.signer());
                    if (update) {
                        for (Setup.Update u : Setup.microgUpdates(index, Installs::installedCode)) {
                            apks.add(Setup.microg(verify, Setup.MICROG_SOURCE, u.pkg(), index, dir));
                        }
                    } else {
                        for (String pkg : Setup.MICROG) if (!Apps.installed(app, pkg)) apks.add(Setup.microg(verify, Setup.MICROG_SOURCE, pkg, index, dir));
                    }
                } else {
                    apks.add(Setup.aurora(app, dir));
                }
                ui.post(() -> {
                    setupInstalling = true;
                    setupLoaded = null;
                    setupChanged();
                    setupQueue.addAll(apks);
                    commitNextSetup();
                });
            } catch (IOException | RuntimeException e) {
                ui.post(() -> {
                    setupFailure = String.valueOf(e.getMessage());
                    int reason = setupReason(e);
                    setupFailed.put(name, reason == R.string.setup_reason_network ? app.getString(R.string.first_network)
                            : app.getString(R.string.cannot_setup, name, app.getString(reason)));
                    if (!setupShown()) ask(w -> dialog(w, w.getString(R.string.cannot_setup, name, w.getString(reason)))
                            .setMessage(e.getMessage()).setPositiveButton(android.R.string.ok, null), null);
                    endSetup();
                });
            }
        });
    }

    /** The name of the setup under way, null if there is none. */
    static String setupName() {
        return setupDir == null ? null : setupName;
    }

    /** The page shown tells how the setup goes. */
    private static boolean setupShown() {
        MainActivity w = MainActivity.shown();
        return w != null && w.page() != null && w.page().showsSetup();
    }

    private static void setupChanged() {
        MainActivity w = MainActivity.shown();
        if (w != null && w.page() != null) w.page().setupChanged();
    }

    private static int setupReason(Throwable e) {
        if (e.getCause() instanceof IOException) return setupReason(e.getCause());
        if (e instanceof java.net.UnknownHostException || e instanceof java.net.ConnectException || e instanceof java.net.NoRouteToHostException
                || e instanceof java.net.SocketTimeoutException || e instanceof javax.net.ssl.SSLException) return R.string.setup_reason_network;
        // broken off on the way
        if (e instanceof java.net.ProtocolException || e instanceof java.net.SocketException || e instanceof java.io.EOFException) return R.string.setup_reason_download;
        String m = String.valueOf(e.getMessage());
        if (m.contains("checksum") || m.contains("not signed") || m.contains("is not ") || m.contains("older than")) return R.string.setup_reason_check;
        if (m.contains("incompletely") || m.contains("ended early") || m.contains("larger than expected") || m.contains("HTTP")) return R.string.setup_reason_download;
        return R.string.setup_reason_other;
    }

    private static void commitNextSetup() {
        File apk = setupQueue.poll();
        if (apk == null) {
            endSetup();
            return;
        }
        String pkg = apk.getName().replaceFirst("\\.apk$", "");
        work.execute(() -> {
            try {
                Installer.commit(app, List.of(apk), pkg, true, false);
            } catch (IOException | RuntimeException e) {
                ui.post(() -> {
                    if (setupFailure == null) setupFailure = pkg + ": " + e.getMessage();
                    setupFailed.put(setupName, app.getString(R.string.cannot_install, setupName, e.getMessage()));
                    if (!setupShown()) MainActivity.message(app.getString(R.string.cannot_install, pkg, e.getMessage()));
                    commitNextSetup();
                });
            }
        });
    }

    private static void tell(Messenger asked, String outcome) {
        Message m = Message.obtain();
        m.getData().putString("outcome", outcome);
        try {
            asked.send(m);
        } catch (RemoteException e) {
            // it did not wait
        }
    }

    private static void endSetup() {
        String outcome = "setup " + setupName + (setupFailure == null ? ": done" : ": failed: " + setupFailure);
        android.util.Log.i("AhlSettings", outcome);
        for (Messenger m : setupAsked) tell(m, outcome);
        setupAsked.clear();
        if (setupFailure == null && MICROG_NAME.equals(setupName) && !setupUpdate) offerReinstall();
        File dir = setupDir;
        work.execute(() -> Installer.deleteTree(dir));
        setupName = null;
        setupQueue.clear();
        setupDir = null;
        setupInstalling = false;
        setupLoaded = null;
        Runnable then = afterSetup;   // the app that waited for microG, after its setup (whatever came of it)
        afterSetup = null;
        if (then != null) then.run();
        setupChanged();
    }

    // --- APK files

    static void install(List<Uri> uris) {
        if (uris == null || uris.isEmpty()) return;
        MainActivity.message(app.getString(R.string.installing));
        work.execute(() -> {
            String name = Installer.displayName(app, uris.get(0));
            File dir = new File(app.getCacheDir(), "install-" + System.nanoTime());
            boolean asking = false;
            try {
                PackageManager pm = app.getPackageManager();
                List<File> apks = Installer.prepare(app, uris, dir);
                PackageInfo p = Installer.base(pm, apks);
                String label = p != null ? pm.getApplicationLabel(p.applicationInfo).toString() : name;
                if (Installer.only32Bit(apks)) {
                    ui.post(() -> MainActivity.message(app.getString(R.string.only_32bit, label)));
                } else if (p != null && Installer.old(p)) {
                    asking = true;
                    ui.post(() -> askOld(apks, dir, label));
                } else if (Installer.usesGms(pm, apks) && !Apps.installed(app, Setup.GMS)) {
                    asking = true;
                    ui.post(() -> microgFirst(apks, dir, label, false));
                } else {
                    Installer.commit(app, apks, label, false, false);
                }
            } catch (IOException | RuntimeException e) {
                ui.post(() -> MainActivity.message(app.getString(R.string.cannot_install, name, e.getMessage())));
            } finally {
                if (!asking) Installer.deleteTree(dir);
            }
        });
    }

    private static void drop(File dir) {
        work.execute(() -> Installer.deleteTree(dir));
    }

    private static void askOld(List<File> apks, File dir, String label) {
        boolean[] yes = {false};
        ask(w -> dialog(w, w.getString(R.string.old_target_q, label)).setMessage(R.string.old_target_text)
                .setNegativeButton(android.R.string.cancel, null)
                .setPositiveButton(R.string.install_anyway, (d, b) -> {
                    yes[0] = true;
                    commitAsked(apks, dir, label, true);
                }), () -> {
            if (!yes[0]) drop(dir);
        });
    }

    private static void commitAsked(List<File> apks, File dir, String label, boolean old) {
        MainActivity.message(app.getString(R.string.installing));
        work.execute(() -> {
            try {
                Installer.commit(app, apks, label, false, old);
            } catch (IOException | RuntimeException e) {
                ui.post(() -> MainActivity.message(app.getString(R.string.cannot_install, label, e.getMessage())));
            } finally {
                Installer.deleteTree(dir);
            }
        });
    }

    /** An APK from outside: asks first (Install or Update), afterwards Open, like Android's PackageInstaller. */
    static void confirm(List<Uri> uris) {
        if (uris.isEmpty()) return;
        work.execute(() -> {
            String name = Installer.displayName(app, uris.get(0));
            File dir = new File(app.getCacheDir(), "install-" + System.nanoTime());
            try {
                List<File> apks = Installer.prepare(app, uris, dir);
                PackageManager pm = app.getPackageManager();
                PackageInfo info = Installer.base(pm, apks);
                if (info == null) throw new IOException("not an APK");
                CharSequence label = pm.getApplicationLabel(info.applicationInfo);
                if (Installer.only32Bit(apks)) {
                    Installer.deleteTree(dir);
                    ui.post(() -> MainActivity.message(app.getString(R.string.only_32bit, label)));
                    return;
                }
                android.graphics.drawable.Drawable icon = pm.getApplicationIcon(info.applicationInfo);
                boolean update = Apps.installed(app, info.packageName);
                boolean gms = Installer.usesGms(pm, apks) && !Apps.installed(app, Setup.GMS);
                ui.post(() -> askInstall(apks, dir, info, label.toString(), icon, update, gms));
            } catch (IOException | RuntimeException e) {
                Installer.deleteTree(dir);
                ui.post(() -> MainActivity.message(app.getString(R.string.cannot_install, name, e.getMessage())));
            }
        });
    }

    private static void askInstall(List<File> apks, File dir, PackageInfo p, String label, android.graphics.drawable.Drawable icon,
            boolean update, boolean gms) {
        boolean[] yes = {false};
        boolean old = Installer.old(p);
        String version = p.versionName != null ? p.versionName : String.valueOf(p.getLongVersionCode());
        ask(w -> dialog(w, w.getString(update ? R.string.update_q : R.string.install_q, label)).setIcon(icon)
                .setMessage(w.getString(R.string.version) + " " + version + (old ? "\n\n" + w.getString(R.string.old_target_text) : ""))
                .setNegativeButton(android.R.string.cancel, null)
                .setPositiveButton(old ? R.string.install_anyway : update ? R.string.update : R.string.install, (d, b) -> {
                    yes[0] = true;
                    openAfter = p.packageName;
                    if (gms) microgFirst(apks, dir, label, old);
                    else commitAsked(apks, dir, label, old);
                }), () -> {
            if (!yes[0]) drop(dir);
        });
    }

    /** An app that uses Google services while microG is missing: asked first, because a permission microG defines is granted only if microG is there at the app's install. */
    private static void microgFirst(List<File> apks, File dir, String label, boolean old) {
        Runnable install = () -> commitAsked(apks, dir, label, old);
        boolean[] chosen = {false};
        ask(w -> dialog(w, w.getString(R.string.microg_offer_q)).setMessage(R.string.microg_first_text)
                .setNegativeButton(R.string.not_now, (d, b) -> {
                    chosen[0] = true;
                    install.run();
                })
                .setPositiveButton(R.string.set_up, (d, b) -> {
                    chosen[0] = true;
                    if (setupDir != null) {
                        install.run();
                        return;
                    }
                    afterSetup = install;
                    setup(MICROG_NAME, true, false);
                }), () -> {
            if (!chosen[0]) drop(dir);
        });
    }

    private static void offerOpen(String pkg, String label) {
        Intent launch = app.getPackageManager().getLaunchIntentForPackage(pkg);
        ask(w -> {
            MaterialAlertDialogBuilder d = dialog(w, w.getString(R.string.installed_app, label)).setNegativeButton(R.string.done, null);
            if (launch != null) d.setPositiveButton(R.string.open, (x, b) -> w.startActivity(launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)));
            return d;
        }, null);
    }

    // --- results

    private static void onInstallStatus(Intent i) {
        int status = i.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE);
        String name = i.getStringExtra(Installer.EXTRA_NAME);
        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
            Intent confirm = i.getParcelableExtra(Intent.EXTRA_INTENT, Intent.class);
            Context from = MainActivity.shown() != null ? MainActivity.shown() : app;
            if (confirm != null) from.startActivity(confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
            return;
        }
        boolean setup = i.getBooleanExtra(Installer.EXTRA_SETUP, false) && setupDir != null;   // else of a process before this one, whose setup is over
        String reason = i.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE);
        if (setup) {
            if (status != PackageInstaller.STATUS_SUCCESS && setupFailure == null) {
                setupFailure = name + ": " + (status == PackageInstaller.STATUS_FAILURE_ABORTED ? "not confirmed" : reason == null ? "status " + status : reason);
            }
            ui.post(Installs::commitNextSetup);
        }
        if (status == PackageInstaller.STATUS_SUCCESS) {
            succeeded(i.getStringExtra(PackageInstaller.EXTRA_PACKAGE_NAME), name, setup);
            return;
        }
        if (status == PackageInstaller.STATUS_FAILURE_ABORTED) return;
        if (setup && setupName != null) {
            setupFailed.put(setupName, app.getString(R.string.cannot_install, setupName, reason == null ? "status " + status : reason));
            if (setupShown()) return;
        }
        if (reason != null && reason.contains("INSTALL_FAILED_MISSING_SPLIT")) {
            MainActivity.message(app.getString(R.string.missing_split, name));
        } else {
            MainActivity.message(app.getString(R.string.cannot_install, name, reason == null ? "status " + status : reason));
        }
    }

    private static void succeeded(String pkg, String name, boolean setup) {
        PackageManager pm = app.getPackageManager();
        String label = name;
        try {
            label = pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString();
        } catch (PackageManager.NameNotFoundException | NullPointerException ignored) {
            // fall back to the file name
        }
        String shown = label;
        if (!setup || !setupShown()) MainActivity.message(app.getString(R.string.installed_app, shown));
        if (MainActivity.shown() != null) MainActivity.shown().installed(pkg);
        // the stores filter by uses-feature but Android installs anyway, so say it here
        String missing = pkg == null ? null : missingFeatures(pkg);
        if (missing != null) {
            android.util.Log.i("AhlSettings", pkg + " needs features this system lacks: " + missing);
            ask(w -> dialog(w, w.getString(R.string.installed_app, shown))
                    .setMessage(w.getString(R.string.missing_features, shown, missing)).setPositiveButton(android.R.string.ok, null), null);
        }
        if (pkg != null && pkg.equals(openAfter)) {
            openAfter = null;
            offerOpen(pkg, shown);
        }
    }

    /** Apps installed before microG that ask for a permission it defines: reinstalling grants it. System apps are not named. Said once after microG's setup. */
    private static void offerReinstall() {
        PackageManager pm = app.getPackageManager();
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
        ask(w -> dialog(w, w.getResources().getQuantityString(R.plurals.microg_reinstall_q, names.size()))
                .setMessage(w.getResources().getQuantityString(R.plurals.microg_reinstall_text, names.size(), String.join(", ", names)))
                .setPositiveButton(android.R.string.ok, null), null);
    }

    private static boolean normalOfMicrog(PackageManager pm, String permission) {
        try {
            android.content.pm.PermissionInfo pi = pm.getPermissionInfo(permission, 0);
            return Setup.MICROG.contains(pi.packageName) && pi.getProtection() == android.content.pm.PermissionInfo.PROTECTION_NORMAL;
        } catch (PackageManager.NameNotFoundException e) {
            return false;
        }
    }

    private static String missingFeatures(String pkg) {
        try {
            PackageInfo p = app.getPackageManager().getPackageInfo(pkg, PackageManager.PackageInfoFlags.of(PackageManager.GET_CONFIGURATIONS));
            List<String> m = new ArrayList<>();
            if (p.reqFeatures != null) for (android.content.pm.FeatureInfo f : p.reqFeatures) {
                if (f.name == null || (f.flags & android.content.pm.FeatureInfo.FLAG_REQUIRED) == 0) continue;
                if (!app.getPackageManager().hasSystemFeature(f.name, f.version)) m.add(f.name);
            }
            return m.isEmpty() ? null : String.join(", ", m);
        } catch (PackageManager.NameNotFoundException e) {
            return null;
        }
    }
}

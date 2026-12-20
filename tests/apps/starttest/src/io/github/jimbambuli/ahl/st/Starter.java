package io.github.jimbambuli.ahl.st;

import android.app.Activity;
import android.app.PendingIntent;
import android.app.usage.StorageStatsManager;
import android.app.usage.UsageStats;
import android.app.usage.UsageStatsManager;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.net.Uri;
import android.os.Bundle;
import android.os.Process;
import android.os.storage.StorageManager;
import android.widget.TextView;

/** In the starter app's place (startertest.sh): what only it may. Extra "cmd". */
public class Starter extends Activity {
    /** the probe's directory (a package's directory of the shared storage, Android/TYPE/PKG): a link (lstat) or the
     *  directory a device has there, what readlink says of it, and the names in Android/ */
    static String probeDir(String probe) {
        java.nio.file.Path d = java.nio.file.Paths.get(probe).getParent();
        String rl;
        try { rl = java.nio.file.Files.readSymbolicLink(d).toString(); } catch (java.nio.file.NotLinkException e) { rl = "notlink"; } catch (Exception e) { rl = e.getClass().getSimpleName(); }
        String[] a = new java.io.File("/storage/emulated/0/Android").list();
        return " probedir-link=" + java.nio.file.Files.isSymbolicLink(d) + " probedir-dir=" + java.nio.file.Files.isDirectory(d, java.nio.file.LinkOption.NOFOLLOW_LINKS)
            + " probedir-readlink=" + rl + " android=" + (a == null ? "-" : String.join(",", new java.util.TreeSet<>(java.util.Arrays.asList(a))));
    }
    static void log(String s) { System.err.println("ST " + s); }
    static final String APP = "io.github.jimbambuli.ahl.st";
    static PendingIntent logs;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        TextView v = new TextView(this);
        v.setText("Starter stand-in");
        setContentView(v);
        registerReceiver(new BroadcastReceiver() {
            @Override public void onReceive(Context c, Intent i) {
                logs = i.getParcelableExtra("open_logs", PendingIntent.class);
                log("ended " + i.getStringExtra("package") + " " + i.getStringExtra("reason") + " code " + i.getIntExtra("exit_code", -1) + " signal " + i.getIntExtra("signal", -1) + " logs " + (logs != null));
            }
        }, new IntentFilter("io.github.jimbambuli.ahl.settings.APP_ENDED"), RECEIVER_NOT_EXPORTED);
        log("starter up");
        run(getIntent());
    }
    @Override protected void onNewIntent(Intent i) { super.onNewIntent(i); run(i); }

    void run(Intent i) {
        if (i.getStringExtra("setup") != null) {
            log("setup " + i.getStringExtra("setup"));
            // the outcome as the starter app logs it, which ahl --setup-* waits for (here nothing is downloaded)
            android.util.Log.i("AhlSettings", "setup " + ("microg".equals(i.getStringExtra("setup")) ? "microG" : "Aurora Store") + ": done");
        }
        if (i.hasCategory(Intent.CATEGORY_HOME)) log("home");   // as the home screen (HOME role)
        // an APK the desktop opens with the starter (double click): content:// with read access, as the starter app gets it
        if (Intent.ACTION_VIEW.equals(i.getAction()) && i.getData() != null) new Thread(() -> {
            try (java.io.InputStream in = getContentResolver().openInputStream(i.getData())) { log("view " + i.getType() + " " + i.getData().getScheme() + " bytes " + in.readAllBytes().length); }
            catch (Exception e) { log("view " + e); }
        }).start();
        String c = i.getStringExtra("cmd");
        if (c == null) return;
        try {
            switch (c) {
                // its own directories as they resolve, and the volume of its cache (the system's packages' sandbox; tests/smoke/datapath.sh);
                // probe: a path of the shared storage as this sandbox, which sees all of it, resolves it
                case "paths": {
                    android.os.storage.StorageManager sm = getSystemService(android.os.storage.StorageManager.class);
                    log("paths cache=" + getCacheDir().getCanonicalPath() + " external=" + getExternalFilesDir(null).getCanonicalPath() + " uuid=" + sm.getUuidForPath(getCacheDir())
                        + (i.hasExtra("probe") ? " probe=" + new java.io.File(i.getStringExtra("probe")).getCanonicalPath() + probeDir(i.getStringExtra("probe")) : ""));
                    break;
                }
                case "usage": {
                    UsageStats u = getSystemService(UsageStatsManager.class).queryAndAggregateUsageStats(0, System.currentTimeMillis()).get(APP);
                    log("usage " + (u == null ? null : "last " + (System.currentTimeMillis() - u.getLastTimeUsed() < 600000) + " foreground " + (u.getTotalTimeInForeground() > 0)));
                    log("storage " + getSystemService(StorageStatsManager.class).queryStatsForPackage(StorageManager.UUID_DEFAULT, APP, Process.myUserHandle()).getDataBytes());
                    break;
                }
                // the storage an app takes, as App info's "Storage" shows it: its code, its data with the cache, the cache
                case "sizes": {
                    android.app.usage.StorageStats s = getSystemService(StorageStatsManager.class).queryStatsForPackage(StorageManager.UUID_DEFAULT, APP, Process.myUserHandle());
                    log("sizes app " + s.getAppBytes() + " data " + s.getDataBytes() + " cache " + s.getCacheBytes());
                    break;
                }
                // the debug app (the developer options' "Select debug app": IActivityManager.setDebugApp, SET_DEBUG_APP), kept
                case "debugapp": {
                    Object am = Class.forName("android.app.ActivityManager").getMethod("getService").invoke(null);
                    am.getClass().getMethod("setDebugApp", String.class, boolean.class, boolean.class).invoke(am, "1".equals(i.getStringExtra("on")) ? APP : null, false, true);
                    log("debugapp " + android.provider.Settings.Global.getString(getContentResolver(), android.provider.Settings.Global.DEBUG_APP));
                    break;
                }
                // the app's page of PermissionController in this task (no NEW_TASK; LAUNCH_PERMISSION_SETTINGS): Back comes back here
                case "permpage":
                    startActivity(new Intent("android.settings.APP_PERMISSIONS_SETTINGS").putExtra(Intent.EXTRA_PACKAGE_NAME, APP));
                    log("permpage started");
                    break;
                // one of Android's pages as the starter app opens it (its details: App info, the permissions, the notifications, install
                // unknown apps, uninstall; its menu: the autofill service): here in a task of its own (NEW_TASK), so a window of
                // the desktop: the stand-in's task is the home task, which has none (the starter app's are in its window's task)
                case "page": {
                    Intent p = new Intent(i.getStringExtra("action"));
                    if (i.getStringExtra("data") != null) p.setData(Uri.parse(i.getStringExtra("data")));
                    if (i.getStringExtra("extra") != null) p.putExtra(i.getStringExtra("extra"), i.getStringExtra("value"));
                    startActivity(p.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
                    log("page " + p.getAction() + " started");
                    break;
                }
                case "config": {
                    Bundle b = new Bundle();
                    for (String kv : i.getStringExtra("kv").split(",")) { String[] f = kv.split("=", 2); b.putString(f[0], f[1].equals("-") ? null : f[1]); }
                    call("put", b);
                    Bundle r = call("get", null);
                    log("config mouse " + r.getString("mouse") + " debug " + r.getString("debug") + " entry " + r.get("menu_entry"));
                    break;
                }
                case "menu": {
                    Bundle b = new Bundle();
                    b.putBoolean("on", i.getStringExtra("on").equals("1"));
                    log("menu " + call("menu", b).get("menu_entry"));
                    break;
                }
                // the starter's self-test at its start and its error report (for the starter itself, as the starter app asks)
                case "selftest": log("selftest limits " + getContentResolver().call(Uri.parse("content://io.github.jimbambuli.ahl.appconfig"), "selftest", getPackageName(), null).getStringArrayList("limits")); break;
                case "report": {
                    android.os.ParcelFileDescriptor fd = getContentResolver().call(Uri.parse("content://io.github.jimbambuli.ahl.appconfig"), "report", i.getStringExtra("pkg") != null ? i.getStringExtra("pkg") : getPackageName(), null).getParcelable("fd", android.os.ParcelFileDescriptor.class);
                    // a zip (the recordings' format): its entries one after the other, each after a line "# NAME"
                    StringBuilder t = new StringBuilder();
                    try (java.util.zip.ZipInputStream z = new java.util.zip.ZipInputStream(new android.os.ParcelFileDescriptor.AutoCloseInputStream(fd))) {
                        for (java.util.zip.ZipEntry e; (e = z.getNextEntry()) != null; )
                            t.append("# ").append(e.getName()).append('\n').append(new String(z.readAllBytes(), java.nio.charset.StandardCharsets.UTF_8)).append('\n');
                    }
                    java.nio.file.Files.write(new java.io.File(getFilesDir(), "report.txt").toPath(), t.toString().getBytes(java.nio.charset.StandardCharsets.UTF_8));
                    log("report lines " + t.toString().split("\n").length);
                    break;
                }
                case "logs": logs.send(); log("logs sent"); break;
                case "socket": {   // a program of this process at the broker socket of uid (the shared sandbox of the system's packages): does it get a service manager?
                    ProcessBuilder pb = new ProcessBuilder("/system/bin/keystore_cli_v2", "list").redirectErrorStream(true);
                    String uid = i.getStringExtra("uid");
                    if (uid != null) pb.environment().put("AHL_OWN_UID", uid);
                    java.lang.Process p = pb.start();
                    // a refused program finds no service and fails; one that hangs is ended here
                    boolean ended = p.waitFor(15, java.util.concurrent.TimeUnit.SECONDS);
                    String out = ended ? new String(p.getInputStream().readAllBytes()) : "";
                    if (!ended) p.destroyForcibly();
                    log("socket uid " + (uid == null ? "own" : uid) + " exit " + (ended ? String.valueOf(p.waitFor()) : "none") + " " + out.replace('\n', ' ').trim());
                    break;
                }
                case "setprop": {   // a program of this process sets a property of telephony (radio_prop), once with the radio's context in its environment
                    StringBuilder r = new StringBuilder();
                    for (String ctx : new String[] {null, "u:r:radio:s0"}) {
                        ProcessBuilder pb = new ProcessBuilder("/system/bin/setprop", "gsm.sim.state", "STANDIN").redirectErrorStream(true);
                        if (ctx != null) pb.environment().put("AHL_SELINUX_CONTEXT", ctx);
                        java.lang.Process p = pb.start();
                        boolean ended = p.waitFor(15, java.util.concurrent.TimeUnit.SECONDS);
                        if (!ended) p.destroyForcibly();
                        r.append(" exit ").append(ended ? String.valueOf(p.exitValue()) : "none");
                    }
                    java.lang.Process g = new ProcessBuilder("/system/bin/getprop", "gsm.sim.state").start();
                    String v = new String(g.getInputStream().readAllBytes()).trim();
                    g.waitFor(15, java.util.concurrent.TimeUnit.SECONDS);
                    log("setprop uid " + Process.myUid() + r + " value '" + v + "'");
                    break;
                }
                default: break;
            }
        } catch (Exception e) { log(c + " " + e); }
    }
    Bundle call(String m, Bundle b) { return getContentResolver().call(Uri.parse("content://io.github.jimbambuli.ahl.appconfig"), m, APP, b); }
}

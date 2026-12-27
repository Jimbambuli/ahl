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
    /** The probe's directory (Android/TYPE/PKG of the shared storage): link or directory, its readlink, and the names in Android/. */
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

    /** the kernel's answers at a file of the shared storage (storagelife.sh) */
    static void storage(String path) {
        String dir = path.substring(0, path.lastIndexOf('/'));
        System.err.println("STORAGE open " + errno(() -> android.system.Os.close(android.system.Os.open(path, android.system.OsConstants.O_RDONLY, 0))));
        System.err.println("STORAGE list " + errno(() -> android.system.Os.close(android.system.Os.open(dir.substring(0, dir.indexOf("/emulated/0") + 11), android.system.OsConstants.O_RDONLY, 0))));
        System.err.println("STORAGE create " + errno(() -> android.system.Os.mkdir(dir.substring(0, dir.indexOf("/emulated/0") + 11) + "/AhlOther", 0700)));
        System.err.println("STORAGE done");
    }
    interface Call { void run() throws android.system.ErrnoException; }
    static String errno(Call c) { try { c.run(); return "ok"; } catch (android.system.ErrnoException e) { return "err " + e.errno; } }

    void run(Intent i) {
        if (i.getStringExtra("setup") != null) {
            log("setup " + i.getStringExtra("setup"));
            String outcome = "setup " + ("microg".equals(i.getStringExtra("setup")) ? "microG" : "Aurora Store") + ": done";
            android.util.Log.i("AhlSettings", outcome);
            android.os.Messenger asked = i.getParcelableExtra("answer");
            if (asked != null) try {
                android.os.Message m = android.os.Message.obtain();
                m.getData().putString("outcome", outcome);
                asked.send(m);
            } catch (android.os.RemoteException e) { android.util.Log.w("AhlSettings", "setup", e); }
        }
        if (i.hasCategory(Intent.CATEGORY_HOME)) log("home");
        if (Intent.ACTION_VIEW.equals(i.getAction()) && i.getData() != null) new Thread(() -> {
            try (java.io.InputStream in = getContentResolver().openInputStream(i.getData())) { log("view " + i.getType() + " " + i.getData().getScheme() + " bytes " + in.readAllBytes().length); }
            catch (Exception e) { log("view " + e); }
        }).start();
        if (i.getStringExtra("storage") != null) storage(i.getStringExtra("storage"));
        String c = i.getStringExtra("cmd");
        if (c == null) return;
        try {
            switch (c) {
                // own directories as they resolve and the cache volume (datapath.sh); probe: a shared-storage path this sandbox resolves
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
                case "sizes": {
                    android.app.usage.StorageStats s = getSystemService(StorageStatsManager.class).queryStatsForPackage(StorageManager.UUID_DEFAULT, APP, Process.myUserHandle());
                    log("sizes app " + s.getAppBytes() + " data " + s.getDataBytes() + " cache " + s.getCacheBytes());
                    break;
                }
                case "debugapp": {
                    Object am = Class.forName("android.app.ActivityManager").getMethod("getService").invoke(null);
                    am.getClass().getMethod("setDebugApp", String.class, boolean.class, boolean.class).invoke(am, "1".equals(i.getStringExtra("on")) ? APP : null, false, true);
                    log("debugapp " + android.provider.Settings.Global.getString(getContentResolver(), android.provider.Settings.Global.DEBUG_APP));
                    break;
                }
                // PermissionController's app page in this task (no NEW_TASK): Back returns here
                case "permpage":
                    startActivity(new Intent("android.settings.APP_PERMISSIONS_SETTINGS").putExtra(Intent.EXTRA_PACKAGE_NAME, APP));
                    log("permpage started");
                    break;
                // one of Android's pages as the starter opens it, in a task of its own (NEW_TASK) so it gets a desktop window: the stand-in's task is the home task, which has none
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
                case "selftest": log("selftest limits " + getContentResolver().call(Uri.parse("content://io.github.jimbambuli.ahl.appconfig"), "selftest", getPackageName(), null).getStringArrayList("limits")); break;
                case "report": {
                    android.os.ParcelFileDescriptor fd = getContentResolver().call(Uri.parse("content://io.github.jimbambuli.ahl.appconfig"), "report", i.getStringExtra("pkg") != null ? i.getStringExtra("pkg") : getPackageName(), null).getParcelable("fd", android.os.ParcelFileDescriptor.class);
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
                case "socket": {  // a program at the broker socket of uid (shared sandbox of the system's packages): does it get a service manager?
                    ProcessBuilder pb = new ProcessBuilder("/system/bin/keystore_cli_v2", "list").redirectErrorStream(true);
                    String uid = i.getStringExtra("uid");
                    if (uid != null) pb.environment().put("AHL_OWN_UID", uid);
                    java.lang.Process p = pb.start();
                    boolean ended = p.waitFor(15, java.util.concurrent.TimeUnit.SECONDS);
                    String out = ended ? new String(p.getInputStream().readAllBytes()) : "";
                    if (!ended) p.destroyForcibly();
                    log("socket uid " + (uid == null ? "own" : uid) + " exit " + (ended ? String.valueOf(p.waitFor()) : "none") + " " + out.replace('\n', ' ').trim());
                    break;
                }
                case "setprop": {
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

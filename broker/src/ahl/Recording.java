package ahl;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.RandomAccessFile;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Comparator;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import java.util.concurrent.ConcurrentHashMap;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;

/**
 * «Debug» of an app (AppConfig "debug", the starter's setting of the app; once: the next start only): from its first process
 * to the end of its last one a recording in AHL_LOG/debug, made of what ActivityManagerService tells and dumps. Each time a
 * process of it comes to the foreground (IProcessObserver.onForegroundActivitiesChanged), 1.5 s later a snapshot: its
 * activities' own dumps (dumpsys activity PACKAGE: ActivityManagerService asks the app's process, IApplicationThread
 * .dumpActivity, whose View Hierarchy holds no text) with the lines of its log since the snapshot before. When its last
 * process has ended, one zip of it (PACKAGE-TIME.zip) with manifest.json and CONTENTS.txt; the folder goes. The layout is
 * apk-starter-debug's, whose rules for personal data apply (its sanitize.py: home, user, host, secrets, e-mail, IP and MAC
 * addresses); "full" keeps everything (the name ends in -FULL). The newest 5 of an app are kept, at most 200 MB of all.
 * The error report of AHL Settings (report()) is a zip of the same format and with the same rules, made at once.
 */
final class Recording {
    static final int KEEP = 5, MAX_SNAPSHOTS = 50;
    static final long MAX_BYTES = 200L << 20, SNAPSHOT_MS = 1500;
    private static final Map<Integer, Recording> RUNNING = new ConcurrentHashMap<>();   // by uid
    private static final Map<Integer, Integer> UIDS = new ConcurrentHashMap<>();        // pid -> uid of the recorded apps' processes
    private static android.os.Handler handler;

    final String pkg; final int uid; final boolean full; final File dir, log; long logPos; int n;
    final Map<String, Integer> removed = new TreeMap<>(), ids = new TreeMap<>();
    final List<String> steps = new ArrayList<>();

    private Recording(String pkg, int uid, boolean full) {
        this.pkg = pkg; this.uid = uid; this.full = full;
        log = D.logPath(pkg);
        logPos = log.length();
        dir = new File(root(), pkg + "-" + now() + (full ? "-FULL" : ""));
    }
    private static String now() { return new java.text.SimpleDateFormat("yyyyMMdd-HHmmss", java.util.Locale.ROOT).format(new java.util.Date()); }
    static File root() { return new File(System.getenv("AHL_LOG"), "debug"); }

    static void start() throws android.os.RemoteException {
        android.os.HandlerThread t = new android.os.HandlerThread("recording");
        t.start();
        handler = t.getThreadHandler();
        android.app.ActivityManager.getService().registerProcessObserver(new Observer());
    }

    /** the apps' processes: a recording starts with the first one of an app with "debug", ends after its last one */
    private static final class Observer extends android.app.IProcessObserver.Stub {
        @Override public void onProcessStarted(int pid, int processUid, int packageUid, String packageName, String processName) {
            if (packageName == null || android.os.UserHandle.getAppId(packageUid) < android.os.Process.FIRST_APPLICATION_UID) return;
            if (UIDS.containsValue(packageUid)) { UIDS.put(pid, packageUid); return; }   // another process of a recorded start
            String how = AppConfig.recording(packageName);
            if (how == null) return;
            UIDS.put(pid, packageUid);
            handler.post(() -> {
                if (RUNNING.containsKey(packageUid)) return;
                Recording r = new Recording(packageName, packageUid, "full".equals(how));
                if (!r.dir.mkdirs()) { D.warn("broker: recording " + r.dir + " not made"); return; }
                RUNNING.put(packageUid, r);
                D.log("broker: recording " + r.dir);
            });
        }
        @Override public void onForegroundActivitiesChanged(int pid, int uid, boolean foreground) {
            if (!foreground || !UIDS.containsKey(pid)) return;
            handler.postDelayed(() -> { Recording r = RUNNING.get(uid); if (r != null) r.snapshot(); }, SNAPSHOT_MS);
        }
        @Override public void onForegroundServicesChanged(int pid, int uid, int serviceTypes) { }
        @Override public void onProcessDied(int pid, int uid) {
            Integer u = UIDS.remove(pid);
            if (u == null || UIDS.containsValue(u)) return;   // its last process
            handler.post(() -> {
                Recording r = RUNNING.remove(u);
                if (r == null) return;
                try { r.finish(); } catch (IOException | RuntimeException e) { D.warn("broker: recording " + r.dir + ": " + e); }
            });
        }
    }

    // ---- a recording (handler)

    private void snapshot() {
        if (n >= MAX_SNAPSHOTS) return;
        try {
            // its activities, the top one first (ActivityTaskManager's order); the step is named after the top one
            String top = null;
            for (android.app.ActivityManager.RunningTaskInfo t : SystemServices.ctx.getSystemService(android.app.ActivityManager.class).getRunningTasks(20))
                if (t.topActivity != null && t.topActivity.getPackageName().equals(pkg)) { top = t.topActivity.getClassName(); break; }
            if (top == null) return;
            String name = String.format(java.util.Locale.ROOT, "%02d-%s", n++, top.substring(top.lastIndexOf('.') + 1).replaceAll("[^A-Za-z0-9_.-]+", "_"));
            File d = new File(dir, name);
            d.mkdirs();
            File raw = new File(d, "activity.txt");
            try (FileOutputStream o = new FileOutputStream(raw)) {
                android.os.ServiceManager.getService("activity").dump(o.getFD(), new String[] {pkg + "/"});
            }
            clean(raw);
            log(new File(d, "log.txt"));
            steps.add(name);
            D.log("broker: recording " + dir.getName() + ": " + name);
        } catch (IOException | android.os.RemoteException | RuntimeException e) { D.warn("broker: recording " + dir + ": " + e); }
    }

    /** The app's log since the last time. */
    private void log(File to) throws IOException {
        byte[] b = new byte[0];
        if (log.exists()) try (RandomAccessFile f = new RandomAccessFile(log, "r")) {
            if (f.length() < logPos) logPos = 0;
            b = new byte[(int) Math.min(f.length() - logPos, 32 << 20)];
            f.seek(logPos); f.readFully(b); logPos += b.length;
        }
        String s = new String(b, StandardCharsets.UTF_8);
        Files.write(to.toPath(), (full ? s : text(s)).getBytes(StandardCharsets.UTF_8));
    }
    private void clean(File f) throws IOException {
        if (!full && f.exists()) Files.write(f.toPath(), text(new String(Files.readAllBytes(f.toPath()), StandardCharsets.UTF_8)).getBytes(StandardCharsets.UTF_8));
    }

    private void finish() throws IOException {
        log(new File(dir, "log-end.txt"));
        Files.write(new File(dir, "manifest.json").toPath(), manifest(pkg, dir.getName(), full, steps).getBytes(StandardCharsets.UTF_8));
        StringBuilder c = new StringBuilder("Recording of " + pkg + " by AHL\n\nNN-ACTIVITY/activity.txt  its activities' own dumps (View Hierarchy: no text)\n"
                + "NN-ACTIVITY/log.txt       the app's log until then; log-end.txt: the rest\n\n");
        if (full) c.append("NOTHING WAS REMOVED: do not pass it on.\n");
        else removedList(c);
        Files.write(new File(dir, "CONTENTS.txt").toPath(), c.toString().getBytes(StandardCharsets.UTF_8));
        File zip = new File(dir.getPath() + ".zip");
        try (ZipOutputStream z = new ZipOutputStream(new FileOutputStream(zip)); java.util.stream.Stream<java.nio.file.Path> w = Files.walk(dir.toPath())) {
            for (java.nio.file.Path p : (Iterable<java.nio.file.Path>) w.filter(Files::isRegularFile)::iterator) {
                z.putNextEntry(new ZipEntry(dir.getName() + "/" + dir.toPath().relativize(p)));
                Files.copy(p, z);
            }
        }
        StandIns.deleteTree(dir.toPath());
        D.log("broker: recording " + zip + " (" + zip.length() / 1024 + " kB, " + steps.size() + " snapshots)");
        File[] all = root().listFiles((x, f) -> f.endsWith(".zip"));
        if (all == null) return;
        Arrays.sort(all, Comparator.comparingLong(File::lastModified).reversed());
        int mine = 0; long sum = 0;
        for (File f : all) {
            sum += f.length();
            if (f.getName().startsWith(pkg + "-") && ++mine > KEEP || sum > MAX_BYTES && !f.equals(zip)) f.delete();
        }
    }

    private static String manifest(String pkg, String name, boolean full, List<String> steps) {
        String version = "";
        try { version = String.valueOf(SystemServices.ctx.getPackageManager().getPackageInfo(pkg, 0).versionName).replaceAll("[\"\\\\]", "_"); }
        catch (android.content.pm.PackageManager.NameNotFoundException e) { /* removed meanwhile, or the world's report */ }
        return "{\"format\": \"apk-starter-debug/1\", \"target\": \"ahl\", \"package\": \"" + pkg
                + "\", \"version\": \"" + version + "\", \"recorded\": \"" + name + "\", \"full\": " + full
                + ", \"steps\": [" + (steps.isEmpty() ? "" : "\"" + String.join("\", \"", steps) + "\"") + "]}\n";
    }
    private void removedList(StringBuilder c) {
        c.append("Removed (number of places):\n");
        for (Map.Entry<String, Integer> e : removed.entrySet()) c.append("  ").append(e.getKey()).append(": ").append(e.getValue()).append('\n');
    }

    // ---- the error report (AHL Settings' page Troubleshooting, AppConfig "report")

    /** The error report of the app pkg (null: of the world alone) as a zip of the recordings' format (manifest.json,
     *  CONTENTS.txt), without personal data (text()): the versions and the self-test's reports and limits, the system's
     *  features, the app's package and permissions, its log (the last 2 MB), the broker's log, and its crashes and hangs as
     *  ActivityManagerService and DropBoxManagerService keep them (ApplicationExitInfo; data_app_crash, data_app_anr,
     *  data_app_native_crash with the stack, the tombstone of a native crash), with the world's own (system_server_*) */
    static byte[] report(String pkg) throws IOException {
        String name = (pkg == null ? "ahl" : pkg) + "-" + now() + "-report";
        Recording r = new Recording(pkg == null ? "ahl" : pkg, 0, false);
        android.content.Context ctx = SystemServices.ctx;
        android.content.pm.PackageManager pm = ctx.getPackageManager();
        Map<String, String> files = new java.util.LinkedHashMap<>();
        StringBuilder v = new StringBuilder("fingerprint ").append(android.os.Build.FINGERPRINT).append('\n');
        v.append("security patch ").append(android.os.Build.VERSION.SECURITY_PATCH).append('\n');
        try (java.io.BufferedReader b = new java.io.BufferedReader(new java.io.InputStreamReader(
                new ProcessBuilder("/system/bin/getprop").redirectErrorStream(true).start().getInputStream()))) {
            for (String l; (l = b.readLine()) != null; ) if (l.startsWith("[ro.ahl.")) v.append(l).append('\n');
        }
        v.append("limits ").append(AppConfig.limits(pm)).append('\n');
        files.put("versions.txt", v.toString());
        StringBuilder f = new StringBuilder();
        for (android.content.pm.FeatureInfo i : pm.getSystemAvailableFeatures())
            f.append(i.name != null ? i.name + (i.version != 0 ? " " + i.version : "") : "opengles " + i.getGlEsVersion()).append('\n');
        files.put("features.txt", f.toString());
        if (pkg != null) {
            StringBuilder a = new StringBuilder();
            try {
                android.content.pm.PackageInfo p = pm.getPackageInfo(pkg, android.content.pm.PackageManager.GET_PERMISSIONS);
                a.append(pkg).append(' ').append(p.versionName).append(" (").append(p.getLongVersionCode()).append(")\n")
                 .append("target sdk ").append(p.applicationInfo.targetSdkVersion).append(", min sdk ").append(p.applicationInfo.minSdkVersion)
                 .append(", abi ").append(p.applicationInfo.primaryCpuAbi).append(", debuggable ")
                 .append((p.applicationInfo.flags & android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) != 0).append('\n');
                if (p.requestedPermissions != null) for (int i = 0; i < p.requestedPermissions.length; i++)
                    a.append(p.requestedPermissions[i]).append((p.requestedPermissionsFlags[i] & android.content.pm.PackageInfo.REQUESTED_PERMISSION_GRANTED) != 0 ? " granted" : "").append('\n');
            } catch (android.content.pm.PackageManager.NameNotFoundException e) { a.append(pkg).append(": not installed\n"); }
            files.put("app.txt", a.toString());
            files.put("log.txt", r.text(tail(D.logPath(pkg), 2 << 20)));
            File before = new File(D.logPath(pkg) + ".1");   // the run before (ahl: newlog), or the part of this one before 4 MB
            if (before.exists()) files.put("log.1.txt", r.text(tail(before, 2 << 20)));
        } else {
            StringBuilder a = new StringBuilder();
            for (android.content.pm.PackageInfo p : pm.getInstalledPackages(0))
                if (p.applicationInfo != null && (p.applicationInfo.flags & android.content.pm.ApplicationInfo.FLAG_SYSTEM) == 0)
                    a.append(p.packageName).append(' ').append(p.versionName).append(" (").append(p.getLongVersionCode()).append(")\n");
            files.put("apps.txt", a.toString());
        }
        files.put("broker-log.txt", r.text(tail(new File(System.getenv("AHL_LOG"), "broker.log"), 2 << 20)));
        files.put("crashes.txt", r.text(crashes(ctx, pkg)));
        StringBuilder c = new StringBuilder("Error report of " + (pkg == null ? "the world" : pkg) + " by AHL\n\n");
        for (String n : files.keySet()) c.append(n).append('\n');
        c.append('\n');
        r.removedList(c);
        files.put("CONTENTS.txt", c.toString());
        files.put("manifest.json", manifest(r.pkg, name, false, java.util.Collections.emptyList()));
        java.io.ByteArrayOutputStream out = new java.io.ByteArrayOutputStream();
        try (ZipOutputStream z = new ZipOutputStream(out)) {
            for (Map.Entry<String, String> e : files.entrySet()) {
                z.putNextEntry(new ZipEntry(name + "/" + e.getKey()));
                z.write(e.getValue().getBytes(StandardCharsets.UTF_8));
            }
        }
        return out.toByteArray();
    }

    /** the end of a file, at most max bytes from a line's start */
    static String tail(File f, int max) throws IOException {
        if (!f.exists()) return "";
        try (RandomAccessFile a = new RandomAccessFile(f, "r")) {
            long from = Math.max(0, a.length() - max);
            byte[] b = new byte[(int) (a.length() - from)];
            a.seek(from); a.readFully(b);
            String s = new String(b, StandardCharsets.UTF_8);
            int nl = from > 0 ? s.indexOf('\n') : -1;
            return nl >= 0 ? s.substring(nl + 1) : s;
        }
    }

    /** the crashes and hangs of pkg (null: the world's) the system kept: ApplicationExitInfo, then DropBox' entries */
    private static String crashes(android.content.Context ctx, String pkg) {
        StringBuilder b = new StringBuilder();
        if (pkg != null) {
            b.append("# exits (ActivityManager.getHistoricalProcessExitReasons)\n");
            for (android.app.ApplicationExitInfo e : ctx.getSystemService(android.app.ActivityManager.class).getHistoricalProcessExitReasons(pkg, 0, 50))
                b.append(e).append('\n');
        }
        android.os.DropBoxManager db = ctx.getSystemService(android.os.DropBoxManager.class);
        String[] tags = pkg != null ? new String[] {"data_app_crash", "data_app_anr", "data_app_native_crash"}
                : new String[] {"system_server_crash", "system_server_anr", "system_server_native_crash", "system_server_wtf", "SYSTEM_TOMBSTONE"};
        for (String tag : tags) {
            long t = 0;
            for (android.os.DropBoxManager.Entry e; (e = db.getNextEntry(tag, t)) != null; e.close()) {
                t = e.getTimeMillis();
                String s = e.getText(256 << 10);
                if (s == null || pkg != null && !s.contains("\nPackage: " + pkg + " v")) continue;   // (AMS' header: a line per package)
                b.append("\n# ").append(tag).append(' ').append(new java.util.Date(t)).append('\n').append(s).append('\n');
            }
        }
        return b.toString();
    }

    // ---- personal data (apk-starter-debug's sanitize.py)

    private static final Pattern SECRET = Pattern.compile("(?i)\\b(authorization|cookie|set-cookie|bearer)(\\s*[:=]?\\s+)[^\\s\"']{6,}"
            + "|(?<![\\w.-])(token|access_token|password|passwd|secret|api_?key|session_?id|sid|auth)=([^&\\s\"'<>;]+)");
    private static final Pattern EMAIL = Pattern.compile("(?<![\\w@.%+-])[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\\.[A-Za-z0-9-]+)*\\.[A-Za-z]{2,}(?![\\w@-])");
    private static final Pattern IPV4 = Pattern.compile("(?<![\\w.])(?:\\d{1,3}\\.){3}\\d{1,3}(?![\\w.])");
    private static final Pattern IPV6 = Pattern.compile("(?<![\\w:.])(?:[0-9A-Fa-f]{1,4}:){3,7}[0-9A-Fa-f]{1,4}(?![\\w:])");
    private static final Pattern MAC = Pattern.compile("(?<![\\w:])(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}(?![\\w:])");

    String text(String t) {
        String home = System.getenv("AHL_DESKTOP_HOME"), user = System.getenv("USER"), host = null;
        if (home == null) home = System.getenv("HOME");
        try { host = new String(Files.readAllBytes(new File("/proc/sys/kernel/hostname").toPath())).trim(); } catch (IOException e) { /* none */ }
        if (home != null && home.length() > 1) t = sub("home", Pattern.compile(Pattern.quote(home) + "(?![\\w.-])"), t, m -> "~");
        t = sub("home", Pattern.compile("/home/[^/\\s\"':]+"), t, m -> "~");
        if (user != null && user.length() >= 3) t = sub("user", Pattern.compile("(?<![\\w.-])" + Pattern.quote(user) + "(?![\\w-])"), t, m -> "<user>");
        if (host != null && host.length() >= 3) t = sub("host", Pattern.compile("(?i)(?<![\\w.-])" + Pattern.quote(host) + "(?![\\w-])"), t, m -> "<host>");
        t = sub("secret", SECRET, t, m -> (m.group(1) != null ? m.group(1) + m.group(2) : m.group(3) + "=") + "<secret>");
        t = sub("email", EMAIL, t, m -> id("email", m.group()));
        t = sub("mac", MAC, t, m -> id("mac", m.group()));
        t = sub("ip", IPV4, t, m -> m.group().startsWith("127.") || m.group().equals("0.0.0.0") || !m.group().matches("((25[0-5]|2[0-4]\\d|1?\\d?\\d)(\\.|$)){4}") ? m.group() : id("ip", m.group()));
        return sub("ip", IPV6, t, m -> id("ip", m.group()));
    }
    private String id(String rule, String v) {
        Integer k = ids.get(rule + " " + v);
        if (k == null) ids.put(rule + " " + v, k = (int) ids.keySet().stream().filter(y -> y.startsWith(rule + " ")).count() + 1);
        return "<" + rule + "-" + k + ">";
    }
    private String sub(String rule, Pattern p, String t, java.util.function.Function<Matcher, String> f) {
        Matcher m = p.matcher(t);
        StringBuffer b = new StringBuffer();
        int k = 0;
        while (m.find()) { String r = f.apply(m); if (!r.equals(m.group())) k++; m.appendReplacement(b, Matcher.quoteReplacement(r)); }
        m.appendTail(b);
        if (k > 0) removed.merge(rule, k, Integer::sum);
        return b.toString();
    }
}

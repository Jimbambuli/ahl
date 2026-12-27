package ahl;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.util.HashMap;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** The log of each app as a file of the desktop (AHL_LOG/PACKAGE.log, D.logFile). An app logs to logd as on a device (RuntimeInit sends System.out and System.err there too); one logcat of the world follows the buffers and sorts lines by process. */
final class AppLogs {
    private static final Pattern LINE = Pattern.compile("^\\S+ \\S+ +(\\d+) +\\d+ ([VDIWEF]) .*$");

    /** pid -> package of the processes ahl.SystemZygote forked, known before their first line (AMS knows a process only once it attached) */
    private static final Map<Integer, String> FORKED = new java.util.concurrent.ConcurrentHashMap<>();
    static void forked(int pid, String pkg) { FORKED.put(pid, pkg); }
    /** the number is another process' now */
    static void forget(int pid) { FORKED.remove(pid); NAMES.remove(pid); }
    private static final Map<Integer, String> NAMES = new java.util.concurrent.ConcurrentHashMap<>();   // ... of those AMS was asked for ("": none)

    private static int tid(String l) {
        String[] f = l.trim().split(" +", 5);
        try { return f.length > 3 ? Integer.parseInt(f[3]) : -1; } catch (NumberFormatException e) { return -1; }
    }

    static void start() {
        Thread t = new Thread(AppLogs::follow, "app logs");
        t.setDaemon(true);
        t.start();
    }

    private static void follow() {
        ProcessBuilder pb = new ProcessBuilder("/system/bin/logcat", "-b", "main,system,crash", "-v", "threadtime");
        pb.environment().clear();
        pb.environment().put("PATH", "/system/bin");
        pb.redirectError(ProcessBuilder.Redirect.to(new java.io.File("/dev/null")));
        android.app.ActivityManager am = SystemServices.ctx.getSystemService(android.app.ActivityManager.class);
        Map<String, LogFile> files = new HashMap<>();
        long asked = 0;
        try (BufferedReader r = new BufferedReader(new InputStreamReader(pb.start().getInputStream(), StandardCharsets.UTF_8))) {
            for (String l; (l = r.readLine()) != null; ) {
                Matcher m = LINE.matcher(l);
                if (!m.matches()) continue;
                int pid = Integer.parseInt(m.group(1));
                LogReaders.seen(pid, tid(l));
                D.keepSmall();
                String pkg = pid == android.os.Process.myPid() ? "system" : FORKED.getOrDefault(pid, NAMES.get(pid));
                long now = android.os.SystemClock.uptimeMillis();
                // a process not seen yet, or not as an app's (it may not have attached yet): asked again, at most once a second
                if (pkg == null || pkg.isEmpty() && now - asked > 1000) {
                    asked = now;
                    java.util.List<android.app.ActivityManager.RunningAppProcessInfo> ps = am.getRunningAppProcesses();
                    if (ps != null) for (android.app.ActivityManager.RunningAppProcessInfo p : ps)
                        if (android.os.UserHandle.getAppId(p.uid) >= android.os.Process.FIRST_APPLICATION_UID && p.pkgList != null && p.pkgList.length > 0)
                            NAMES.put(p.pid, p.pkgList[0]);
                    pkg = NAMES.computeIfAbsent(pid, x -> "");
                }
                if (pkg.isEmpty() || pkg.equals("system") && !D.verbose && "VDI".contains(m.group(2))) continue;
                files.computeIfAbsent(pkg, LogFile::new).line(l);
            }
        } catch (IOException e) { D.warn("broker: logcat: " + e); }
        D.log("broker: logcat ended: no app logs as files from now on");
    }
}

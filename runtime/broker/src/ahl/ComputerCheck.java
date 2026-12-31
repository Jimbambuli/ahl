package ahl;

import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;

/** Does this computer suit AHL, and what does AHL take of it? Asked beside the broker's sandbox, which does not see the machine (rust/checks). */
final class ComputerCheck {
    private ComputerCheck() {}

    /** What all of AHL's processes take without those of the apps, whose sandboxes' first processes these are: kB (PSS), kB with the apps, clock ticks since the first question; null: no answer. */
    static long[] usage(java.util.List<Long> apps) {
        String n = String.valueOf(android.os.SystemClock.elapsedRealtimeNanos()), space;
        try { space = android.system.Os.readlink("/proc/self/ns/pid").replaceAll("[^0-9]", ""); }
        catch (android.system.ErrnoException e) { return null; }
        StringBuilder q = new StringBuilder(n + " " + space);
        for (long p : apps) q.append(' ').append(p);
        File f = new File(System.getenv("AHL_OUTSIDE"), "check." + n);
        if (!AppConfig.tell("check.fifo", q.toString())) return null;
        for (int i = 0; i < 150 && !f.exists(); i++) android.os.SystemClock.sleep(20);   // (a look at the computer may be under way there)
        try {
            String[] w = new String(Files.readAllBytes(f.toPath()), StandardCharsets.US_ASCII).trim().split(" ");
            return w.length == 3 ? new long[] {Long.parseLong(w[0]), Long.parseLong(w[1]), Long.parseLong(w[2])} : null;
        } catch (IOException e) { return null; }
        finally { f.delete(); }
    }

    /** A head, then a line per point, without personal data; none: no answer. Blocks for seconds. */
    static String[] lines() {
        String n = String.valueOf(android.os.SystemClock.elapsedRealtimeNanos());
        File f = new File(System.getenv("AHL_OUTSIDE"), "check." + n);
        if (!AppConfig.tell("check.fifo", n)) return new String[0];
        for (int i = 0; i < 300 && !f.exists(); i++) android.os.SystemClock.sleep(100);   // (a driver or a portal that hangs: the check's own limits)
        try {
            Redaction r = new Redaction(System.getenv("AHL_DESKTOP_HOME") != null ? System.getenv("AHL_DESKTOP_HOME") : System.getenv("HOME"), System.getenv("USER"), System.getenv("HOSTNAME"));
            return r.text(new String(Files.readAllBytes(f.toPath()), StandardCharsets.UTF_8)).split("\n");
        } catch (IOException e) {
            D.warn("check: " + e);
            return new String[0];
        }
    }
}

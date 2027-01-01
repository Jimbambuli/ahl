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

    /** A head, then a line per point, as they are; none: no answer. Blocks for seconds. */
    static String[] lines() {
        String n = String.valueOf(android.os.SystemClock.elapsedRealtimeNanos());
        File f = new File(System.getenv("AHL_OUTSIDE"), "check." + n);
        if (!AppConfig.tell("check.fifo", n)) return new String[0];
        for (int i = 0; i < 300 && !f.exists(); i++) android.os.SystemClock.sleep(100);   // (a driver or a portal that hangs: the check's own limits)
        try {
            return new String(Files.readAllBytes(f.toPath()), StandardCharsets.UTF_8).split("\n");
        } catch (IOException e) {
            D.warn("check: " + e);
            return new String[0];
        }
    }

    /** The same lines without personal data, to be copied. */
    static String[] redacted(String[] lines) {
        java.util.List<String> cards = new java.util.ArrayList<>();
        for (String l : lines) {
            String[] f = l.split("\t", -1);
            if (f.length == 7 && f[1].equals("vulkan")) java.util.Collections.addAll(cards, f[6].split(", "));
        }
        return Redaction.here(cards).text(String.join("\n", lines)).split("\n");
    }
}

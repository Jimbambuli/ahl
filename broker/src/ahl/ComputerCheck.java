package ahl;

import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;

/** Does this computer suit AHL? Asked beside the broker's sandbox, which does not see the machine (broker/check.sh: checks_serve). */
final class ComputerCheck {
    private ComputerCheck() {}

    /** A head, then a line per point, without personal data; none: no answer. Blocks for seconds. */
    static String[] lines() {
        String n = String.valueOf(android.os.SystemClock.elapsedRealtimeNanos());
        File f = new File(System.getenv("AHL_RUN"), "check." + n);
        if (!AppConfig.tell("check.fifo", n)) return new String[0];
        for (int i = 0; i < 300 && !f.exists(); i++) android.os.SystemClock.sleep(100);   // (a driver or a portal that hangs: check.sh's own limits)
        try {
            Redaction r = new Redaction(System.getenv("AHL_DESKTOP_HOME") != null ? System.getenv("AHL_DESKTOP_HOME") : System.getenv("HOME"), System.getenv("USER"), System.getenv("HOSTNAME"));
            return r.text(new String(Files.readAllBytes(f.toPath()), StandardCharsets.UTF_8)).split("\n");
        } catch (IOException e) {
            D.warn("check: " + e);
            return new String[0];
        } finally { f.delete(); }
    }
}

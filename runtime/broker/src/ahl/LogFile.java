package ahl;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;

/** A log file of the desktop's side while lines come: kept under its limit (D.logFile). A file system that takes none (full) costs lines, never the one that writes them. */
final class LogFile implements AutoCloseable {
    private static final long CHECK_MS = 1000, AGAIN_MS = 10_000;
    private final String name;
    private FileOutputStream out;
    private long checked, again;
    private boolean failed;

    LogFile(String name) { this.name = name; }

    void line(String l) {
        long now = android.os.SystemClock.uptimeMillis();
        if (out != null && now - checked > CHECK_MS) {
            checked = now;
            if (stale()) close();
        }
        if (out == null && now < again) return;
        try {
            if (out == null) { out = new FileOutputStream(D.logFile(name), true); checked = now; }
            out.write((l + "\n").getBytes(StandardCharsets.UTF_8));
            failed = false;
        } catch (IOException e) {
            if (!failed) D.warn("broker: log of " + name + ": " + e + ", lines of it are lost");
            failed = true;
            again = now + AGAIN_MS;
            close();
        }
    }

    /** too large, or another file is there now */
    private boolean stale() {
        File f = D.logPath(name);
        try { return f.length() > D.logLimit() || android.system.Os.stat(f.getPath()).st_ino != android.system.Os.fstat(out.getFD()).st_ino; }
        catch (android.system.ErrnoException | IOException e) { return true; }
    }

    @Override public void close() {
        if (out != null) try { out.close(); } catch (IOException e) { }
        out = null;
    }
}

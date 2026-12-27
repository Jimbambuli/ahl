package io.github.jimbambuli.ahl.settings;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;

/** Limits of what an app may give to install: no answer, no end. Run by tools/update-test.sh. */
public final class InstallerTest {
    static int failures;

    static void check(String what, boolean ok) {
        System.out.println((ok ? "ok   " : "FAIL ") + what);
        if (!ok) failures++;
    }

    static String failure(java.util.concurrent.Callable<?> c) {
        try {
            c.call();
            return "none";
        } catch (Exception e) {
            return e instanceof IOException ? String.valueOf(e.getMessage()) : e.toString();
        }
    }

    public static void main(String[] a) throws Exception {
        long t = System.nanoTime();
        check("no answer: given up", failure(() -> Installer.answer(() -> { Thread.sleep(60_000); return 1; }, 1)).contains("does not answer"));
        check("... in time", System.nanoTime() - t < 10_000_000_000L);
        check("an answer", Installer.answer(() -> "x", 5).equals("x"));
        check("a provider's own error is told", failure(() -> Installer.answer(() -> { throw new IOException("gone"); }, 5)).equals("gone"));
        check("a refusal is an IOException", failure(() -> Installer.answer(() -> { throw new SecurityException("no grant"); }, 5)).contains("no grant"));
        InputStream endless = new InputStream() {
            @Override public int read() { return 0; }
            @Override public int read(byte[] b, int off, int len) { return len; }
        };
        long[] left = {10 << 20};
        long[] written = {0};
        OutputStream count = new OutputStream() {
            @Override public void write(int b) { written[0]++; }
            @Override public void write(byte[] b, int off, int len) { written[0] += len; }
        };
        check("a file without an end: given up", failure(() -> { Installer.copy(endless, count, left); return 0; }).contains("too large"));
        check("... before the limit is passed", written[0] <= 10 << 20);
        long[] room = {5};
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        Installer.copy(new java.io.ByteArrayInputStream(new byte[] {1, 2, 3, 4, 5}), out, room);
        check("a file of just the room", out.size() == 5 && room[0] == 0);
        check("no room on a full disk", Installer.room(500L << 20) == 0 && Installer.room(3L << 30) == 1L << 30);
        System.exit(failures == 0 ? 0 : 1);
    }
}

package io.github.jimbambuli.ahl.settings;

import com.sun.net.httpserver.HttpServer;

import java.io.File;
import java.io.IOException;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.security.MessageDigest;
import java.util.HexFormat;
import java.util.List;
import java.util.Map;

/** The check for newer microG versions against a local source, never the network: run by tools/update-test.sh (no JUnit: a main that exits 1 on a failure). */
public final class SetupUpdateTest {
    static final String GMS = Setup.GMS, VEN = Setup.VENDING;
    static int failures;
    static byte[] gmsApk = "gms-new".getBytes(StandardCharsets.UTF_8), venApk = "vending-new".getBytes(StandardCharsets.UTF_8);

    public static void main(String[] args) throws Exception {
        HttpServer server = HttpServer.create(new InetSocketAddress(InetAddress.getLoopbackAddress(), 0), 0);
        server.createContext("/gms.apk", x -> reply(x, gmsApk));
        server.createContext("/ven.apk", x -> reply(x, venApk));
        server.createContext("/cut.json", x -> reply(x, "{\"packages\":{\"com.google.an".getBytes(StandardCharsets.UTF_8)));
        server.createContext("/index.json", x -> reply(x, index(252432040L, 84022640L, sha(gmsApk), sha(venApk)).getBytes(StandardCharsets.UTF_8)));
        server.start();
        String base = "http://127.0.0.1:" + server.getAddress().getPort() + "/";
        Setup.Source src = new Setup.Source(base + "index.json", base, "test");
        File dir = Files.createTempDirectory("microg-update-test").toFile();
        Setup.Verifier accept = (apk, pkg, code) -> { };
        Setup.Verifier wrong = (apk, pkg, code) -> { throw new IOException("the downloaded " + pkg + " is not signed by its publisher"); };

        // a newer release: both installed older, both listed, the companion first; the file is the checked one
        byte[] index = Setup.microgIndex(src);
        List<Setup.Update> up = Setup.microgUpdates(index, p -> GMS.equals(p) ? 252432036L : 84022636L);
        check("newer: both listed, companion first", up.size() == 2 && up.get(0).pkg().equals(VEN) && up.get(1).pkg().equals(GMS));
        check("newer: version codes", up.get(1).installed() == 252432036L && up.get(1).release().code() == 252432040L);
        File f = Setup.microg(accept, src, GMS, index, dir);
        check("newer: downloaded as listed", Files.readAllBytes(f.toPath()).length == gmsApk.length && java.util.Arrays.equals(Files.readAllBytes(f.toPath()), gmsApk));

        // the same release, a newer one installed, a package not installed
        check("same: nothing", Setup.microgUpdates(index, p -> GMS.equals(p) ? 252432040L : 84022640L).isEmpty());
        check("newer installed: nothing", Setup.microgUpdates(index, p -> 999999999L).isEmpty());
        List<Setup.Update> one = Setup.microgUpdates(index, p -> GMS.equals(p) ? 252432036L : -1);
        check("only what is installed: GmsCore", one.size() == 1 && one.get(0).pkg().equals(GMS));

        // an old release, however well signed
        byte[] past = index(252432035L, 84022640L, sha(gmsApk), sha(venApk)).getBytes(StandardCharsets.UTF_8);
        File old = new File(dir, GMS + ".apk"); old.delete();
        check("older than known: refused, not downloaded", fails(() -> Setup.microg(accept, src, GMS, past, dir), "older than 252432036") && !old.exists());
        check("versions", Setup.older("4.8.3", "4.8.4") && Setup.older("4.7.10", "4.8") && !Setup.older("4.8.4", "4.8.4") && !Setup.older("4.10.0", "4.8.4") && !Setup.older("4.8", "4.8.0"));

        // once a day
        long day = 24 * 3600_000L, now = 1_800_000_000_000L;
        check("the daily look: due the first time, after a day, after the clock was set back", Setup.due(now, 0) && Setup.due(now, now - day) && Setup.due(now, now + 5));
        check("... not earlier", !Setup.due(now, now) && !Setup.due(now, now - day + 1));

        // the highest version code of several listed wins
        String many = index(252432040L, 84022640L, sha(gmsApk), sha(venApk)).replace("\"versionCode\":252432040",
                "\"versionCode\":252432040},{\"apkName\":\"old.apk\",\"hash\":\"" + "0".repeat(64) + "\",\"hashType\":\"sha256\",\"versionName\":\"0.1\",\"versionCode\":1");
        check("highest code wins", Setup.newest(many.getBytes(StandardCharsets.UTF_8), GMS).code() == 252432040L);

        // wrong signature: nothing is kept
        File w = new File(dir, GMS + ".apk"); w.delete();
        check("wrong signature: refused", fails(() -> Setup.microg(wrong, src, GMS, index, dir), "not signed") && !w.exists());

        // a wrong checksum
        String bad = index(252432040L, 84022640L, "f".repeat(64), sha(venApk));
        check("wrong checksum: refused", fails(() -> Setup.microg(accept, src, GMS, bad.getBytes(StandardCharsets.UTF_8), dir), "checksum") && !w.exists());

        // the index incomplete (3 attempts), the repository without the package
        check("incomplete index: refused", fails(() -> Setup.microgIndex(new Setup.Source(base + "cut.json", base, "test")), "incompletely"));
        check("package not listed: refused", fails(() -> Setup.newest("{\"packages\":{}}".getBytes(StandardCharsets.UTF_8), GMS), "no usable version"));

        // the connection ends in the middle of the file
        try (ServerSocket cut = new ServerSocket(0, 1, InetAddress.getLoopbackAddress())) {
            Thread t = new Thread(() -> {
                try (Socket s = cut.accept()) {
                    s.getInputStream().read(new byte[2048]);
                    OutputStream o = s.getOutputStream();
                    o.write("HTTP/1.1 200 OK\r\nContent-Length: 100000\r\nConnection: close\r\n\r\n".getBytes(StandardCharsets.UTF_8));
                    o.write(new byte[1000]);
                } catch (IOException e) {
                    // the client may leave first
                }
            });
            t.start();
            Setup.Source cutSrc = new Setup.Source(base + "index.json", "http://127.0.0.1:" + cut.getLocalPort() + "/", "test");
            check("cut off in the middle: refused, no file", fails(() -> Setup.microg(accept, cutSrc, GMS, index, dir), "ended early") && !w.exists());
            t.join();
        }
        server.stop(0);
        for (File x : dir.listFiles()) x.delete();
        dir.delete();
        System.out.println(failures == 0 ? "all ok" : failures + " failed");
        System.exit(failures == 0 ? 0 : 1);
    }

    interface Action {
        void run() throws IOException;
    }

    static boolean fails(Action a, String text) {
        try {
            a.run();
            return false;
        } catch (IOException e) {
            return String.valueOf(e.getMessage()).contains(text);
        }
    }

    static void check(String what, boolean ok) {
        System.out.println((ok ? "ok   " : "FAIL ") + what);
        if (!ok) failures++;
    }

    static void reply(com.sun.net.httpserver.HttpExchange x, byte[] body) throws IOException {
        x.sendResponseHeaders(200, body.length);
        try (OutputStream o = x.getResponseBody()) {
            o.write(body);
        }
    }

    static String sha(byte[] b) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(b));
        } catch (java.security.NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
    }

    static String index(long gmsCode, long venCode, String gmsHash, String venHash) {
        return "{\"packages\":{\"" + GMS + "\":[{\"apkName\":\"gms.apk\",\"hash\":\"" + gmsHash + "\",\"hashType\":\"sha256\",\"versionName\":\"0.3.12\",\"versionCode\":" + gmsCode + "}],"
                + "\"" + VEN + "\":[{\"apkName\":\"ven.apk\",\"hash\":\"" + venHash + "\",\"hashType\":\"sha256\",\"versionName\":\"0.3.12\",\"versionCode\":" + venCode + "}]}}";
    }
}

package ahl;

/** What Redaction takes out of a line and what it leaves; every value is made up. With files as arguments: the lines of them it changes, before and after. */
public final class RedactionTest {
    static int failed, n;
    static Redaction r() { return new Redaction("/home/mara", "mara", "blaubeere", java.util.List.of()); }
    static void out(String line, String... gone) {
        String t = r().text(line);
        n++;
        for (String g : gone) if (t.contains(g)) { failed++; System.out.println("FAIL stays: " + g + "   in: " + t); }
    }
    static void is(String line, String want) { n++; String t = r().text(line); if (!t.equals(want)) { failed++; System.out.println("FAIL " + line + "\n  is   " + t + "\n  want " + want); } }
    static void same(String line) { is(line, line); }

    public static void main(String[] a) throws Exception {
        if (a.length > 0) { files(a); return; }
        // credentials
        is("Authorization: Bearer abc.DEF-123", "Authorization: <secret>");
        out("> authorization: Basic bWFyYTpnZWhlaW0=", "bWFy");
        out("proxy-authorization=Digest username=\"mara\", response=\"66aa77\"", "66aa77");
        out("Cookie: a=first1; SID=second2; theme=third3", "first1", "second2", "third3");
        out("Set-Cookie: id=geheim1; Path=/; HttpOnly", "geheim1");
        out("{\"access_token\":\"tok-1\",\"expires_in\":3600,\"refresh_token\" : \"tok-2\"}", "tok-1", "tok-2");
        is("{\"access_token\":\"tok-1\",\"expires_in\":3600}", "{\"access_token\":\"<secret>\",\"expires_in\":3600}");
        out("body={\\\"id_token\\\":\\\"tok-3\\\"}", "tok-3");
        out("redirect=https%3A%2F%2Fx.example%3Faccess_token%3Dtok4%26b%3D1", "tok4");
        out("%7B%22password%22%3A%22tok5%22%7D", "tok5");
        out("password: correct horse battery", "correct", "horse", "battery");
        out("refresh_token=tok-6 clientSecret=tok-7 X-Goog-Api-Key: tok-8 mPassword='tok 9'", "tok-6", "tok-7", "tok-8", "tok 9");
        out("https://api.example/v1?key=k1&code=c1&state=s1&sid=i1&page=2", "k1", "c1", "s1", "i1");
        out("login --password hunter2 --verbose", "hunter2");
        out("<string name=\"auth_token\">tok10</string>", "tok10");
        out("https://mara:tok11@example.org/x", "tok11");
        out("got eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.sig12 and ya29.a0Af_tok13", "sig12", "tok13");
        out("sent bearer tok14abc", "tok14abc");
        out("wpa psk=\"tok15\" pin: 1234", "tok15", "1234");
        // addresses
        for (String i : new String[] {"2001:db8::1", "fe80::1ff:fe23:4567:890a", "2001:db8:85a3:0:0:8a2e:370:7334", "::ffff:192.0.2.128", "2a02:1210::"}) {
            n++; if (!Redaction.ipv6(i)) { failed++; System.out.println("FAIL no IPv6: " + i); }
            out("connect to [" + i + "]:443", i); out("addr:" + i + " up", i); out("from " + i + ": timeout", i); out("route " + i + "/64%wlan0", i);
        }
        out("server 192.0.2.17.", "192.0.2.17"); out("host=/192.0.2.17:443", "192.0.2.17");
        out("mail from mara.muster@example.org to x%40example.org", "muster", "x%40");
        out("bt 11:22:33:AA:BB:CC, 11-22-33-aa-bb-cc", "AA:BB", "aa-bb");
        // names, numbers, places, files
        out("SSID: \"Zuhause bei Mara\", BSSID: 11:22:33:44:55:66, hostname=blaubeere7", "Zuhause", "33:44", "blaubeere7");
        out("SSID: Zuhause bei Mara, freq 2412", "Zuhause", "bei Mara");
        out("tel:+442079460123 dial +44 20 7946 0123 smsto:07700900123", "9460", "7946 0", "0770");
        out("Location[fused 55.676098,12.568337 hAcc=5] geo:55.6,12.5 lat=55.67 longitude: 12.56", "55.6", "12.56", "12.5 ");
        out("open /storage/emulated/0/Download/Lohn-2026.pdf /home/mara/Dokumente/Arzt.odt /home/other/x", "Lohn", "Arzt", "mara", "other");
        is("open /storage/emulated/0/Download/Lohn-2026.pdf", "open /storage/emulated/0/Download/<file-1>.pdf");
        out("content://com.android.externalstorage.documents/document/primary%3ADownload%2FLohn.pdf", "Lohn");
        out("/run/user/1000/doc/1a2b3c/Lohn.pdf mara@blaubeere", "Lohn", "mara", "blaubeere");
        // what a report is for
        same("12-27 05:01:02.123  1234  1250 E AndroidRuntime: FATAL EXCEPTION: main");
        same("java.lang.IllegalStateException: Token expired: null");
        same("    at com.example.TokenManager.getToken(TokenManager.java:42)");
        same("#01 pc 000000000006a2c4 /apex/com.android.runtime/lib64/bionic/libc.so (abort+164) (BuildId: 5b1a0c4a0e0a7f0e1d2c3b4a59687706)");
        same("#02 pc 0001 /system/lib64/libbase.so (android::base::SetAborter(std::function<void (char const*)>&&)::$_0::__invoke+80)");
        same("#03 pc 0002 libx.so (ace::add(ab::cd, int))");
        same("ActivityRecord{1a2b u0 com.example/.Main t12} token=Token{3c4d ActivityRecord{1a2b}} mToken=android.os.BinderProxy@3c4d windowToken=null");
        same("audio sessionId=1234, session_id: 77, isAuth=true auth=null, pinned: 3");
        same("Uri content://com.example.provider/item/5 at 05:01:02, ratio 16:9, 0.50000, 0.25000, 1.00000, 0.00000");
        same("Start proc 4321:com.example/u0a77 for top-activity");
        same("/storage/emulated/0/Android/data/com.example/files/log.txt /data/user/0/com.example/cache ~/.var/app/io.github.Jimbambuli.AHL/sandbox");
        same("quota of /storage/emulated/0/Podcasts and /data/media/0/.transforms");
        same("listening on 127.0.0.1 and ::1, any ::, SHA-256 AB:CD:EF:01:23:45:67:89:AB:CD:EF:01");
        same("versionName=1.2.3 target sdk 36, 2026-12-27 05:01, +0100, frame +16ms");
        Redaction one = r(); one.text("a 192.0.2.1 b 192.0.2.2 a 192.0.2.1"); n++;
        if (!one.removed.toString().equals("{ip=3}") || !one.text("192.0.2.2").equals("<ip-2>")) { failed++; System.out.println("FAIL the same address, the same number: " + one.removed); }
        // a computer named like its hardware: its name goes, that of the hardware stays
        Redaction named = new Redaction("/home/mara", "mara", "ryzen", java.util.List.of("AMD Ryzen 9 7900X 12-Core Processor ", "ryzen"));
        String[][] pairs = {
            {"good\tvulkan\tAMD Ryzen 9 7900X 12-Core Processor (RADV RAPHAEL)\tryzen", "good\tvulkan\tAMD Ryzen 9 7900X 12-Core Processor (RADV RAPHAEL)\t<host>"},
            {"Ryzen: login on ryzen, RYZEN.", "<host>: login on <host>, <host>."},
            {"AMD Ryzen 9 of ryzen", "AMD <host> 9 of <host>"},
        };
        for (String[] p : pairs) { n++; if (!named.text(p[0]).equals(p[1])) { failed++; System.out.println("FAIL " + p[0] + " -> " + named.text(p[0])); } }
        System.out.println(failed == 0 ? "ok   " + n + " checks" : "FAIL " + failed + " of " + n + " checks");
        System.exit(failed == 0 ? 0 : 1);
    }

    private static void files(String[] a) throws Exception {
        for (String f : a) {
            Redaction x = new Redaction(System.getenv("HOME"), System.getenv("USER"), System.getenv("HOSTNAME"), java.util.List.of());
            String s = new String(java.nio.file.Files.readAllBytes(java.nio.file.Paths.get(f)), java.nio.charset.StandardCharsets.UTF_8);
            long t = System.nanoTime();
            String[] before = s.split("\n", -1), after = x.text(s).split("\n", -1);
            System.err.println(f + ": " + before.length + " lines, " + (System.nanoTime() - t) / 1000000 + " ms, " + x.removed);
            for (int i = 0; i < before.length && before.length == after.length; i++) if (!before[i].equals(after[i])) System.out.println("- " + before[i] + "\n+ " + after[i]);
        }
    }
}

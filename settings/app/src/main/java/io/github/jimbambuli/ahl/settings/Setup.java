package io.github.jimbambuli.ahl.settings;

import android.content.Context;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.content.pm.Signature;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HexFormat;
import java.util.List;
import java.util.Map;
import java.util.regex.Pattern;

/** «Get apps (Aurora Store)» and «Set up microG»: downloaded from official sources, checked as the GTK starter does, installed like any APK. */
final class Setup {
    static final String AURORA = "com.aurora.store";
    // Aurora OSS' own signing key
    static final String AURORA_SIGNER = "4c626157ad02bda3401a7263555f68a79663fc3e13a4d4369a12570941aa280f";
    static final String AURORA_RELEASES = "https://gitlab.com/api/v4/projects/6922885/releases?per_page=10";
    static final String AURORA_UPLOADS = "https://gitlab.com/-/project/6922885";
    private static final Pattern AURORA_APK = Pattern.compile("\\]\\((/uploads/[0-9a-f]{32}/AuroraStore-([0-9]+(?:\\.[0-9]+)+)\\.apk)\\)");

    static final String GMS = "com.google.android.gms", VENDING = "com.android.vending";
    /** Install order: Companion before GmsCore. No GsfProxy: optional (legacy C2DM only) and its last version (targetSdk 23) cannot be installed on Android 16. */
    static final List<String> MICROG = List.of(VENDING, GMS);
    static final String MICROG_INDEX = "https://microg.org/fdroid/repo/index-v1.json";
    static final String MICROG_APK = "https://microg.org/fdroid/repo/";
    // GmsCore and Companion: signed by the NOGAPPS Project
    static final String MICROG_SIGNER = "9bd06727e62796c0130eb6dab39b73157451582cbd138e86c468acc395d14165";
    static final Map<String, Long> MAX_SIZE = Map.of(GMS, 200L << 20, VENDING, 32L << 20, AURORA, 100L << 20);
    /** Known when this AHL Settings was made: a source that offers an older one is refused, since the index says nothing that could be checked about its age. Raise with a release. */
    static final Map<String, Long> MIN_CODE = Map.of(GMS, 252432036L, VENDING, 84022636L);
    static final String AURORA_MIN = "4.8.4";
    private static final Pattern APK_NAME = Pattern.compile("[A-Za-z0-9._-]+\\.apk");
    private static final int TIMEOUT_MS = 60_000;

    /** How far the download under way is; size: -1 if the server does not tell it. */
    interface Progress {
        void at(long bytes, long size);
    }

    static volatile Progress progress = (bytes, size) -> { };

    private Setup() {
    }

    static File aurora(Context c, File dir) throws IOException {
        String path = null, version = null;
        try {
            JSONArray releases = new JSONArray(new String(get(AURORA_RELEASES, 2 << 20), StandardCharsets.UTF_8));
            for (int i = 0; i < releases.length() && path == null; i++) {
                JSONObject r = releases.getJSONObject(i);
                if (r.optBoolean("upcoming_release")) continue;
                java.util.regex.Matcher m = AURORA_APK.matcher(r.optString("description"));
                while (m.find()) if (m.group(2).equals(r.getString("tag_name"))) { path = m.group(1); version = m.group(2); break; }
            }
        } catch (JSONException e) {
            throw new IOException("GitLab gave no release of Aurora Store");
        }
        if (path == null) throw new IOException("GitLab lists no release of Aurora Store with its APK");
        if (older(version, AURORA_MIN)) throw new IOException("GitLab offers Aurora Store " + version + ", older than " + AURORA_MIN + "; it was not installed");
        File apk = new File(dir, AURORA + ".apk");
        download(AURORA_UPLOADS + path, apk, MAX_SIZE.get(AURORA));
        check(c, apk, AURORA, -1, version, AURORA_SIGNER);
        return apk;
    }

    /** Where microG comes from and whose signature it must carry. */
    record Source(String index, String apkBase, String signer) {
    }

    static final Source MICROG_SOURCE = new Source(MICROG_INDEX, MICROG_APK, MICROG_SIGNER);

    /** Checks a downloaded file: that it is the package and version expected and signed by its publisher. */
    interface Verifier {
        void verify(File apk, String pkg, long code) throws IOException;
    }

    /** A release the repository lists. */
    record Release(String apk, String hash, long code, String version) {
    }

    /** A newer release of an installed microG package. */
    record Update(String pkg, long installed, Release release) {
    }

    static Verifier verifier(Context c, String signer) {
        return (apk, pkg, code) -> check(c, apk, pkg, code, null, signer);
    }

    static Release newest(byte[] index, String pkg) throws IOException {
        try {
            JSONArray versions = new JSONObject(new String(index, StandardCharsets.UTF_8)).getJSONObject("packages")
                    .getJSONArray(pkg);
            JSONObject best = null;
            for (int i = 0; i < versions.length(); i++) {
                JSONObject v = versions.getJSONObject(i);
                if (best == null || v.getLong("versionCode") > best.getLong("versionCode")) best = v;
            }
            if (best == null) throw new JSONException("empty");
            Release r = new Release(best.getString("apkName"), best.getString("hash"), best.getLong("versionCode"),
                    best.optString("versionName"));
            if (!"sha256".equals(best.optString("hashType")) || !APK_NAME.matcher(r.apk()).matches()
                    || !r.hash().matches("[0-9a-f]{64}")) {
                throw new JSONException("unusable");
            }
            return r;
        } catch (JSONException e) {
            throw new IOException("the microG repository lists no usable version of " + pkg);
        }
    }

    /** The installed microG packages for which the repository lists a higher version code; installed gives the code of a package, -1 if it is not there. */
    static List<Update> microgUpdates(byte[] index, java.util.function.ToLongFunction<String> installed) throws IOException {
        List<Update> updates = new java.util.ArrayList<>();
        for (String pkg : MICROG) {
            long have = installed.applyAsLong(pkg);
            if (have < 0) continue;
            Release r = newest(index, pkg);
            if (r.code() > have) updates.add(new Update(pkg, have, r));
        }
        return updates;
    }

    /** Version numbers of the form 4.8.4. */
    static boolean older(String version, String than) {
        String[] a = version.split("\\."), b = than.split("\\.");
        for (int i = 0; i < Math.max(a.length, b.length); i++) {
            int c = Long.compare(i < a.length ? Long.parseLong(a[i]) : 0, i < b.length ? Long.parseLong(b[i]) : 0);
            if (c != 0) return c < 0;
        }
        return false;
    }

    /** The daily look for updates is due; last: when it was made, by a clock that may have been set back since. */
    static boolean due(long now, long last) {
        return now - last >= 24 * 3600_000L || now < last;
    }

    static File microg(Verifier verify, Source source, String pkg, byte[] index, File dir) throws IOException {
        Release r = newest(index, pkg);
        if (r.code() < MIN_CODE.get(pkg)) throw new IOException("the microG repository offers " + pkg + " " + r.code() + ", older than " + MIN_CODE.get(pkg) + "; it was not installed");
        File apk = new File(dir, pkg + ".apk");
        String digest = download(source.apkBase() + r.apk(), apk, MAX_SIZE.get(pkg));
        if (!digest.equals(r.hash())) {
            apk.delete();
            throw new IOException("the downloaded " + pkg + " does not match its checksum; it was not installed");
        }
        try {
            verify.verify(apk, pkg, r.code());
        } catch (IOException e) {
            apk.delete();
            throw e;
        }
        return apk;
    }

    static byte[] microgIndex(Source source) throws IOException {
        IOException last = null;
        for (int attempt = 0; attempt < 3; attempt++) {
            try {
                byte[] index = get(source.index(), 8 << 20);
                new JSONObject(new String(index, StandardCharsets.UTF_8));
                return index;
            } catch (IOException | JSONException e) {
                last = new IOException("the microG repository index was downloaded incompletely: " + e.getMessage(), e);
            }
        }
        throw last;
    }

    private static void check(Context c, File apk, String pkg, long code, String name, String signer) throws IOException {
        PackageInfo p = c.getPackageManager().getPackageArchiveInfo(apk.getPath(),
                PackageManager.PackageInfoFlags.of(PackageManager.GET_SIGNING_CERTIFICATES));
        if (p == null || !pkg.equals(p.packageName) || (code >= 0 ? p.getLongVersionCode() != code : !name.equals(p.versionName))) {
            throw new IOException("the downloaded file is not " + pkg + " " + (code >= 0 ? code : name));
        }
        Signature[] signers = p.signingInfo == null || p.signingInfo.hasMultipleSigners() ? null
                : p.signingInfo.getApkContentsSigners();
        String found = signers != null && signers.length == 1 ? sha256(signers[0].toByteArray()) : "none";
        if (!found.equals(signer)) {
            throw new IOException("the downloaded " + pkg + " is not signed by its publisher (certificate " + found
                    + "); it was not installed");
        }
    }

    private static HttpURLConnection open(String url) throws IOException {
        HttpURLConnection h = (HttpURLConnection) new URL(url).openConnection();
        h.setConnectTimeout(TIMEOUT_MS);
        h.setReadTimeout(TIMEOUT_MS);
        h.setRequestProperty("User-Agent", "ahl");
        if (h.getResponseCode() != 200) throw new IOException(url + ": HTTP " + h.getResponseCode());
        return h;
    }

    private static byte[] get(String url, long limit) throws IOException {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        copy(open(url), out, limit, null);
        return out.toByteArray();
    }

    private static String download(String url, File dest, long limit) throws IOException {
        MessageDigest md = sha256();
        try (OutputStream out = new FileOutputStream(dest)) {
            copy(open(url), out, limit, md);
        } catch (IOException e) {
            dest.delete();
            throw e;
        }
        return HexFormat.of().formatHex(md.digest());
    }

    private static void copy(HttpURLConnection h, OutputStream out, long limit, MessageDigest md) throws IOException {
        long total = 0, expected = h.getContentLengthLong();
        try (InputStream in = h.getInputStream()) {
            byte[] buf = new byte[1 << 16];
            for (int n; (n = in.read(buf)) > 0; ) {
                total += n;
                if (total > limit) throw new IOException("the download is larger than expected: " + h.getURL());
                if (md != null) md.update(buf, 0, n);
                out.write(buf, 0, n);
                if (md != null) progress.at(total, expected);
            }
        } finally {
            h.disconnect();
        }
        if (expected >= 0 && total < expected) {
            throw new IOException("the download ended early (" + total + " of " + expected + " bytes)");
        }
    }

    private static MessageDigest sha256() {
        try {
            return MessageDigest.getInstance("SHA-256");
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
    }

    private static String sha256(byte[] b) {
        return HexFormat.of().formatHex(sha256().digest(b));
    }
}

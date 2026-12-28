package io.github.jimbambuli.ahl.files;

import android.app.Activity;
import android.content.ContentResolver;
import android.content.ContentUris;
import android.content.ContentValues;
import android.content.Intent;
import android.database.Cursor;
import android.net.Uri;
import android.os.Bundle;
import android.os.ParcelFileDescriptor;
import android.provider.MediaStore;
import io.github.jimbambuli.ahl.rofd.RoFd;
import java.io.File;
import java.io.OutputStream;

/**
 * Files test app (tests/smoke/files.sh): io.github.jimbambuli.ahl.files and io.github.jimbambuli.ahl.files2 (same dex, another uid). Commands in the extra
 * "url", comma separated: own (MediaStore: an own picture and download, pending -> written -> published, read back,
 * renamed, one deleted), probe:URI (another app's item: visible? readable? deletable? its file path?), seek:NAME:S and
 * gone:NAME:S (a file of the desktop's folders in MediaStore, seek), pickat:DOCUMENT_ID:MIME (the file picker opened at a folder
 * of the shared storage; the shell taps the item, a line "pickat ... read N bytes"), fuseown (its files for part fuse),
 * st:OP:PATH[:ARG] (the kernel's calls, St), pa:, nd: and ex:OP:PATH (by path: Java, the NDK, a program, Pa), proxy, proxy:N and proxyatonce:N (openProxyFileDescriptor, Px), crgps:NAME (a picture of MediaStore "r": its GPS), then "next:PKG"
 * starts PKG with what follows. Every result is a line "FILES ..." in the app's log.
 */
public class Main extends Activity {
    static void log(String s) { System.err.println("FILES " + s); }
    /** a 1x1 PNG, as an app makes one (Bitmap.compress) */
    static final byte[] PNG;
    static {
        java.io.ByteArrayOutputStream o = new java.io.ByteArrayOutputStream();
        android.graphics.Bitmap.createBitmap(1, 1, android.graphics.Bitmap.Config.ARGB_8888).compress(android.graphics.Bitmap.CompressFormat.PNG, 100, o);
        PNG = o.toByteArray();
    }

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        String cmd = getIntent().getStringExtra("url");
        log(getPackageName() + " cmd " + cmd);
        if (cmd == null) return;
        new Thread(() -> run(cmd), "files").start();
    }

    void run(String cmd) {
        String[] cs = cmd.split(",");
        for (int i = 0; i < cs.length; i++) {
            String c = cs[i];
            try {
                if (c.equals("own")) own();
                else if (c.startsWith("probe:")) probe(Uri.parse(c.substring(6)));
                else if (c.equals("ro")) readOnly();
                else if (c.equals("fuseown")) fuseOwn();
                else if (c.startsWith("st:")) log(St.run(this, c.substring(3)));
                else if (c.startsWith("pa:") || c.startsWith("nd:") || c.startsWith("ex:")) log(Pa.run(c));
                else if (c.equals("proxy")) log(Px.run(this));
                else if (c.startsWith("proxy:")) log(Px.many(this, Integer.parseInt(c.substring(6)), false));
                else if (c.startsWith("proxyatonce:")) log(Px.many(this, Integer.parseInt(c.substring(12)), true));
                else if (c.startsWith("crgps:")) crGps(c.substring(6));
                else if (c.startsWith("crmany:")) { String[] a = c.split(":"); crMany(Integer.parseInt(a[1]), a[2]); }
                else if (c.startsWith("loop:")) for (java.io.File d = new java.io.File(c.substring(5)); ; Thread.sleep(5)) { String[] l = d.list(); if (l != null && l.length > 0) new java.io.File(d, l[0]).lastModified(); }
                else if (c.equals("keep")) keep();
                else if (c.equals("busy")) busy();
                else if (c.startsWith("take:")) { String[] a = c.split(":"); log(Give.take(this, a[1], a[2])); }
                else if (c.startsWith("big:")) { String[] a = c.split(":"); try (java.io.RandomAccessFile f = new java.io.RandomAccessFile(a[1], "rw")) { f.write(line(1).getBytes()); f.seek(Long.parseLong(a[2]) - 4); f.write("last".getBytes()); } log("big " + a[1] + " " + new File(a[1]).length()); }
                else if (c.equals("kept")) kept();
                else if (c.startsWith("msaudio:")) msAudio(c.substring(8));
                else if (c.equals("ext")) ext();
                else if (c.equals("space")) space();
                else if (c.equals("pick")) choose(new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("text/plain"), 1);
                else if (c.startsWith("pick:")) choose(new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("text/plain")   // pick:DOCUMENT_ID: at that folder
                        .putExtra(android.provider.DocumentsContract.EXTRA_INITIAL_URI, android.provider.DocumentsContract.buildDocumentUri("com.android.externalstorage.documents", c.substring(5))), 1);
                else if (c.startsWith("pickat:")) {   // pickat:DOCUMENT_ID:MIME: the picker opens at that folder of the shared storage
                    int k = c.lastIndexOf(':');
                    pickedAt = c.substring(7, k);
                    choose(new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType(c.substring(k + 1))
                            .putExtra(android.provider.DocumentsContract.EXTRA_INITIAL_URI, android.provider.DocumentsContract.buildDocumentUri("com.android.externalstorage.documents", c.substring(7, k))), 5);
                }
                else if (c.equals("media")) choose(new Intent(Intent.ACTION_PICK, MediaStore.Images.Media.EXTERNAL_CONTENT_URI), 6);   // the picker of pictures (Gallery2)
                else if (c.equals("video")) choose(new Intent(Intent.ACTION_PICK, MediaStore.Video.Media.EXTERNAL_CONTENT_URI), 7);
                else if (c.equals("audio")) choose(new Intent(Intent.ACTION_PICK, MediaStore.Audio.Media.EXTERNAL_CONTENT_URI), 8);   // AhlDesktopFiles' AudioPicker
                else if (c.equals("create")) choose(new Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("text/plain").putExtra(Intent.EXTRA_TITLE, "created.txt"), 2);
                else if (c.equals("tree")) choose(new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), 3);
                else if (c.equals("get")) choose(new Intent(Intent.ACTION_GET_CONTENT).addCategory(Intent.CATEGORY_OPENABLE).setType("text/plain"), 4);
                else if (c.startsWith("openprobe:")) openProbe(Uri.parse(c.substring(10)));
                else if (c.equals("reopen")) reopen();
                else if (c.startsWith("dl:")) download(Uri.parse(c.substring(3)));
                else if (c.startsWith("dlprobe:")) dlProbe(Uri.parse(c.substring(8)));
                else if (c.startsWith("seek:")) seek(c.substring(5), true);
                else if (c.startsWith("gone:")) seek(c.substring(5), false);
                else if (c.startsWith("next:")) {
                    String rest = String.join(",", java.util.Arrays.copyOfRange(cs, i + 1, cs.length)).replace("@URI", String.valueOf(lastImage)).replace("@DL", String.valueOf(lastDownload)).replace("@PICK", String.valueOf(lastPicked));
                    startActivity(new Intent().setClassName(c.substring(5), Main.class.getName()).putExtra("url", rest).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
                    log("next " + c.substring(5));
                    break;
                } else log("unknown " + c);
            } catch (Throwable e) { log(c + " error " + e); }
        }
        log("done " + getPackageName());
    }

    /** Free space as an app store asks before a download: the volume of a directory in its cache, its allocatable bytes;
     *  StatFs of the data dir for comparison; the volume of its directory in the shared storage. */
    void space() throws Exception {
        android.os.storage.StorageManager sm = getSystemService(android.os.storage.StorageManager.class);
        java.io.File d = new java.io.File(getCacheDir(), "Downloads"); d.mkdirs();
        java.util.UUID u = sm.getUuidForPath(d);
        log("space uuid " + u + " allocatable " + sm.getAllocatableBytes(u) + " statfs " + new android.os.StatFs(getDataDir().getPath()).getAvailableBytes()
            + " ext " + sm.getUuidForPath(getExternalFilesDir(null)));
    }

    static Uri lastImage, lastDownload;
    static Uri lastPicked;
    java.util.concurrent.CountDownLatch chosen;
    /** A file picker of the Storage Access Framework; the next command after its answer (onActivityResult). */
    void choose(Intent i, int req) throws InterruptedException {
        chosen = new java.util.concurrent.CountDownLatch(1);
        runOnUiThread(() -> startActivityForResult(i, req));
        if (!chosen.await(180, java.util.concurrent.TimeUnit.SECONDS)) log(NAMES[req] + " no answer");
    }
    static final String[] NAMES = {"", "pick", "create", "tree", "get", "pickat", "media", "video", "audio"};
    private String pickedAt;
    /** Another app's document (content Uri of a file picker) without a grant: refused. */
    void openProbe(Uri u) {
        try (java.io.InputStream in = getContentResolver().openInputStream(u)) { log("openprobe read " + new String(in.readAllBytes()).trim()); }
        catch (Exception e) { log("openprobe refused " + e.getClass().getSimpleName()); }
    }

    /** An own picture (DCIM/AhlFiles) and an own download, as an app on Android 10+ saves them (IS_PENDING). */
    void own() throws Exception {
        ContentResolver r = getContentResolver();
        ContentValues v = new ContentValues();
        v.put(MediaStore.MediaColumns.DISPLAY_NAME, getPackageName() + ".png");
        v.put(MediaStore.MediaColumns.MIME_TYPE, "image/png");
        v.put(MediaStore.MediaColumns.RELATIVE_PATH, "DCIM/AhlFiles");
        v.put(MediaStore.MediaColumns.IS_PENDING, 1);
        Uri u = r.insert(MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), v);
        log("own image insert " + u);
        try (OutputStream o = r.openOutputStream(u)) { o.write(PNG); }
        v.clear(); v.put(MediaStore.MediaColumns.IS_PENDING, 0);
        log("own image publish " + r.update(u, v, null, null));
        lastImage = u;
        try (Cursor c = r.query(u, new String[] {MediaStore.MediaColumns.DISPLAY_NAME, MediaStore.MediaColumns.SIZE, MediaStore.MediaColumns.RELATIVE_PATH,
                MediaStore.MediaColumns.OWNER_PACKAGE_NAME, MediaStore.Images.ImageColumns.WIDTH}, null, null)) {
            if (c != null && c.moveToFirst()) log("own image row " + c.getString(0) + " " + c.getLong(1) + " " + c.getString(2) + " owner " + c.getString(3) + " width " + c.getInt(4));
            else log("own image row none");
        }
        ContentValues d = new ContentValues();
        d.put(MediaStore.MediaColumns.DISPLAY_NAME, getPackageName() + ".txt");
        d.put(MediaStore.MediaColumns.MIME_TYPE, "text/plain");
        Uri du = r.insert(MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), d);
        try (OutputStream o = r.openOutputStream(du)) { o.write("hello\n".getBytes()); }
        // Closing the file starts MediaProvider's scan of its path in the background. A rename that overtakes it leaves the
        // scan looking at a path that is gone: it deletes the row, which the rename has just moved. Wait for the scan's result.
        awaitSize(du, 6);
        log("own download " + du + " path " + path(du));
        d.clear(); d.put(MediaStore.MediaColumns.DISPLAY_NAME, getPackageName() + "-2.txt");
        log("own download rename " + r.update(du, d, null, null) + " path " + path(du));
        Uri tmp = r.insert(MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), v(getPackageName() + "-tmp.png"));
        try (OutputStream o = r.openOutputStream(tmp)) { o.write(PNG); }
        String tp = path(tmp);
        log("own delete " + r.delete(tmp, null, null) + " file gone " + !new File(tp).exists());
        log("own images visible " + count(MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)));
    }
    /** Part fuse's files, as an app saves them through MediaStore: DCIM/AhlFuse/a.png, gps.jpg (EXIF with GPS), del.png,
     *  Download/AhlFuse/a.txt and big.bin (65 MiB); a line with each one's size and hash */
    void fuseOwn() throws Exception {
        ContentResolver r = getContentResolver();
        Uri imgs = MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY);
        File j = new File(getCacheDir(), "gps.jpg");
        try (java.io.FileOutputStream o = new java.io.FileOutputStream(j)) {
            android.graphics.Bitmap.createBitmap(64, 64, android.graphics.Bitmap.Config.ARGB_8888).compress(android.graphics.Bitmap.CompressFormat.JPEG, 90, o);
        }
        android.media.ExifInterface e = new android.media.ExifInterface(j.getPath());
        e.setAttribute(android.media.ExifInterface.TAG_GPS_LATITUDE, "55/1,40/1,3396/100"); e.setAttribute(android.media.ExifInterface.TAG_GPS_LATITUDE_REF, "N");
        e.setAttribute(android.media.ExifInterface.TAG_GPS_LONGITUDE, "12/1,34/1,606/100"); e.setAttribute(android.media.ExifInterface.TAG_GPS_LONGITUDE_REF, "E");
        e.saveAttributes();
        byte[] jpg = java.nio.file.Files.readAllBytes(j.toPath());
        for (String[] f : new String[][] {{"a.png", "image/png", "DCIM/AhlFuse"}, {"gps.jpg", "image/jpeg", "DCIM/AhlFuse"}, {"del.png", "image/png", "DCIM/AhlFuse"},
                {"a.txt", "text/plain", "Download/AhlFuse"}, {"big.bin", "application/octet-stream", "Download/AhlFuse"}}) {
            byte[] b = f[0].endsWith(".jpg") ? jpg : f[0].endsWith(".png") ? PNG : f[0].endsWith(".bin") ? new byte[65 << 20] : "AHL fuse\n".getBytes();
            ContentValues v = new ContentValues();
            v.put(MediaStore.MediaColumns.DISPLAY_NAME, f[0]); v.put(MediaStore.MediaColumns.MIME_TYPE, f[1]); v.put(MediaStore.MediaColumns.RELATIVE_PATH, f[2]);
            Uri u = r.insert(f[1].startsWith("image") ? imgs : MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), v);
            try (OutputStream o = r.openOutputStream(u)) { o.write(b); }
            awaitSize(u, b.length);
            log("fuseown " + f[2] + "/" + f[0] + " " + u + " size " + b.length + " sha " + sha(b) + (f[0].endsWith(".jpg") ? " gps " + gps(j) : ""));
        }
    }

    /** an audio file inserted into MediaStore in RELATIVE_PATH (a default folder missing: MediaProvider touches the volume's root) */
    void msAudio(String rel) {
        ContentValues v = new ContentValues();
        v.put(MediaStore.MediaColumns.DISPLAY_NAME, "t.mp3"); v.put(MediaStore.MediaColumns.MIME_TYPE, "audio/mpeg"); v.put(MediaStore.MediaColumns.RELATIVE_PATH, rel);
        try { log("msaudio " + rel + " " + getContentResolver().insert(MediaStore.Audio.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), v)); }
        catch (Exception e) { log("msaudio " + rel + " error " + e); }
    }

    /** a picture of MediaStore by name, opened "r" as an app reads it (ContentResolver): its hash and GPS */
    void crGps(String name) {
        Uri imgs = MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY);
        try (Cursor c = getContentResolver().query(imgs, new String[] {MediaStore.MediaColumns._ID}, MediaStore.MediaColumns.DISPLAY_NAME + "=?", new String[] {name}, null)) {
            if (c == null || !c.moveToFirst()) { log("crgps " + name + " none"); return; }
            try (ParcelFileDescriptor p = getContentResolver().openFileDescriptor(ContentUris.withAppendedId(imgs, c.getLong(0)), "r")) {
                log("crgps " + name + " " + sizeSha(p) + " gps " + gps(p));
            }
        } catch (Exception e) { log("crgps " + name + " error " + e); }
    }
    static String line(int i) { return String.format("%08d kept\n", i); }
    /** writes into the shared storage until its process ends: line after line into one file, every 20th time a file through MediaStore. How much of it was
     *  answered it notes in its own data; kept() reads both back */
    /** four threads call the shared storage without a pause; how many calls so far, twice a second */
    void busy() throws Exception {
        final File f = new File("/storage/emulated/0/Download/busy-" + getPackageName() + ".txt");
        try (OutputStream o = new java.io.FileOutputStream(f)) { o.write(PNG); }
        final java.util.concurrent.atomic.AtomicLong n = new java.util.concurrent.atomic.AtomicLong(), bad = new java.util.concurrent.atomic.AtomicLong();
        for (int i = 0; i < 4; i++) new Thread(() -> {
            for (;;) try (java.io.FileInputStream r = new java.io.FileInputStream(f)) { if (r.read() != (PNG[0] & 0xff)) bad.incrementAndGet(); n.incrementAndGet(); }
                catch (java.io.IOException e) { bad.incrementAndGet(); }
        }, "busy").start();
        for (;; Thread.sleep(500)) log("busy " + n + " bad " + bad);
    }
    void keep() throws Exception {
        java.io.RandomAccessFile n = new java.io.RandomAccessFile(new File(getFilesDir(), "kept"), "rw");
        try (OutputStream o = new java.io.FileOutputStream("/storage/emulated/0/Download/kept.txt")) {
            for (int i = 0; ; i++, Thread.sleep(1)) {
                o.write(line(i).getBytes()); n.seek(0); n.writeInt(i + 1);
                if (i % 20 != 0) continue;
                ContentValues v = new ContentValues(); v.put(MediaStore.MediaColumns.DISPLAY_NAME, "kept-" + i / 20 + ".txt");
                Uri u = getContentResolver().insert(MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), v);
                try (OutputStream w = getContentResolver().openOutputStream(u)) { w.write(line(i / 20).getBytes()); }
                n.seek(4); n.writeInt(i / 20 + 1);
            }
        }
    }
    void kept() throws Exception {
        int lines, rows, l = 0, r = 0;
        try (java.io.RandomAccessFile n = new java.io.RandomAccessFile(new File(getFilesDir(), "kept"), "r")) { lines = n.readInt(); rows = n.readInt(); }
        try (java.io.BufferedReader b = new java.io.BufferedReader(new java.io.FileReader("/storage/emulated/0/Download/kept.txt"))) { for (String x; (x = b.readLine()) != null && line(l).startsWith(x) && x.length() == 13; ) l++; }
        Uri d = MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY);
        for (int i = 0; i < rows; i++) try (Cursor c = getContentResolver().query(d, new String[] {MediaStore.MediaColumns._ID}, MediaStore.MediaColumns.DISPLAY_NAME + "=?", new String[] {"kept-" + i + ".txt"}, null)) {
            if (c.moveToFirst()) try (java.util.Scanner w = new java.util.Scanner(getContentResolver().openInputStream(ContentUris.withAppendedId(d, c.getLong(0))))) { if (w.hasNextLine() && line(i).startsWith(w.nextLine())) r++; }
        }
        log("kept lines answered " + lines + " there " + l + " files answered " + rows + " there " + r + (lines > 0 && rows > 0 && l >= lines && r == rows ? " ALL" : " LOST"));
    }

    /** N openings of a picture through ContentResolver at once, beside each an opening and a listing by path: each one of MediaProvider's opens
     *  of its own mount waits for its daemon, which the others keep busy */
    void crMany(int n, String name) throws Exception {
        Uri imgs = MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), u;
        try (Cursor c = getContentResolver().query(imgs, new String[] {MediaStore.MediaColumns._ID}, MediaStore.MediaColumns.DISPLAY_NAME + "=?", new String[] {name}, null)) {
            if (!c.moveToFirst()) { log("crmany " + n + " " + name + " none"); return; }
            u = ContentUris.withAppendedId(imgs, c.getLong(0));
        }
        java.util.concurrent.atomic.AtomicInteger ok = new java.util.concurrent.atomic.AtomicInteger(), red = new java.util.concurrent.atomic.AtomicInteger(), paths = new java.util.concurrent.atomic.AtomicInteger();
        java.util.concurrent.CountDownLatch go = new java.util.concurrent.CountDownLatch(1), end = new java.util.concurrent.CountDownLatch(2 * n);
        java.io.File dir = new java.io.File("/storage/emulated/0/DCIM/AhlFuse");
        for (int i = 0; i < n; i++) {
            new Thread(() -> {
                try { go.await(); try (ParcelFileDescriptor p = getContentResolver().openFileDescriptor(u, "r")) { ok.incrementAndGet(); if (gps(p).matches("none|0.000,0.000")) red.incrementAndGet(); } }
                catch (Exception e) { log("crmany error " + e); } finally { end.countDown(); }
            }).start();
            new Thread(() -> {
                try { go.await(); if (dir.list().length > 0) try (ParcelFileDescriptor p = ParcelFileDescriptor.open(new java.io.File(dir, name), ParcelFileDescriptor.MODE_READ_ONLY)) { paths.incrementAndGet(); } }
                catch (Exception e) { log("crmany error " + e); } finally { end.countDown(); }
            }).start();
        }
        long t = System.nanoTime(); go.countDown();
        boolean all = end.await(120, java.util.concurrent.TimeUnit.SECONDS);
        log("crmany " + n + " " + name + " ok " + ok + " redacted " + red + " paths " + paths + (all ? "" : " NOT ALL") + " ms " + (System.nanoTime() - t) / 1000000);
    }

    /** "size N sha S" of the descriptor's content, read in pieces */
    static String sizeSha(ParcelFileDescriptor p) throws Exception {
        java.security.MessageDigest d = java.security.MessageDigest.getInstance("SHA-256");
        byte[] b = new byte[1 << 20];
        long at = 0;
        for (int n; (n = android.system.Os.pread(p.getFileDescriptor(), b, 0, b.length, at)) > 0; at += n) d.update(b, 0, n);
        StringBuilder s = new StringBuilder();
        for (byte x : d.digest()) s.append(String.format("%02x", x));
        return "size " + at + " sha " + s.substring(0, 16);
    }

    static String sha(byte[] b) throws Exception {
        StringBuilder s = new StringBuilder();
        for (byte x : java.security.MessageDigest.getInstance("SHA-256").digest(b)) s.append(String.format("%02x", x));
        return s.substring(0, 16);
    }

    static String gps(ParcelFileDescriptor p) {
        try { return gps(new android.media.ExifInterface(p.getFileDescriptor())); } catch (Exception e) { return "error " + e.getClass().getSimpleName(); }
    }
    static String gps(File f) throws java.io.IOException { return gps(new android.media.ExifInterface(f.getPath())); }
    static String gps(android.media.ExifInterface e) {
        float[] ll = new float[2];
        return !e.getLatLong(ll) ? "none" : String.format(java.util.Locale.ROOT, "%.3f,%.3f", ll[0], ll[1]);
    }

    static ContentValues v(String name) {
        ContentValues v = new ContentValues();
        v.put(MediaStore.MediaColumns.DISPLAY_NAME, name); v.put(MediaStore.MediaColumns.MIME_TYPE, "image/png");
        v.put(MediaStore.MediaColumns.RELATIVE_PATH, "DCIM/AhlFiles");
        return v;
    }
    /** Waits until MediaProvider's scan has put the size of the written file into the row of u (at most 10 s). */
    void awaitSize(Uri u, long size) throws InterruptedException {
        for (int i = 0; i < 200; i++) {
            try (Cursor c = getContentResolver().query(u, new String[] {MediaStore.MediaColumns.SIZE}, null, null)) {
                if (c != null && c.moveToFirst() && c.getLong(0) == size) return;
            }
            Thread.sleep(50);
        }
        log("scan did not finish " + u);
    }

    String path(Uri u) {
        try (Cursor c = getContentResolver().query(u, new String[] {MediaStore.MediaColumns.DATA}, null, null)) {
            return c != null && c.moveToFirst() ? c.getString(0) : null;
        }
    }
    int count(Uri u) {
        try (Cursor c = getContentResolver().query(u, new String[] {MediaStore.MediaColumns._ID}, null, null)) { return c == null ? -1 : c.getCount(); }
    }

    /** The file picker's answer: a picked document is read, changed and saved, its access kept over a restart
     *  (takePersistableUriPermission); a created one written; of a tree the children listed and a file made in it;
     *  GET_CONTENT read (no persistable access). Then the next command (choose). */
    @Override protected void onActivityResult(int req, int res, Intent data) {
        Uri u = data == null ? null : data.getData();
        String n = req < NAMES.length ? NAMES[req] : "?";
        if (u == null) { log(n + " nothing " + res); if (chosen != null) chosen.countDown(); return; }
        new Thread(() -> {
            try {
                ContentResolver r = getContentResolver();
                if (req != 4 && req < 6) r.takePersistableUriPermission(u, Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
                if (req == 1) {
                    String old;
                    try (java.io.InputStream in = r.openInputStream(u)) { old = new String(in.readAllBytes()); }
                    StringBuilder ro = new StringBuilder();   // ExternalStorageProvider's "r" stays read only (RoFd)
                    try (ParcelFileDescriptor p = RoFd.timed(ro, "saf", () -> r.openFileDescriptor(u, "r"), 5)) { RoFd.check(ro, "saf", p); }
                    for (String l : ro.toString().split("\n")) if (!l.isEmpty()) log(l);
                    try (OutputStream o = r.openOutputStream(u, "wt")) { o.write((old + "+edited\n").getBytes()); }
                    getSharedPreferences("files", MODE_PRIVATE).edit().putString("picked", u.toString()).commit();
                    lastPicked = u;
                    log("pick " + u + " read " + old.trim() + " saved persisted " + r.getPersistedUriPermissions().size());
                } else if (req == 5) {
                    try (java.io.InputStream in = r.openInputStream(u)) { log("pickat " + pickedAt + " " + u + " read " + in.readAllBytes().length + " bytes"); }
                } else if (req == 6) {   // a pick: its Uri with a read grant, nothing to keep
                    try (java.io.InputStream in = r.openInputStream(u)) {
                        android.graphics.Bitmap p = android.graphics.BitmapFactory.decodeStream(in);
                        log("media " + u + " image " + p.getWidth() + "x" + p.getHeight());
                    }
                } else if (req == 7 || req == 8) {   // a video's or a sound's row and content with the pick's grant alone, no writing
                    String row = "none", write;
                    try (Cursor c = r.query(u, new String[] {MediaStore.MediaColumns.TITLE, MediaStore.MediaColumns.DURATION, MediaStore.MediaColumns.MIME_TYPE}, null, null, null)) {
                        if (c != null && c.moveToFirst()) row = c.getString(0) + " " + c.getLong(1) + " ms " + c.getString(2);
                    }
                    try (ParcelFileDescriptor p = r.openFileDescriptor(u, "w")) { write = "ok"; }
                    catch (Exception e) { write = "refused"; }
                    try (java.io.InputStream in = r.openInputStream(u)) {
                        log(n + " " + u + " title " + row + " read " + in.readAllBytes().length + " write " + write + " permission "
                                + (checkSelfPermission(req == 7 ? "android.permission.READ_MEDIA_VIDEO" : "android.permission.READ_MEDIA_AUDIO") == 0));
                    }
                } else if (req == 2) {
                    try (OutputStream o = r.openOutputStream(u)) { o.write("created\n".getBytes()); }
                    log("create " + u + " written");
                } else if (req == 3) {
                    String doc = android.provider.DocumentsContract.getTreeDocumentId(u);
                    java.util.List<String> names = new java.util.ArrayList<>();
                    try (Cursor c = r.query(android.provider.DocumentsContract.buildChildDocumentsUriUsingTree(u, doc),
                            new String[] {android.provider.DocumentsContract.Document.COLUMN_DISPLAY_NAME}, null, null, null)) {
                        while (c != null && c.moveToNext()) names.add(c.getString(0));
                    }
                    java.util.Collections.sort(names);
                    Uri made = android.provider.DocumentsContract.createDocument(r, android.provider.DocumentsContract.buildDocumentUriUsingTree(u, doc), "text/plain", "tree.txt");
                    try (OutputStream o = r.openOutputStream(made)) { o.write("tree\n".getBytes()); }
                    log("tree " + u + " children " + names + " made " + made);
                } else {
                    try (java.io.InputStream in = r.openInputStream(u)) { log("get " + u + " read " + new String(in.readAllBytes()).trim()); }
                }
            } catch (Exception e) { log(n + " error " + e); }
            finally { if (chosen != null) chosen.countDown(); }
        }).start();
    }
    /** After a restart of the broker: the picked document again, with the kept access only. */
    void reopen() throws Exception {
        Uri u = Uri.parse(getSharedPreferences("files", MODE_PRIVATE).getString("picked", ""));
        boolean kept = false;
        for (android.content.UriPermission p : getContentResolver().getPersistedUriPermissions()) kept |= p.getUri().equals(u) && p.isReadPermission() && p.isWritePermission();
        String s;
        try (java.io.InputStream in = getContentResolver().openInputStream(u)) { s = new String(in.readAllBytes()).replace("\n", "|"); }
        log("reopen kept " + kept + " read " + s);
    }
    /** DownloadManager: SRC into the public Download folder with a notification when done; waits for
     *  ACTION_DOWNLOAD_COMPLETE, then the row (content://downloads/my_downloads) and the file as the app gets them. */
    void download(Uri src) throws Exception {
        android.app.DownloadManager dm = getSystemService(android.app.DownloadManager.class);
        java.util.concurrent.CountDownLatch done = new java.util.concurrent.CountDownLatch(1);
        long[] got = {-1};
        registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, Intent i) { got[0] = i.getLongExtra(android.app.DownloadManager.EXTRA_DOWNLOAD_ID, -1); done.countDown(); }
        }, new android.content.IntentFilter(android.app.DownloadManager.ACTION_DOWNLOAD_COMPLETE), RECEIVER_EXPORTED);
        long id = dm.enqueue(new android.app.DownloadManager.Request(src).setTitle("ahl-dl.txt")
                .setDestinationInExternalPublicDir(android.os.Environment.DIRECTORY_DOWNLOADS, "ahl-dl.txt")
                .setNotificationVisibility(android.app.DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED));
        log("dl enqueue " + id);
        log("dl complete broadcast " + (done.await(60, java.util.concurrent.TimeUnit.SECONDS) ? got[0] : "none"));
        try (Cursor c = dm.query(new android.app.DownloadManager.Query().setFilterById(id))) {
            if (c != null && c.moveToFirst())
                log("dl row status " + c.getInt(c.getColumnIndexOrThrow(android.app.DownloadManager.COLUMN_STATUS))
                        + " bytes " + c.getLong(c.getColumnIndexOrThrow(android.app.DownloadManager.COLUMN_TOTAL_SIZE_BYTES))
                        + " local " + c.getString(c.getColumnIndexOrThrow(android.app.DownloadManager.COLUMN_LOCAL_URI)));
            else log("dl row none");
        }
        lastDownload = dm.getUriForDownloadedFile(id);
        String s;
        try (ParcelFileDescriptor p = dm.openDownloadedFile(id); java.io.InputStream in = new ParcelFileDescriptor.AutoCloseInputStream(p)) {
            s = new String(in.readAllBytes()).trim();
        }
        log("dl file " + lastDownload + " type " + dm.getMimeTypeForDownloadedFile(id) + " read " + s);
    }
    /** Another app's download (content://downloads/...): not visible, not readable. */
    void dlProbe(Uri u) {
        try (Cursor c = getContentResolver().query(u, null, null, null, null)) { log("dlprobe rows " + (c == null ? -1 : c.getCount())); }
        catch (Exception e) { log("dlprobe query refused " + e.getClass().getSimpleName()); }
        try (ParcelFileDescriptor p = getContentResolver().openFileDescriptor(u, "r")) { log("dlprobe read ok"); }
        catch (Exception e) { log("dlprobe read refused " + e.getClass().getSimpleName()); }
    }
    /** A picture into Pictures (the desktop's folder, read only as in 0.9.5): refused. */
    void readOnly() {
        ContentResolver r = getContentResolver();
        ContentValues v = v(getPackageName() + "-ro.png");
        v.put(MediaStore.MediaColumns.RELATIVE_PATH, "Pictures/AhlFiles");
        try {
            Uri u = r.insert(MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), v);
            try (OutputStream o = r.openOutputStream(u)) { o.write(PNG); }
            log("ro written " + u);
        } catch (Exception e) { log("ro refused " + e.getClass().getSimpleName()); }
    }
    /** Its own directory in the shared storage (getExternalFilesDir), by path. */
    void ext() throws Exception {
        File f = new File(getExternalFilesDir(null), "own.txt");
        try (java.io.FileOutputStream o = new java.io.FileOutputStream(f)) { o.write("own".getBytes()); }
        log("ext " + f + " " + f.length() + " media dir " + getExternalMediaDirs()[0].isDirectory());
    }
    /** seek:NAME:S, gone:NAME:S: an item named NAME of MediaStore's files (a file of the desktop's folders, which
     *  MediaProvider scanned), waited for S seconds to be there (seek) or not (gone); what the app sees of it and its content. */
    void seek(String arg, boolean there) throws Exception {
        String name = arg.substring(0, arg.lastIndexOf(':'));
        long until = android.os.SystemClock.uptimeMillis() + 1000L * Integer.parseInt(arg.substring(arg.lastIndexOf(':') + 1));
        Uri files = MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY);
        String[] cols = {MediaStore.MediaColumns._ID, MediaStore.MediaColumns.RELATIVE_PATH, MediaStore.Files.FileColumns.MEDIA_TYPE};
        while (true) {
            try (Cursor c = getContentResolver().query(files, cols, MediaStore.MediaColumns.DISPLAY_NAME + "=?", new String[] {name}, null)) {
                int n = c == null ? 0 : c.getCount();
                if ((n > 0) == there || android.os.SystemClock.uptimeMillis() > until) {
                    String read = "-", where = "-";
                    if (n > 0 && c.moveToFirst()) {
                        where = c.getString(1) + " type " + c.getInt(2);
                        try (java.io.InputStream in = getContentResolver().openInputStream(ContentUris.withAppendedId(files, c.getLong(0)))) {
                            read = "ok " + in.readAllBytes().length;
                        } catch (Exception e) { read = "refused " + e.getClass().getSimpleName(); }
                    }
                    log((there ? "seek " : "gone ") + name + " visible " + n + " in " + where + " read " + read);
                    return;
                }
            }
            android.os.SystemClock.sleep(200);
        }
    }

    /** Another app's picture: what this app sees of it. */
    void probe(Uri u) {
        ContentResolver r = getContentResolver();
        // the desktop's picture (files.sh puts desktop.png into its Pictures folder): indexed by MediaProvider's volume scan
        Uri imgs = MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY);
        int desk = 0;
        long deskId = -1;
        for (int i = 0; i < 200 && desk == 0; i++) {
            try (Cursor c = r.query(imgs, new String[] {MediaStore.MediaColumns._ID}, MediaStore.MediaColumns.DISPLAY_NAME + "=?", new String[] {"desktop.png"}, null)) {
                desk = c == null ? 0 : c.getCount();
                if (desk > 0 && c.moveToFirst()) deskId = c.getLong(0);
            }
            if (desk == 0) android.os.SystemClock.sleep(100);
        }
        log("probe desktop picture visible " + desk);
        log("probe images visible " + count(MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY))
                + " downloads visible " + count(MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)));
        try (ParcelFileDescriptor p = r.openFileDescriptor(u, "r")) { log("probe read ok " + p.getStatSize()); }
        catch (Exception e) { log("probe read refused " + e.getClass().getSimpleName()); }
        // what MediaProvider hands over "r", the other app's picture and the desktop's, stays read only (RoFd)
        StringBuilder ro = new StringBuilder();
        try (ParcelFileDescriptor p = RoFd.timed(ro, "media-other", () -> r.openFileDescriptor(u, "r"), 5)) { RoFd.check(ro, "media-other", p); }
        catch (Exception e) { ro.append("RO media-other refused ").append(e.getClass().getSimpleName()).append('\n'); }
        if (deskId >= 0) {
            final Uri d = ContentUris.withAppendedId(imgs, deskId);
            try (ParcelFileDescriptor p = RoFd.timed(ro, "desktop", () -> r.openFileDescriptor(d, "r"), 5)) { RoFd.check(ro, "desktop", p); }
            catch (Exception e) { ro.append("RO desktop refused ").append(e.getClass().getSimpleName()).append('\n'); }
        }
        for (String l : ro.toString().split("\n")) if (!l.isEmpty()) log(l);
        try (ParcelFileDescriptor p = r.openFileDescriptor(u, "w")) { log("probe write ok"); }
        catch (Exception e) { log("probe write refused " + e.getClass().getSimpleName()); }
        try { log("probe delete " + r.delete(u, null, null)); }
        catch (Exception e) { log("probe delete refused " + e.getClass().getSimpleName()); }
        File f = new File("/storage/emulated/0/DCIM/AhlFiles/io.github.jimbambuli.ahl.files.png");
        log("probe path exists " + f.exists() + " readable " + f.canRead() + " list " + java.util.Arrays.toString(new File("/storage/emulated/0").list()));
    }
}

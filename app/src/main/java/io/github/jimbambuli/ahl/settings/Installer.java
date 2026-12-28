package io.github.jimbambuli.ahl.settings;

import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageInfo;
import android.content.pm.PackageInstaller;
import android.content.pm.PackageManager;
import android.content.res.AssetFileDescriptor;
import android.database.Cursor;
import android.net.Uri;
import android.os.Build;
import android.provider.OpenableColumns;
import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;
import android.system.StructPollfd;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.FilterInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.ArrayList;
import java.util.Enumeration;
import java.util.List;
import java.util.Locale;
import java.util.Set;
import java.util.TreeSet;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;

/** Installs through PackageInstaller sessions: one APK, split APKs, or a bundle (.apks, .xapk, .apkm) whose *.apk members are the parts; Android checks the parts and asks the user. */
final class Installer {
    static final String ACTION_STATUS = "io.github.jimbambuli.ahl.settings.INSTALL_STATUS";
    static final String EXTRA_NAME = "name";
    static final String EXTRA_SETUP = "setup";
    private static final int MAX_PARTS = 200;

    private Installer() {
    }

    /** How long an app that gives a file may take for an answer or for the next bytes. */
    static final int ANSWER_S = 30;
    /** What stays free on the disk, and the most one install may take: the copies here and, once more, the session's. */
    private static final long KEEP_FREE = 1L << 30, MAX_BYTES = 16L << 30;

    /** What the app that has the file answers, asked in a thread of its own, which is left behind if it does not answer. */
    static <T> T answer(Callable<T> ask, int seconds) throws IOException {
        FutureTask<T> t = new FutureTask<>(ask);
        Thread asking = new Thread(t, "provider");
        asking.setDaemon(true);
        asking.start();
        try {
            return t.get(seconds, TimeUnit.SECONDS);
        } catch (TimeoutException e) {
            t.cancel(true);
            throw new IOException("the app that has the file does not answer");
        } catch (ExecutionException e) {
            throw e.getCause() instanceof IOException i ? i : new IOException(e.getCause());
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new IOException(e);
        }
    }

    /** Copies at most left[0] bytes and counts them off. */
    static void copy(InputStream in, OutputStream out, long[] left) throws IOException {
        byte[] buf = new byte[1 << 16];
        for (int n; (n = in.read(buf)) > 0; ) {
            if ((left[0] -= n) < 0) throw new IOException("the file is too large for the space on the disk");
            out.write(buf, 0, n);
        }
    }

    /** The bytes an install may take with so many free. */
    static long room(long free) {
        return Math.max(0, Math.min(MAX_BYTES, (free - KEEP_FREE) / 2));
    }

    static String displayName(Context context, Uri uri) {
        try {
            String name = answer(() -> {
                try (Cursor c = context.getContentResolver().query(uri, new String[]{OpenableColumns.DISPLAY_NAME}, null, null, null)) {
                    return c != null && c.moveToFirst() ? c.getString(0) : null;
                }
            }, ANSWER_S);
            if (name != null) return name;
        } catch (IOException ignored) {
            // no answer, or a provider without OpenableColumns: the last path segment
        }
        String last = uri.getLastPathSegment();
        return last == null ? "file" : last;
    }

    static List<File> prepare(Context c, List<Uri> uris, File dir) throws IOException {
        if (!dir.mkdirs() && !dir.isDirectory()) throw new IOException("cannot create " + dir);
        List<File> out = new ArrayList<>();
        long[] left = {room(dir.getUsableSpace())};
        for (Uri uri : uris) {
            File f = new File(dir, out.size() + "-" + displayName(c, uri).replace('/', '_'));
            AssetFileDescriptor fd = answer(() -> c.getContentResolver().openAssetFileDescriptor(uri, "r"), ANSWER_S);
            if (fd == null) throw new IOException("cannot open " + uri);
            try (InputStream in = new Awaited(fd); OutputStream o = new FileOutputStream(f)) {
                copy(in, o, left);
            }
            if (isBundle(f)) {
                out.addAll(unpack(f, dir, left));
                f.delete();
            } else {
                out.add(f);
            }
        }
        return select(out);
    }

    /** Reads what an app gives, perhaps through a pipe: not longer than ANSWER_S without a byte. */
    private static final class Awaited extends FilterInputStream {
        private final StructPollfd[] poll = {new StructPollfd()};

        Awaited(AssetFileDescriptor fd) throws IOException {
            super(fd.createInputStream());
            poll[0].fd = fd.getFileDescriptor();
            poll[0].events = (short) OsConstants.POLLIN;
        }

        @Override
        public int read(byte[] b, int off, int len) throws IOException {
            try {
                if (Os.poll(poll, ANSWER_S * 1000) == 0) throw new IOException("the app that has the file does not answer");
            } catch (ErrnoException e) {
                throw new IOException(e);
            }
            return super.read(b, off, len);
        }
    }

    /** A bundle by its name, or a ZIP without AndroidManifest.xml at the top (an APK always has one). */
    private static boolean isBundle(File f) throws IOException {
        String n = f.getName().toLowerCase(Locale.ROOT);
        if (n.endsWith(".apks") || n.endsWith(".xapk") || n.endsWith(".apkm")) return true;
        if (n.endsWith(".apk")) return false;
        try (ZipFile z = new ZipFile(f)) {
            return z.getEntry("AndroidManifest.xml") == null;
        }
    }

    private static List<File> unpack(File bundle, File dir, long[] left) throws IOException {
        List<File> out = new ArrayList<>();
        try (ZipFile z = new ZipFile(bundle)) {
            for (Enumeration<? extends ZipEntry> e = z.entries(); e.hasMoreElements(); ) {
                ZipEntry m = e.nextElement();
                if (m.isDirectory() || !m.getName().toLowerCase(Locale.ROOT).endsWith(".apk")) continue;
                if (out.size() == MAX_PARTS) throw new IOException("too many parts in " + bundle.getName());
                String name = m.getName().substring(m.getName().lastIndexOf('/') + 1);
                File f = new File(dir, bundle.getName() + "-" + out.size() + "-" + name);
                try (InputStream in = z.getInputStream(m); OutputStream o = new FileOutputStream(f)) {
                    copy(in, o, left);
                }
                out.add(f);
            }
        }
        if (out.isEmpty()) throw new IOException("no APK in " + bundle.getName());
        return out;
    }

    /** The parts for this device: drops ABI-only parts of ABIs Android would not choose; the rest goes unchanged. */
    static List<File> select(List<File> apks) throws IOException {
        List<Set<String>> abis = new ArrayList<>();
        List<Boolean> code = new ArrayList<>();
        for (File f : apks) {
            try (ZipFile z = new ZipFile(f)) {
                abis.add(Apps.libAbis(z));
                code.add(z.getEntry("classes.dex") != null);
            }
        }
        String chosen = null;
        for (String abi : Build.SUPPORTED_ABIS) {
            for (Set<String> s : abis) if (chosen == null && s.contains(abi)) chosen = abi;
        }
        if (chosen == null) return apks;        // no native code, or none this device runs: Android decides
        List<File> keep = new ArrayList<>();
        for (int i = 0; i < apks.size(); i++) {
            if (code.get(i) || abis.get(i).isEmpty() || abis.get(i).contains(chosen)) keep.add(apks.get(i));
        }
        return keep;
    }

    /** The base APK as a package (a split has no application), its paths set for label and icon; null if there is none. */
    static PackageInfo base(PackageManager pm, List<File> apks) {
        for (File f : apks) {
            PackageInfo p = pm.getPackageArchiveInfo(f.getPath(), 0);
            if (p != null && p.applicationInfo != null) {
                p.applicationInfo.sourceDir = p.applicationInfo.publicSourceDir = f.getPath();
                return p;
            }
        }
        return null;
    }

    /** The app uses Google Play Services (the meta-data its library puts in the manifest). */
    static boolean usesGms(PackageManager pm, List<File> apks) {
        for (File f : apks) {
            PackageInfo p = pm.getPackageArchiveInfo(f.getPath(), PackageManager.PackageInfoFlags.of(PackageManager.GET_META_DATA));
            if (p != null && p.applicationInfo != null && p.applicationInfo.metaData != null
                    && p.applicationInfo.metaData.containsKey("com.google.android.gms.version")) return true;
        }
        return false;
    }

    /** Built below PackageManagerService.MIN_INSTALLABLE_TARGET_SDK: Android installs it only with INSTALL_BYPASS_LOW_TARGET_SDK_BLOCK, after the user said so. */
    static boolean old(PackageInfo p) {
        return p.applicationInfo.targetSdkVersion < Build.VERSION_CODES.N;
    }

    /** Native code only for 32-bit processors, none for this device: Android does not install it. */
    static boolean only32Bit(List<File> apks) throws IOException {
        Set<String> abis = new TreeSet<>();
        for (File f : apks) {
            try (ZipFile z = new ZipFile(f)) {
                abis.addAll(Apps.libAbis(z));
            }
        }
        if (abis.isEmpty()) return false;
        for (String abi : Build.SUPPORTED_ABIS) if (abis.contains(abi)) return false;
        return Set.of("armeabi", "armeabi-v7a", "x86", "mips").containsAll(abis);
    }

    /** PackageManager.INSTALL_BYPASS_LOW_TARGET_SDK_BLOCK (hidden flag of SessionParams.installFlags). */
    private static final int INSTALL_BYPASS_LOW_TARGET_SDK_BLOCK = 0x01000000;

    /** Writes the parts into a new session and commits it; the result arrives as ACTION_STATUS broadcast. old: install anyway as the user said. */
    static void commit(Context c, List<File> apks, String name, boolean setup, boolean old) throws IOException {
        PackageInstaller pi = c.getPackageManager().getPackageInstaller();
        PackageInstaller.SessionParams params =
                new PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL);
        params.setAppLabel(name);
        if (old) {
            try {
                java.lang.reflect.Field f = PackageInstaller.SessionParams.class.getField("installFlags");
                f.setInt(params, f.getInt(params) | INSTALL_BYPASS_LOW_TARGET_SDK_BLOCK);
            } catch (ReflectiveOperationException e) {
                throw new IOException(e);
            }
        }
        int id = pi.createSession(params);
        try (PackageInstaller.Session s = pi.openSession(id)) {
            for (int i = 0; i < apks.size(); i++) {
                File f = apks.get(i);
                try (InputStream in = new FileInputStream(f); OutputStream o = s.openWrite("part" + i, 0, f.length())) {
                    in.transferTo(o);
                    s.fsync(o);
                }
            }
            Intent status = new Intent(ACTION_STATUS).setPackage(c.getPackageName()).putExtra(EXTRA_NAME, name)
                    .putExtra(EXTRA_SETUP, setup);
            PendingIntent p = PendingIntent.getBroadcast(c, id, status,
                    PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_MUTABLE);
            s.commit(p.getIntentSender());
        } catch (IOException | RuntimeException e) {
            pi.abandonSession(id);
            throw e;
        }
    }

    static void deleteTree(File f) {
        File[] children = f.listFiles();
        if (children != null) for (File ch : children) deleteTree(ch);
        f.delete();
    }
}

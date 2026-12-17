package io.github.jimbambuli.ahl.isotest;

import android.content.Context;
import android.os.Environment;
import android.os.storage.StorageManager;
import android.system.Os;
import java.io.File;
import java.io.FileOutputStream;
import java.util.UUID;

/**
 * The paths an app has of its own data (tests/smoke/datapath.sh, NsProbe's step paths): each directory the Context names
 * (internal: credential and device protected storage; its directories of the shared storage) as the app and the framework
 * resolve it, one line each on standard error:
 *   "NSP path PKG NAME dir=D canon=C real=R fd=F uuid=U alloc=A fdalloc=B volume=V"
 * D the Context's path, C File.getCanonicalPath, R realpath(3) (Path.toRealPath), F a file made in it by the name the kernel has
 * of its descriptor (readlink of /proc/self/fd/N, without the file's name), U StorageManager.getUuidForPath, A whether
 * getAllocatableBytes of that volume is positive, B whether allocateBytes takes the descriptor (the volume found from the
 * descriptor's path), V the state of the storage volume the path is on (getStorageVolume; "-": none, as for internal storage).
 * Then "NSP volume PKG free=true total=true sizes=true uid=U": StorageStatsManager's free and total space of the volume of
 * its cache directory, the package's own sizes on it (queryStatsForPackage) and whether the uid's are given (queryStatsForUid).
 * A failure is the exception's class name in the field. On a device every path of these is one below /data or
 * /storage/emulated: the directories are mount points or plain directories there; /data/user/0 is a symbolic link to
 * /data/data in an app's mount namespace (Zygote isolateAppData), so the credential protected data resolves to /data/data/PKG.
 * Then "NSP legacy PKG link=L same=S canon=C list=N,... program-list=M,... program-fd=R kept=K": L what /data/user/0 is a link
 * to, S whether a file written in the Context's files directory reads the same by /data/data/PKG/files and is written back by
 * that path, C the canonical path of /data/data/PKG/files, N the names /data/data lists ("-": it cannot be listed, as on a
 * device), M what a program the app runs lists (ls /data/data), R the kernel's name of a descriptor of
 * /data/user/0/PKG/files that program has (readlink of /proc/self/fd/N, as the app's own descriptors: its device path), K what
 * an earlier run of the step left in its files directory ("kept", "-": nothing).
 * With other PKG (an app of another uid) and host PATH (that app's data as the broker's sandbox has it):
 *   "NSP nopath PKG WHAT PATH realpath=eERRNO|R canon=C list=N|-" for the other's device paths and PATH: none resolves or lists.
 */
class Paths {
    static String ex(Throwable e) { return e.getClass().getSimpleName(); }

    static String canon(File f) { try { return f.getCanonicalPath(); } catch (Exception e) { return ex(e); } }
    static String real(String p) {
        try { return new File(p).toPath().toRealPath().toString(); }
        catch (java.nio.file.NoSuchFileException e) { return "e2"; }
        catch (Exception e) { return ex(e); }
    }

    static void dir(Context c, String name, File d) {
        if (d == null) { NsProbe.log("path " + c.getPackageName() + " " + name + " dir=-"); return; }
        StorageManager sm = c.getSystemService(StorageManager.class);
        String fd, uuid, alloc, fdalloc, volume;
        File probe = new File(d, "path-probe");
        try (FileOutputStream o = new FileOutputStream(probe)) {
            String l;
            try (android.os.ParcelFileDescriptor p = android.os.ParcelFileDescriptor.dup(o.getFD())) { l = Os.readlink("/proc/self/fd/" + p.getFd()); }
            fd = l.endsWith("/path-probe") ? l.substring(0, l.length() - "/path-probe".length()) : "?" + l;
            try { sm.allocateBytes(o.getFD(), 4096); fdalloc = "true"; } catch (Exception e) { fdalloc = ex(e); }
        } catch (Exception e) { fd = ex(e); fdalloc = "-"; }
        probe.delete();
        try {
            UUID u = sm.getUuidForPath(d);
            uuid = u.toString();
            try { alloc = String.valueOf(sm.getAllocatableBytes(u) > 0); } catch (Exception e) { alloc = ex(e); }
        } catch (Exception e) { uuid = ex(e); alloc = "-"; }
        try {
            android.os.storage.StorageVolume v = sm.getStorageVolume(d);
            volume = v == null ? "-" : v.getState() + (Environment.isExternalStorageEmulated(d) ? ",emulated" : "");
        } catch (Exception e) { volume = ex(e); }
        NsProbe.log("path " + c.getPackageName() + " " + name + " dir=" + d + " canon=" + canon(d) + " real=" + real(d.getPath()) + " fd=" + fd
            + " uuid=" + uuid + " alloc=" + alloc + " fdalloc=" + fdalloc + " volume=" + volume);
    }

    static void own(Context c) {
        Context de = c.createDeviceProtectedStorageContext();
        dir(c, "data", c.getDataDir());
        dir(c, "files", c.getFilesDir());
        dir(c, "cache", c.getCacheDir());
        dir(c, "code-cache", c.getCodeCacheDir());
        dir(c, "no-backup", c.getNoBackupFilesDir());
        dir(c, "de-data", de.getDataDir());
        dir(c, "de-files", de.getFilesDir());
        dir(c, "external-files", c.getExternalFilesDir(null));
        dir(c, "external-cache", c.getExternalCacheDir());
        File[] m = c.getExternalMediaDirs();
        dir(c, "external-media", m.length > 0 ? m[0] : null);
        dir(c, "obb", c.getObbDir());
        // the volume of its data for StorageStatsManager: its free and total space, the package's own sizes, the uid's
        android.app.usage.StorageStatsManager st = c.getSystemService(android.app.usage.StorageStatsManager.class);
        String free, total, sizes, uid;
        try {
            UUID u = c.getSystemService(StorageManager.class).getUuidForPath(c.getCacheDir());
            try { free = String.valueOf(st.getFreeBytes(u) > 0); } catch (Exception e) { free = ex(e); }
            try { total = String.valueOf(st.getTotalBytes(u) > 0); } catch (Exception e) { total = ex(e); }
            try { sizes = String.valueOf(st.queryStatsForPackage(u, c.getPackageName(), android.os.Process.myUserHandle()).getDataBytes() >= 0); } catch (Exception e) { sizes = ex(e); }
            try { uid = String.valueOf(st.queryStatsForUid(u, android.os.Process.myUid()).getDataBytes() >= 0); } catch (Exception e) { uid = ex(e); }
        } catch (Exception e) { free = total = sizes = uid = ex(e); }
        NsProbe.log("volume " + c.getPackageName() + " free=" + free + " total=" + total + " sizes=" + sizes + " uid=" + uid);
        legacy(c);
    }

    /** /data/data, the path of an app's data that apps and libraries have written down since the first devices */
    static void legacy(Context c) {
        String pkg = c.getPackageName(), link, same, list, kept;
        File old = new File("/data/data/" + pkg + "/files");
        try { link = Os.readlink("/data/user/0"); } catch (Exception e) { link = ex(e); }
        try {
            File a = new File(c.getFilesDir(), "legacy-probe"), b = new File(old, "legacy-probe");
            java.nio.file.Files.write(a.toPath(), "by-context".getBytes());
            boolean read = new String(java.nio.file.Files.readAllBytes(b.toPath())).equals("by-context");
            java.nio.file.Files.write(b.toPath(), "by-legacy".getBytes());
            same = String.valueOf(read && new String(java.nio.file.Files.readAllBytes(a.toPath())).equals("by-legacy"));
            a.delete();
        } catch (Exception e) { same = ex(e); }
        String[] l = new File("/data/data").list();
        if (l == null) list = "-"; else { java.util.Arrays.sort(l); list = String.join(",", l); }
        String[] pl = program("/system/bin/ls", "/data/data");
        String plist = pl == null ? "-" : pl.length == 0 ? "none" : String.join(",", pl);
        String[] pr = program("/system/bin/sh", "-c", "readlink /proc/self/fd/3 3< /data/user/0/" + pkg + "/files");
        String pfd = pr == null || pr.length != 1 ? "-" : pr[0];
        try {
            File k = new File(old, "legacy-kept");
            kept = k.exists() ? new String(java.nio.file.Files.readAllBytes(k.toPath())) : "-";
            java.nio.file.Files.write(k.toPath(), "kept".getBytes());
        } catch (Exception e) { kept = ex(e); }
        NsProbe.log("legacy " + pkg + " link=" + link + " same=" + same + " canon=" + canon(old) + " list=" + list
            + " program-list=" + plist + " program-fd=" + pfd + " kept=" + kept);
    }

    /** a program run as an app runs one (Runtime.exec): the lines of its output, sorted, or null if it failed */
    static String[] program(String... cmd) {
        try {
            Process p = new ProcessBuilder(cmd).redirectErrorStream(true).start();
            String out = new String(p.getInputStream().readAllBytes()).trim();
            if (p.waitFor() != 0) return null;
            String[] r = out.isEmpty() ? new String[0] : out.split("\n");
            java.util.Arrays.sort(r);
            return r;
        } catch (Exception e) { return null; }
    }

    /** what is another app's: its device paths and its data as the broker has it */
    static void other(Context c, String other, String host) {
        String[][] all = {{"data", "/data/user/0/" + other}, {"de-data", "/data/user_de/0/" + other}, {"legacy", "/data/data/" + other},
            {"external", "/storage/emulated/0/Android/data/" + other}, {"media", "/storage/emulated/0/Android/media/" + other},
            {"obb", "/storage/emulated/0/Android/obb/" + other}, {"host", host}, {"host-parent", new File(host).getParent()}};
        for (String[] p : all) {
            String[] l = new File(p[1]).list();
            NsProbe.log("nopath " + c.getPackageName() + " " + p[0] + " " + p[1] + " realpath=" + real(p[1]) + " canon=" + canon(new File(p[1])) + " list=" + (l == null ? "-" : String.valueOf(l.length)));
        }
    }
}

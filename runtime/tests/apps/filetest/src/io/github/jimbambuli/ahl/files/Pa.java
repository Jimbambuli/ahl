package io.github.jimbambuli.ahl.files;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;

/**
 * The shared storage by path as an app uses it (AHL 8.3 §15, the library libahl_d_storage in its process): Java's File API
 * (pa:OP:PATH[:ARG], java.nio), the NDK's C library (nd:OP:PATH[:ARG], libfiletest.so) and a program the app runs (ex:OP:PATH, toybox).
 * Lines "FILES pa|nd|ex OP PATH ...".
 */
final class Pa {
    static { System.loadLibrary("filetest"); }
    /** fopen and fread: the bytes, or null with the errno in err[0] */
    static native byte[] fread(String path, int[] err);
    /** stat in a child forked without exec: 0 or its errno, and the same for open */
    static native int[] forkStat(String path);
    /** a directory tree the C library's ways (nftw, fts, ftschdir, dirfd, fdopendir, chdir): "ok N names... nostat K" or "err ERRNO" */
    static native String walk(String path, String how);

    static String run(String arg) {
        String[] a = arg.split(":");
        String op = a[1], path = a.length > 2 ? a[2] : "";
        String r;
        try { r = op(a[0], op, path, a); } catch (Exception e) { r = "refused " + e.getClass().getSimpleName() + " " + e.getMessage(); }
        return a[0] + " " + op + " " + path + " " + r;
    }

    static String op(String kind, String op, String path, String[] a) throws Exception {
        File f = new File(path);
        switch (kind + ":" + op) {
            case "pa:list": {
                String[] l = f.list();
                if (l == null) return "null";
                java.util.Arrays.sort(l);
                return "ok " + java.util.Arrays.toString(l).replace(",", "");
            }
            case "pa:exists": return "exists " + f.exists() + " readable " + f.canRead() + " writable " + f.canWrite() + " dir " + f.isDirectory() + " length " + f.length();
            case "pa:read": {
                try (FileInputStream in = new FileInputStream(f)) {
                    byte[] b = readAll(in);
                    String gps = path.endsWith(".jpg") ? " gps " + Main.gps(f) : "";
                    return "ok size " + b.length + " sha " + Main.sha(b) + gps;
                }
            }
            case "pa:write": {
                byte[] b = ("AHL pa " + f.getName() + "\n").getBytes();
                try (FileOutputStream o = new FileOutputStream(f)) { o.write(b); }
                return "ok wrote " + b.length + " length " + f.length();
            }
            case "pa:mkdir": return "ok " + f.mkdir() + " dir " + f.isDirectory();
            case "pa:rename": return "ok " + f.renameTo(new File(a[3])) + " exists " + new File(a[3]).exists();
            case "pa:delete": return "ok " + f.delete() + " exists " + f.exists();
            case "pa:mtime": return "ok " + f.setLastModified(1700000000000L) + " mtime " + f.lastModified();
            case "pa:chmod": return "ok " + f.setReadable(true, false);
            case "pa:canon": return "ok " + f.getCanonicalPath();
            case "pa:space": return "ok total " + f.getTotalSpace() + " free " + f.getFreeSpace();
            case "pa:make": {   // N pictures by path, as an app saves them
                f.mkdirs();
                int n = Integer.parseInt(a[3]), made = 0;
                for (int i = 0; i < n; i++) {
                    try (FileOutputStream o = new FileOutputStream(new File(f, String.format(java.util.Locale.ROOT, "img%04d.png", i)))) { o.write(Main.PNG); made++; }
                }
                return "ok made " + made;
            }
            case "pa:gallery": {   // a gallery's scan: the list, then per picture isFile, length, lastModified; then per picture a stat the listing did not give (1.1 s later)
                long t = System.nanoTime();
                File[] fs = f.listFiles();
                long bytes = 0;
                for (File x : fs) if (x.isFile()) bytes += x.length() + (x.lastModified() > 0 ? 0 : 1);
                long us = Math.max(1, (System.nanoTime() - t) / 1000), calls = 1 + 3L * fs.length;
                Thread.sleep(1100);
                t = System.nanoTime();
                for (File x : fs) bytes += x.length();
                long cold = Math.max(1, (System.nanoTime() - t) / 1000);
                return "ok files " + fs.length + " bytes " + bytes + " calls " + calls + " us " + us + " per-s " + calls * 1000000L / us
                        + " cold-stats " + fs.length + " us " + cold + " per-s " + fs.length * 1000000L / cold;
            }
            case "nd:fopen": {
                int[] e = new int[1];
                long t = System.nanoTime();
                byte[] b = fread(path, e);
                long us = (System.nanoTime() - t) / 1000;
                return b == null ? "err " + e[0] : "ok size " + b.length + " sha " + Main.sha(b) + " us " + us;
            }
            case "nd:fork": { int[] e = forkStat(path); return "child stat " + e[0] + " open " + e[1]; }
            case "nd:walk": return a[3] + " " + walk(path, a[3]);
            case "pa:walk": {   // java.nio: Files.walk (a directory's descriptor, fdopendir), Files.list
                java.nio.file.Path r = f.toPath();
                java.util.List<String> l;
                try (java.util.stream.Stream<java.nio.file.Path> w = java.nio.file.Files.walk(r)) { l = w.map(x -> x.equals(r) ? "." : r.relativize(x).toString()).sorted().collect(java.util.stream.Collectors.toList()); }
                java.util.List<String> d;
                try (java.util.stream.Stream<java.nio.file.Path> w = java.nio.file.Files.list(r)) { d = w.map(x -> x.getFileName().toString()).sorted().collect(java.util.stream.Collectors.toList()); }
                return "ok walk " + String.join(" ", l) + " list " + String.join(" ", d);
            }
            case "ex:cat": {   // toybox cat: a program the app runs (LD_PRELOAD inherited)
                Process p = new ProcessBuilder("/system/bin/cat", path).redirectErrorStream(true).start();
                byte[] b = readAll(p.getInputStream());
                int rc = p.waitFor();
                return "rc " + rc + " size " + b.length + " sha " + Main.sha(b);
            }
            case "ex:ls": {   // toybox ls: openat of the directory, fdopendir, fstatat by its descriptor
                Process p = new ProcessBuilder("/system/bin/ls", "-1", path).redirectErrorStream(true).start();
                String o = new String(readAll(p.getInputStream())).trim();
                return "rc " + p.waitFor() + " out " + o.replace('\n', ' ');
            }
            case "ex:sh": {   // a script's redirections into the storage, with a descriptor number of its own (3)
                Process p = new ProcessBuilder("/system/bin/sh", "-c", "echo one > $0 && exec 3> $0.3 && echo two >> $0 && echo three >&3 && cat $0 $0.3; r=$?; rm $0 $0.3; exit $r", path).redirectErrorStream(true).start();
                String o = new String(readAll(p.getInputStream())).trim();
                return "rc " + p.waitFor() + " out " + o.replace('\n', ' ');
            }
            case "ex:stat": {
                Process p = new ProcessBuilder("/system/bin/stat", "-c", "%s", path).redirectErrorStream(true).start();
                String o = new String(readAll(p.getInputStream())).trim();
                return "rc " + p.waitFor() + " out " + o.replace('\n', ' ');
            }
            default: throw new IllegalArgumentException(kind + ":" + op);
        }
    }

    static byte[] readAll(java.io.InputStream in) throws java.io.IOException {
        java.io.ByteArrayOutputStream o = new java.io.ByteArrayOutputStream();
        byte[] b = new byte[65536];
        for (int n; (n = in.read(b)) > 0; ) o.write(b, 0, n);
        return o.toByteArray();
    }
}

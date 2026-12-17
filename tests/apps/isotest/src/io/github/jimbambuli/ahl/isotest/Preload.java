package io.github.jimbambuli.ahl.isotest;

import android.content.pm.ApplicationInfo;

/** android:zygotePreloadName: run in the app's child zygote (android:useAppZygote, IsoZ), before it forks IsoZ's isolated
 *  process. done: the package and uid it ran with, then what it reaches there (AHL: what a device gives the domain app_zygote,
 *  libahl_d_appzygote): its APK (kept open, as a preload may: Zygote.allowFilesOpenedByPreload hands it to the isolated
 *  processes), the app's data (a file kept open if it opens), a new file, a TCP socket, the app's broker socket, a Unix
 *  socket bound in its data; "NAME=OPEN|eERRNO" each (tests/smoke/isocheck.sh). */
public class Preload implements android.app.ZygotePreload {
    static String done = "no";
    static final StringBuilder kept = new StringBuilder();
    static String r(long v) { return v >= 0 ? "OPEN" : "e" + -v; }
    @Override public void doPreload(ApplicationInfo a) {
        System.loadLibrary("iso");
        StringBuilder o = new StringBuilder(a.packageName + " uid " + android.os.Process.myUid());
        long apk = Try.call(257, -100, a.sourceDir, Try.RD, 0), data = Try.call(257, -100, a.dataDir + "/files/secret", Try.RD, 0);
        o.append(" apk=").append(r(apk)).append(" data=").append(r(data));
        long dir = Try.call(257, -100, a.dataDir, Try.DIR, 0);
        if (dir >= 0) Try.call(3, dir);
        o.append(" datadir=").append(r(dir));
        long w = Try.call(257, -100, a.dataDir + "/files/preload-new", Try.CREAT, 0600);
        if (w >= 0) Try.call(3, w);
        o.append(" write=").append(r(w));
        long tcp = Try.call(41, 2, 1, 0);
        if (tcp >= 0) Try.call(3, tcp);
        o.append(" tcp=").append(r(tcp));
        long s = Try.call(41, 1, 1, 0), c = s < 0 ? s : Try.call(42, s, Try.un("/dev/socket/rpc_servicemanager"), 110);
        if (s >= 0) Try.call(3, s);
        o.append(" broker=").append(r(c));
        s = Try.call(41, 1, 1, 0);
        long b = s < 0 ? s : Try.call(49, s, Try.un(a.dataDir + "/preload-sock"), 110);
        if (s >= 0) Try.call(3, s);
        o.append(" bind-data=").append(r(b));
        kept.append(apk).append(' ').append(data);   // open, if they opened: the isolated processes inherit them
        done = o.toString();
    }
}

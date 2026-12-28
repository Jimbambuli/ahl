package ahl;

import android.content.Context;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageInfo;
import android.os.Build;
import android.os.CancellationSignal;
import com.android.server.LocalManagerRegistry;
import com.android.server.art.ArtManagerLocal;
import com.android.server.art.model.ArtFlags;
import com.android.server.art.model.DexoptParams;
import com.android.server.art.model.DexoptResult;
import com.android.server.pm.PackageManagerLocal;
import java.io.File;
import java.io.IOException;
import java.util.Map;
import java.util.TreeMap;

/** The compiled code of installed apps, brought to what an install makes today (pm.dexopt.install) after the world's start, in the background: apps of an earlier version, which left them uncompiled, code an update of AHL made stale, and
 *  what an earlier run did not finish. AOSP leaves this to a job that needs a device idle and charging for long; the world ends before. ART Service decides what an app needs and compiles nothing twice. */
final class AppCode {
    private static final File DONE = new File("/data/system/app-code");   // the build's fingerprint, then "PACKAGE lastUpdateTime" of each app looked at with it
    private static final CancellationSignal END = new CancellationSignal();

    static void start(Context ctx) {
        ctx.registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(Context c, android.content.Intent i) { END.cancel(); }   // (artd removes what is half written)
        }, new android.content.IntentFilter(android.content.Intent.ACTION_SHUTDOWN));
        Thread t = new Thread(() -> {
            try { run(ctx); } catch (IOException | RuntimeException e) { D.warn("broker: app code: " + e); }
        }, "app code");
        t.setDaemon(true);
        t.start();
    }

    private static void run(Context ctx) throws IOException {
        Map<String, String> done = new TreeMap<>();
        String s = Stored.read(DONE);
        if (s != null) {
            String[] l = s.split("\n");
            if (l[0].equals(Build.FINGERPRINT)) for (int i = 1; i < l.length; i++) { String[] f = l[i].split(" "); if (f.length == 2) done.put(f[0], f[1]); }
        }
        boolean compiled = false;
        for (PackageInfo p : ctx.getPackageManager().getInstalledPackages(0)) {
            int system = p.applicationInfo.flags & (ApplicationInfo.FLAG_SYSTEM | ApplicationInfo.FLAG_UPDATED_SYSTEM_APP);
            String time = String.valueOf(p.lastUpdateTime);
            if (system == ApplicationInfo.FLAG_SYSTEM || time.equals(done.get(p.packageName))) continue;   // (a read-only partition's has the build's code)
            if (END.isCanceled()) return;
            long t0 = System.nanoTime();
            DexoptResult r;
            try (PackageManagerLocal.FilteredSnapshot f = packages().withFilteredSnapshot()) {
                r = art().dexoptPackage(f, p.packageName, new DexoptParams.Builder("install").setPriorityClass(ArtFlags.PRIORITY_BACKGROUND)
                        .setFlags(ArtFlags.FLAG_SKIP_IF_STORAGE_LOW, ArtFlags.FLAG_SKIP_IF_STORAGE_LOW).build(), END);
            } catch (IllegalArgumentException e) { continue; }   // uninstalled meanwhile
            int status = r.getFinalStatus();
            if (status == DexoptResult.DEXOPT_CANCELLED) return;
            compiled |= status == DexoptResult.DEXOPT_PERFORMED;
            boolean full = storageLow(r);
            if (full || status >= DexoptResult.DEXOPT_PERFORMED) D.log("broker: app code: " + p.packageName + " " + (full ? "waits, no space" : status == DexoptResult.DEXOPT_PERFORMED ? "compiled" : "not compiled")
                    + " after " + D.ms(t0) + " ms");
            if (full) continue;   // the next start tries again
            done.put(p.packageName, time);
            StringBuilder b = new StringBuilder(Build.FINGERPRINT);
            for (Map.Entry<String, String> e : done.entrySet()) b.append('\n').append(e.getKey()).append(' ').append(e.getValue());
            Stored.write(DONE, b.toString());
        }
        if (compiled) try (PackageManagerLocal.FilteredSnapshot f = packages().withFilteredSnapshot()) { art().cleanup(f); }   // the stale code
    }

    private static boolean storageLow(DexoptResult r) {
        for (DexoptResult.PackageDexoptResult p : r.getPackageDexoptResults()) for (DexoptResult.DexContainerFileDexoptResult d : p.getDexContainerFileDexoptResults())
            if ((d.getExtendedStatusFlags() & DexoptResult.EXTENDED_SKIPPED_STORAGE_LOW) != 0) return true;
        return false;
    }
    private static PackageManagerLocal packages() { return LocalManagerRegistry.getManager(PackageManagerLocal.class); }
    private static ArtManagerLocal art() { return LocalManagerRegistry.getManager(ArtManagerLocal.class); }
}

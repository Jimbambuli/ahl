package io.github.jimbambuli.ahl.settings;

import android.app.AppOpsManager;
import android.app.usage.StorageStats;
import android.app.usage.StorageStatsManager;
import android.app.usage.UsageStats;
import android.app.usage.UsageStatsManager;
import android.content.Context;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.graphics.drawable.Drawable;
import android.os.Build;
import android.os.Process;
import android.os.storage.StorageManager;

import java.io.IOException;
import java.util.ArrayList;
import java.util.Enumeration;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeSet;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;

/** The installed apps, read from PackageManager (no own app store). */
final class Apps {
    private Apps() {
    }

    record App(String pkg, String label, Drawable icon, PackageInfo info, long lastStarted, long size) {
    }

    /** The apps the user installed (not the system's), with their last start (0 = never or no usage access) and the
     *  storage they take, code and data (-1 = unknown). */
    static List<App> load(Context c) {
        PackageManager pm = c.getPackageManager();
        boolean access = usageAccess(c);
        Map<String, UsageStats> usage = access ? c.getSystemService(UsageStatsManager.class)
                .queryAndAggregateUsageStats(0, System.currentTimeMillis()) : Map.of();
        List<App> out = new ArrayList<>();
        for (PackageInfo p : pm.getInstalledPackages(PackageManager.PackageInfoFlags.of(PackageManager.GET_PERMISSIONS))) {
            ApplicationInfo ai = p.applicationInfo;
            if (ai == null || (ai.flags & ApplicationInfo.FLAG_SYSTEM) != 0 || p.packageName.equals(c.getPackageName())) {
                continue;
            }
            UsageStats u = usage.get(p.packageName);
            out.add(new App(p.packageName, ai.loadLabel(pm).toString(), ai.loadIcon(pm), p,
                    u == null ? 0 : u.getLastTimeUsed(), total(access ? storage(c, p.packageName) : null)));
        }
        return out;
    }

    /** Usage access (PACKAGE_USAGE_STATS): data size and last start. Granted by the user in the system settings, or
     *  by the system to a privileged app (the op then stays at its default and the permission decides, as
     *  UsageStatsService does). */
    static boolean installed(Context c, String pkg) {
        try {
            c.getPackageManager().getPackageInfo(pkg, 0);
            return true;
        } catch (PackageManager.NameNotFoundException e) {
            return false;
        }
    }

    static boolean usageAccess(Context c) {
        int mode = c.getSystemService(AppOpsManager.class).unsafeCheckOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS,
                Process.myUid(), c.getPackageName());
        return mode == AppOpsManager.MODE_ALLOWED || (mode == AppOpsManager.MODE_DEFAULT
                && c.checkSelfPermission(android.Manifest.permission.PACKAGE_USAGE_STATS) == PackageManager.PERMISSION_GRANTED);
    }

    /** The storage the app takes, as App info's «Storage» shows it (StorageStats: getAppBytes its code, getDataBytes its
     *  data with the cache, getCacheBytes the cache); null without usage access. */
    static StorageStats storage(Context c, String pkg) {
        try {
            return c.getSystemService(StorageStatsManager.class)
                    .queryStatsForPackage(StorageManager.UUID_DEFAULT, pkg, Process.myUserHandle());
        } catch (SecurityException | IOException | PackageManager.NameNotFoundException e) {
            return null;
        }
    }

    /** App and data (the cache is part of the data); -1 for null. */
    static long total(StorageStats s) {
        return s == null ? -1 : s.getAppBytes() + s.getDataBytes();
    }

    /** Whether Android's page «App languages» shows this app, as AOSP Settings decides it (AppLocaleUtil.canDisplayLocaleUi with its
     *  default of opting in): the app has a launcher entry, is not signed with the platform key and declares the languages it
     *  offers (a LocaleConfig). Settings closes the page at once for any other. */
    static boolean languagePicker(Context c, ApplicationInfo ai) {
        if (c.getPackageManager().getLaunchIntentForPackage(ai.packageName) == null) return false;
        try {
            if ((Boolean) ApplicationInfo.class.getMethod("isSignedWithPlatformKey").invoke(ai)) return false;
            android.app.LocaleConfig config = new android.app.LocaleConfig(c.createPackageContext(ai.packageName, 0));
            return config.getStatus() == android.app.LocaleConfig.STATUS_SUCCESS && !config.getSupportedLocales().isEmpty();
        } catch (ReflectiveOperationException | PackageManager.NameNotFoundException | RuntimeException e) {
            return false;
        }
    }

    /** The debug app of ActivityManager (the developer options' «Select debug app»), kept in Settings.Global; null: none. */
    static String debugApp(Context c) {
        return android.provider.Settings.Global.getString(c.getContentResolver(), android.provider.Settings.Global.DEBUG_APP);
    }

    /** Sets the debug app (IActivityManager.setDebugApp, hidden; SET_DEBUG_APP), kept over restarts, without waiting for a
     *  debugger: ActivityManager stops the app, its next process starts as the debug app. Returns false if it failed. */
    static boolean debugApp(String pkg) {
        return debugApp(pkg, false, true);
    }

    /** setDebugApp with its wait (for a debugger) and persistent (over restarts) as `am set-debug-app [-w] [--persistent]`. */
    static boolean debugApp(String pkg, boolean wait, boolean persistent) {
        try {
            Object am = Class.forName("android.app.ActivityManager").getMethod("getService").invoke(null);
            am.getClass().getMethod("setDebugApp", String.class, boolean.class, boolean.class).invoke(am, pkg, wait, persistent);
            return true;
        } catch (ReflectiveOperationException | RuntimeException e) {
            android.util.Log.e("Apps", "setDebugApp " + pkg, e);
            return false;
        }
    }

    /** The ABIs of the native code (lib/ABI/ folders) in an APK. */
    static Set<String> libAbis(ZipFile z) {
        Set<String> abis = new TreeSet<>();
        for (Enumeration<? extends ZipEntry> e = z.entries(); e.hasMoreElements(); ) {
            String n = e.nextElement().getName();
            int slash = n.indexOf('/', 4);
            if (n.startsWith("lib/") && slash > 4) abis.add(n.substring(4, slash));
        }
        return abis;
    }

    /** The architecture row: which of the app's native code this device runs, as Android chooses it (the first of
     *  Build.SUPPORTED_ABIS the app has); «translated» when that is not the processor's own ABI. */
    static String architecture(Context c, ApplicationInfo ai) {
        Set<String> abis = new TreeSet<>();
        List<String> files = new ArrayList<>(List.of(ai.sourceDir));
        if (ai.splitSourceDirs != null) files.addAll(List.of(ai.splitSourceDirs));
        for (String f : files) {
            try (ZipFile z = new ZipFile(f)) {
                abis.addAll(libAbis(z));
            } catch (IOException e) {
                return c.getString(R.string.unknown);
            }
        }
        if (abis.isEmpty()) return c.getString(R.string.java_only);
        String own = Build.SUPPORTED_ABIS[0];
        for (String abi : Build.SUPPORTED_ABIS) {
            if (!abis.contains(abi)) continue;
            if (!abi.equals(own)) return c.getString(R.string.translated, name(abi));
            for (String other : abis) {
                if (!other.equals(abi) && List.of(Build.SUPPORTED_64_BIT_ABIS).contains(other)) {
                    return c.getString(R.string.also_contains, name(abi), name(other));
                }
            }
            return name(abi);
        }
        return c.getString(R.string.not_supported, String.join(", ", abis));
    }

    private static String name(String abi) {
        return switch (abi) {
            case "arm64-v8a" -> "ARM64";
            case "armeabi-v7a" -> "ARM";
            default -> abi;
        };
    }
}

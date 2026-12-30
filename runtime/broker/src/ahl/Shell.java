package ahl;

import android.content.Context;
import android.content.Intent;
import android.content.IntentSender;
import android.content.pm.PackageInfo;
import android.content.pm.PackageInstaller;
import android.content.pm.PackageManager;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;

/** The shell's package commands (uid 2000, as `pm`/`am`) for the command line ahl (rust/ahl): through the same public APIs as any installer, checked by the broker as for every caller. */
final class Shell {
    /** a command of ahl.Commands on this thread, in the broker; none: this is the shell client's process */
    static final class Call {
        final java.util.Map<String, String> env; final java.util.function.Consumer<String> out; final java.util.function.BooleanSupplier gone;
        Call(java.util.Map<String, String> env, java.util.function.Consumer<String> out, java.util.function.BooleanSupplier gone) { this.env = env; this.out = out; this.gone = gone; }
    }
    static final ThreadLocal<Call> CALL = new ThreadLocal<>();

    static void log(String s) {
        Call c = CALL.get();
        if (c != null) { c.out.accept(s); return; }
        System.out.println(s); System.out.flush();
    }
    private static String env(String name) { Call c = CALL.get(); return c != null ? c.env.get(name) : System.getenv(name); }

    static final class Receiver {
        final LinkedBlockingQueue<Intent> q = new LinkedBlockingQueue<>();
        final android.content.IIntentSender.Stub binder = new android.content.IIntentSender.Stub() {
            @Override public void send(int code, Intent intent, String resolvedType, android.os.IBinder allowlistToken,
                    android.content.IIntentReceiver finished, String requiredPermission, android.os.Bundle options) { q.offer(intent); }
        };
        IntentSender sender() { return new IntentSender((android.content.IIntentSender) binder); }
        Intent result() throws InterruptedException {
            Intent i = q.poll(10, TimeUnit.MINUTES);
            if (i == null) throw new IllegalStateException("no answer from the broker");
            return i;
        }
    }

    static int status(Intent r) {
        int st = r.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE);
        if (st == PackageInstaller.STATUS_SUCCESS) { log("Success"); return 0; }
        log("Failure [" + r.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE) + "]");
        return 1;
    }

    /** A command of AOSP's shell in this process (its ServiceManager is the broker's): `am instrument ARGS`, `appwidget ARGS`. */
    static int aosp(String jar, String main, String[] a) throws Exception {
        ClassLoader l = new dalvik.system.PathClassLoader("/system/framework/" + jar, Shell.class.getClassLoader());
        try { l.loadClass(main).getMethod("main", String[].class).invoke(null, (Object) a); }
        catch (ClassNotFoundException e) { log("Error: no /system/framework/" + jar + " in the device world"); return 1; }
        catch (java.lang.reflect.InvocationTargetException e) { if (e.getCause() instanceof Exception) throw (Exception) e.getCause(); throw e; }
        return 0;
    }

    static Context ctx;
    /** AppConfig's call as `content call` makes it: the provider through getContentProviderExternal, called as com.android.shell (ActivityManager checks the package against the caller's uid) */
    static android.os.Bundle config(String method, String arg, android.os.Bundle x) throws Exception { return call(AppConfig.AUTH, method, arg, x); }

    /** `content call --uri URI --method METHOD [--arg ARG] [--extra KEY:s:VALUE]...` (string extras) */
    static int content(String[] a) throws Exception {
        String uri = null, method = null, arg = null;
        android.os.Bundle x = new android.os.Bundle();
        for (int i = 2; i + 1 < a.length; i += 2) {
            switch (a[i]) {
                case "--uri": uri = a[i + 1]; break;
                case "--method": method = a[i + 1]; break;
                case "--arg": arg = a[i + 1]; break;
                case "--extra": {
                    String[] e = a[i + 1].split(":", 3);
                    if (e.length != 3 || !e[1].equals("s")) { log("Error: only string extras KEY:s:VALUE"); return 1; }
                    x.putString(e[0], e[2]);
                    break;
                }
                default: log("Error: unknown argument " + a[i]); return 1;
            }
        }
        if (a.length < 2 || !a[1].equals("call") || uri == null || method == null) { log("usage: content call --uri URI --method METHOD [--arg ARG] [--extra KEY:s:VALUE]..."); return 2; }
        android.os.Bundle r = call(android.net.Uri.parse(uri).getAuthority(), method, arg, x);
        log("Result: " + r);
        return 0;
    }

    static android.os.Bundle call(String auth, String method, String arg, android.os.Bundle x) throws Exception {
        Object am = android.app.ActivityManager.getService();
        android.os.IBinder token = new android.os.Binder();
        try {
            Object h = am.getClass().getMethod("getContentProviderExternal", String.class, int.class, android.os.IBinder.class, String.class)
                    .invoke(am, auth, 0, token, "*cmd*");
            if (h == null) throw new IllegalArgumentException("no provider " + auth);
            Object p = h.getClass().getField("provider").get(h);
            return (android.os.Bundle) p.getClass().getMethod("call", android.content.AttributionSource.class, String.class, String.class, String.class, android.os.Bundle.class)
                    .invoke(p, new android.content.AttributionSource(android.os.Binder.getCallingUid(), "com.android.shell", null), auth, method, arg, x);
        } catch (java.lang.reflect.InvocationTargetException e) {
            if (e.getCause() instanceof Exception) throw (Exception) e.getCause();
            throw e;
        } finally {
            am.getClass().getMethod("removeContentProviderExternalAsUser", String.class, android.os.IBinder.class, int.class).invoke(am, auth, token, 0);
        }
    }

    /** The display's picture (secure windows are black in it) as PNG in lines of Base64: the command's answers are text of limited length */
    private static int screenshot() throws Exception {
        android.window.ScreenCaptureInternal.SynchronousScreenCaptureListener l = android.window.ScreenCaptureInternal.createSyncCaptureListener();
        android.view.IWindowManager.Stub.asInterface(D.brokerSm.checkService("window")).captureDisplay(android.view.Display.DEFAULT_DISPLAY, null, l);
        android.window.ScreenCaptureInternal.ScreenshotHardwareBuffer b = l.getBuffer();
        android.graphics.Bitmap hw = b == null ? null : b.asBitmap();
        if (hw == null) { log("SurfaceFlinger captured nothing"); return 1; }
        java.io.ByteArrayOutputStream png = new java.io.ByteArrayOutputStream();
        hw.copy(android.graphics.Bitmap.Config.ARGB_8888, false).compress(android.graphics.Bitmap.CompressFormat.PNG, 100, png);
        b.getHardwareBuffer().close();
        String s = android.util.Base64.encodeToString(png.toByteArray(), android.util.Base64.NO_WRAP);
        for (int i = 0; i < s.length(); i += SCREENSHOT_LINE) log(s.substring(i, Math.min(s.length(), i + SCREENSHOT_LINE)));
        return 0;
    }
    private static final int SCREENSHOT_LINE = 1 << 15;

    static int run(Context c, String[] a) throws Exception {
        ctx = c;
        PackageManager pm = c.getPackageManager();
        switch (a.length == 0 ? "" : a[0]) {
            case "install": case "open": {
                PackageInstaller pi = pm.getPackageInstaller();
                PackageInstaller.SessionParams p = new PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL);
                if (a.length > 1 && a[1].equals("--bypass-low-target-sdk-block")) {
                    p.installFlags |= PackageManager.INSTALL_BYPASS_LOW_TARGET_SDK_BLOCK;
                    String[] rest = new String[a.length - 1];
                    rest[0] = a[0];
                    System.arraycopy(a, 2, rest, 1, a.length - 2);
                    a = rest;
                }
                p.setInstallerPackageName("com.android.shell");
                p.installFlags |= PackageManager.INSTALL_REPLACE_EXISTING;
                int id = pi.createSession(p);
                int parts = 1;
                while (parts < a.length && !a[parts].equals("--")) parts++;
                java.io.File tmp = null;
                boolean committed = false;   // one that is not is abandoned, as `pm install` does: else what was written stays for days
                if (a[0].equals("open")) {
                    tmp = new java.io.File("/data/local/tmp/open-" + android.os.Process.myPid());
                    tmp.mkdirs();
                    PackageInfo have = null, file = null;
                    try {
                        for (int i = 1; i < parts; i++) {
                            java.io.File f = new java.io.File(tmp, i + ".apk");
                            copy(System.in, new java.io.FileOutputStream(f), Long.parseLong(a[i]), i);
                            PackageInfo x = pm.getPackageArchiveInfo(f.getPath(), 0);
                            if (x != null && file == null) file = x;
                        }
                        if (file == null) { log("Failure [INSTALL_PARSE_FAILED_NOT_APK]"); return 1; }
                        try { have = pm.getPackageInfo(file.packageName, 0); } catch (PackageManager.NameNotFoundException e) { }
                        if (have == null || have.getLongVersionCode() != file.getLongVersionCode() || !java.util.Objects.equals(have.versionName, file.versionName)) {
                            Receiver rc = new Receiver();
                            try (PackageInstaller.Session s = pi.openSession(id)) {
                                for (int i = 1; i < parts; i++) try (InputStream in = new java.io.FileInputStream(new java.io.File(tmp, i + ".apk")); OutputStream o = s.openWrite(i + ".apk", 0, Long.parseLong(a[i]))) {
                                    in.transferTo(o); s.fsync(o);
                                }
                                s.commit(rc.sender());
                                committed = true;
                            }
                            int rs = status(rc.result());
                            if (rs != 0) return rs;
                        }
                    } finally {
                        if (!committed) pi.abandonSession(id);
                        java.io.File[] l = tmp.listFiles();
                        if (l != null) for (java.io.File f : l) f.delete();
                        tmp.delete();
                    }
                    return start(pm, file.packageName, null, parts < a.length ? java.util.Arrays.copyOfRange(a, parts + 1, a.length) : new String[0]);
                }
                Receiver rc = new Receiver();
                try (PackageInstaller.Session s = pi.openSession(id)) {
                    for (int i = 1; i < a.length; i++) {
                        long left = Long.parseLong(a[i]);
                        try (OutputStream o = s.openWrite(i + ".apk", 0, left)) {
                            copyOpen(System.in, o, left, i);
                            s.fsync(o);
                        }
                    }
                    s.commit(rc.sender());
                    committed = true;
                } finally { if (!committed) pi.abandonSession(id); }
                return status(rc.result());
            }
            case "uninstall": {
                Receiver rc = new Receiver();
                boolean keep = a[1].equals("-k");
                String pkg = a[keep ? 2 : 1];
                pm.getPackageInstaller().uninstall(new android.content.pm.VersionedPackage(pkg, PackageManager.VERSION_CODE_HIGHEST),
                        keep ? PackageManager.DELETE_KEEP_DATA : 0, rc.sender());
                int st = status(rc.result());
                if (st != 0) try { pm.getPackageInfo(pkg, 0); } catch (PackageManager.NameNotFoundException e) { log("Error: not installed: " + pkg); st = 2; }
                return st;
            }
            case "remove-all": {
                int bad = 0;
                for (PackageInfo i : pm.getInstalledPackages(0)) {
                    if ((i.applicationInfo.flags & android.content.pm.ApplicationInfo.FLAG_SYSTEM) != 0) continue;
                    log(i.packageName);
                    bad |= run(c, a.length > 1 ? new String[] {"uninstall", a[1], i.packageName} : new String[] {"uninstall", i.packageName});
                }
                return bad == 0 ? 0 : 1;
            }
            case "clear": {
                final int[] ok = {-1};
                java.util.concurrent.CountDownLatch done = new java.util.concurrent.CountDownLatch(1);
                android.app.ActivityManager.getService().clearApplicationUserData(a[1], false, new android.content.pm.IPackageDataObserver.Stub() {
                    @Override public void onRemoveCompleted(String p, boolean s) { ok[0] = s ? 0 : 1; done.countDown(); }
                }, 0);
                done.await(60, TimeUnit.SECONDS);
                log(ok[0] == 0 ? "Success" : "Failed");
                return ok[0] == 0 ? 0 : 1;
            }
            case "grant": case "revoke": {
                java.util.List<String> perms = new java.util.ArrayList<>();
                String p = a[1];
                if (a[1].equals("--all-permissions")) {
                    p = a[2];
                    PackageInfo i = pm.getPackageInfo(p, PackageManager.GET_PERMISSIONS);
                    for (String r : i.requestedPermissions == null ? new String[0] : i.requestedPermissions) {
                        try { if (pm.getPermissionInfo(r, 0).getProtection() == android.content.pm.PermissionInfo.PROTECTION_DANGEROUS) perms.add(r); }
                        catch (PackageManager.NameNotFoundException e) { }
                    }
                } else perms.add(a[2]);
                for (String r : perms) {
                    try {
                        if (a[0].equals("grant")) pm.grantRuntimePermission(p, r, android.os.Process.myUserHandle());
                        else pm.revokeRuntimePermission(p, r, android.os.Process.myUserHandle());
                    } catch (RuntimeException e) { if (perms.size() == 1) throw e; }
                }
                return 0;
            }
            case "config": {
                android.os.Bundle x = new android.os.Bundle();
                if (a[1].equals("menu")) x.putBoolean("on", a[3].equals("on"));
                else for (int i = 3; i < a.length; i += 2) x.putString(a[i], i + 1 < a.length ? a[i + 1] : null);
                android.os.Bundle r;
                try { r = config(a[1], a[2], x); }
                catch (IllegalArgumentException e) { log("Error: " + e.getMessage()); return 1; }
                if (r != null) for (String k : new java.util.TreeSet<>(r.keySet())) log(k + "=" + (r.get(k) instanceof int[] ? java.util.Arrays.toString((int[]) r.get(k)) : r.get(k)));
                return 0;
            }
            case "setup":
                if (!unlocked()) return 1;
                return setup(a[1]);
            case "list":
                if (a.length > 1 && a[1].equals("-t")) {
                    for (PackageInfo i : pm.getInstalledPackages(0)) if ((i.applicationInfo.flags & android.content.pm.ApplicationInfo.FLAG_SYSTEM) == 0)
                        log(i.packageName + "\t" + config("get", i.packageName, null)
                                .getString("label").replaceAll("\\s+", " ") + "\t" + i.versionName);
                    return 0;
                }
                for (PackageInfo i : pm.getInstalledPackages(0))
                    if (a.length < 2 || (i.applicationInfo.flags & android.content.pm.ApplicationInfo.FLAG_SYSTEM) == 0)
                    log(i.packageName + " " + i.versionName + " (" + i.getLongVersionCode() + ") uid " + i.applicationInfo.uid
                            + ((i.applicationInfo.flags & android.content.pm.ApplicationInfo.FLAG_SYSTEM) != 0 ? " system" : ""));
                return 0;
            case "start": {
                int d = java.util.Arrays.asList(a).indexOf("--");
                return start(pm, a[1], d != 2 && a.length > 2 ? a[2] : null, d > 0 ? java.util.Arrays.copyOfRange(a, d + 1, a.length) : new String[0]);
            }
            case "shortcut": {
                if (a.length != 3) { log("usage: shortcut PACKAGE ID"); return 2; }
                try { pm.getPackageInfo(a[1], 0); } catch (PackageManager.NameNotFoundException e) { log("Error: not installed: " + a[1]); return 2; }
                if (!startable()) return 1;
                log("Starting: shortcut " + a[2] + " of " + a[1]);
                try {
                    if (!android.content.pm.ILauncherApps.Stub.asInterface(D.brokerSm.checkService("launcherapps"))
                            .startShortcut(null, "com.android.shell", a[1], null, DesktopEntries.shortcutId(a[2]), null, null, 0)) { log("Error: shortcut " + a[2] + " of " + a[1] + " not started"); return 1; }
                } catch (android.content.ActivityNotFoundException | IllegalStateException | SecurityException e) { log("Error: " + e.getMessage()); return 1; }
                return 0;
            }
            case "screenshot": return screenshot();
            case "instrument": return aosp("am.jar", "com.android.commands.am.Am", a);
            case "shutdown":
                try { android.os.IPowerManager.Stub.asInterface(D.brokerSm.checkService("power")).shutdown(false, a.length > 1 ? a[1] : "userrequested", false); }
                catch (IllegalStateException e) { log("Error: " + e.getMessage()); return 1; }
                return 0;
            case "dumpsys": case "cmd": {
                android.os.IBinder b = a.length < 2 ? null : D.brokerSm.checkService(a[1]);
                if (b == null) { log("Can't find service: " + (a.length < 2 ? "" : a[1])); return 1; }
                String[] args = java.util.Arrays.copyOfRange(a, 2, a.length);
                if (a[0].equals("dumpsys")) { b.dump(java.io.FileDescriptor.out, args); return 0; }
                final int[] res = {-1};
                java.util.concurrent.CountDownLatch done = new java.util.concurrent.CountDownLatch(1);
                b.shellCommand(java.io.FileDescriptor.in, java.io.FileDescriptor.out, java.io.FileDescriptor.err, args, new android.os.ShellCallback(),
                        new android.os.ResultReceiver(null) { @Override protected void onReceiveResult(int code, android.os.Bundle d) { res[0] = code; done.countDown(); } });
                done.await(60, TimeUnit.SECONDS);
                return res[0];
            }
            case "appwidget": return aosp("appwidget.jar", "com.android.commands.appwidget.AppWidget", java.util.Arrays.copyOfRange(a, 1, a.length));
            case "content": return content(a);
            case "input": return input(android.hardware.input.IInputManager.Stub.asInterface(D.brokerSm.checkService("input")), a);
            default:
                log("usage: install SIZE... (APKs on stdin) | uninstall [-k] PACKAGE | clear PACKAGE | list | start PACKAGE | config ... | shutdown [REASON] | dumpsys SERVICE [ARGS] | cmd SERVICE ARGS | content call ... | input ...");
                return 2;
        }
    }

    static void copy(InputStream in, OutputStream out, long left, int part) throws java.io.IOException { try (OutputStream o = out) { copyOpen(in, o, left, part); } }
    static void copyOpen(InputStream in, OutputStream o, long left, int part) throws java.io.IOException {
        byte[] buf = new byte[1 << 16];
        while (left > 0) {
            int n = in.read(buf, 0, (int) Math.min(buf.length, left));
            if (n < 0) throw new java.io.EOFException("stdin ended " + left + " bytes early (part " + part + ")");
            o.write(buf, 0, n); left -= n;
        }
    }

    /** A secured user is locked from the world's start until its credential is confirmed: before a start WindowManager's keyguard is asked to go (dismissKeyguard, as `wm dismiss-keyguard`); its prompt is AhlDesktopFiles' DesktopKeyguard. */
    static boolean unlocked() throws Exception {
        android.os.IUserManager um = android.os.IUserManager.Stub.asInterface(D.brokerSm.checkService("user"));
        if (um.isUserUnlocked(0)) return true;
        // a user without a credential unlocks itself at the world's start: waited for, an ask before the keyguard is bound is lost (below)
        android.app.trust.ITrustManager trust = android.app.trust.ITrustManager.Stub.asInterface(D.brokerSm.checkService("trust"));
        if (trust != null && !trust.isDeviceSecure(0, Context.DEVICE_ID_DEFAULT)) {
            for (int i = 0; i < 1500 && !um.isUserUnlocked(0); i++) Thread.sleep(10);
            if (um.isUserUnlocked(0)) return true;
        }
        String token = env("AHL_START_ACTIVATION");
        if (token != null && !token.isEmpty()) {
            android.os.Bundle activation = new android.os.Bundle();
            activation.putString("token", token);
            config("activation", AppConfig.DESKTOP_FILES, activation);
        }
        log("Status: locked, confirming the credential");
        final int[] r = {0};
        java.util.concurrent.CountDownLatch done = new java.util.concurrent.CountDownLatch(1);
        com.android.internal.policy.IKeyguardDismissCallback cb = new com.android.internal.policy.IKeyguardDismissCallback.Stub() {
            @Override public void onDismissError() { r[0] = 3; done.countDown(); }
            @Override public void onDismissSucceeded() { r[0] = 1; done.countDown(); }
            @Override public void onDismissCancelled() { r[0] = 2; done.countDown(); }
        };
        // asked again every second: WindowManager drops the ask while its keyguard service is not bound yet; the keyguard keeps it once
        android.view.IWindowManager wm = android.view.IWindowManager.Stub.asInterface(D.brokerSm.checkService("window"));
        do {
            if (CALL.get() != null && CALL.get().gone.getAsBoolean()) return false;   // the command that asked has ended
            wm.dismissKeyguard(cb, null);
        }
        while (!done.await(1, java.util.concurrent.TimeUnit.SECONDS));
        if (token != null && !token.isEmpty()) config("activation", AppConfig.DESKTOP_FILES, new android.os.Bundle());
        for (int i = 0; i < 150 && r[0] == 1 && !um.isUserUnlocked(0); i++) Thread.sleep(100);
        if (um.isUserUnlocked(0)) return true;
        log("Error: the device is locked" + (r[0] == 2 ? ": the credential was not confirmed" : ""));
        return false;
    }

    /** The user is unlocked and the shared storage there, as when a device's home shows the apps: one started with the world would ask MediaProvider before it has its volume. At most 5 s: without it the app starts all the same */
    static boolean startable() throws Exception {
        if (!unlocked()) return false;
        long from = System.nanoTime();
        synchronized (STORAGE) {
            for (long ms; STORAGE.state != android.os.storage.VolumeInfo.STATE_MOUNTED && (ms = 5000 - (System.nanoTime() - from) / 1000000) > 0; ) STORAGE.wait(ms);
        }
        if (System.nanoTime() - from > 1000000) D.log("start: the shared storage waited for: " + D.ms(from) + " ms");
        return true;
    }
    /** The state of user 0's shared storage. StorageManagerService tells its listeners once MediaProvider has attached the volume; getVolumes has the state before that. */
    static final class Storage extends android.os.storage.IStorageEventListener.Stub {
        private int state = android.os.storage.VolumeInfo.STATE_UNMOUNTED;
        @Override public synchronized void onVolumeStateChanged(android.os.storage.VolumeInfo v, int old, int now) {
            if (v.getType() == android.os.storage.VolumeInfo.TYPE_EMULATED && v.getMountUserId() == 0) { state = now; notifyAll(); }
        }
        @Override public void onUsbMassStorageConnectionChanged(boolean connected) { }
        @Override public void onStorageStateChanged(String path, String old, String now) { }
        @Override public void onVolumeRecordChanged(android.os.storage.VolumeRecord r) { }
        @Override public void onVolumeForgotten(String uuid) { }
        @Override public void onDiskScanned(android.os.storage.DiskInfo d, int volumes) { }
        @Override public void onDiskDestroyed(android.os.storage.DiskInfo d) { }
    }
    static final Storage STORAGE = new Storage();

    /** The app's launcher activity, or the one that takes the link; args: an intent as am start takes it. */
    static int start(PackageManager pm, String pkg, String uri, String[] args) throws Exception {
        try { pm.getPackageInfo(pkg, 0); } catch (PackageManager.NameNotFoundException e) { log("Error: not installed: " + pkg); return 2; }
        if (!startable()) return 1;
        Intent i;
        if (uri != null && uri.startsWith("file:")) return startFile(pm, pkg, android.net.Uri.parse(uri).getPath());
        if (uri != null && uri.startsWith("/")) return startFile(pm, pkg, uri);
        if (uri != null) {
            i = new Intent(Intent.ACTION_VIEW, android.net.Uri.parse(uri)).addCategory(Intent.CATEGORY_BROWSABLE).setPackage(pkg);
            if (pm.resolveActivity(i, PackageManager.MATCH_DEFAULT_ONLY) == null) { log("Error: " + pkg + " takes no link " + uri); return 1; }
        } else i = pm.getLaunchIntentForPackage(pkg);
        if (i == null) { log("Error: no launcher activity in " + pkg); return 1; }
        if (args.length > 0) {
            String[] full = new String[args.length + 2];
            full[0] = "-p"; full[1] = pkg; System.arraycopy(args, 0, full, 2, args.length);
            Intent x;
            try { x = Intent.parseCommandArgs(new android.os.ShellCommand() {
                { init(null, java.io.FileDescriptor.in, java.io.FileDescriptor.out, java.io.FileDescriptor.err, full, 0); }
                @Override public int onCommand(String c) { return 0; }
                @Override public void onHelp() {}
            }, null); }
            catch (RuntimeException | java.net.URISyntaxException e) { log("Error: " + e.getMessage()); return 2; }
            if (x.getComponent() == null && x.getData() != null && x.getAction() == null) x.setAction(Intent.ACTION_VIEW);
            if (x.getComponent() == null && x.getAction() != null) i = x.setPackage(pkg);
            else { i.fillIn(x, Intent.FILL_IN_DATA | Intent.FILL_IN_CATEGORIES); if (x.getComponent() != null) i.setComponent(x.getComponent()); }
        }
        return launch(i, pkg);
    }

    /** AHL Settings downloads and installs it and tells how it ended, 15 minutes at most. */
    private static int setup(String name) throws Exception {
        java.util.concurrent.LinkedBlockingQueue<String> outcome = new java.util.concurrent.LinkedBlockingQueue<>();
        // on the binder thread: a HandlerThread sets its priority, which ends this process where it runs with a raised niceness
        android.os.Messenger answer = new android.os.Messenger(new android.os.IMessenger.Stub() {
            @Override public void send(android.os.Message m) { outcome.add(String.valueOf(m.getData().getString("outcome"))); }
        });
        int r = launch(new Intent().setClassName(AppConfig.STARTER, AppConfig.STARTER + ".Setup").putExtra("setup", name).putExtra("answer", answer), AppConfig.STARTER);
        String end = r != 0 ? null : outcome.poll(15, java.util.concurrent.TimeUnit.MINUTES);
        if (r != 0) return r;
        log(end == null ? "setup " + name + ": no outcome within 15 minutes (see AHL Settings)" : end);
        return end != null && end.endsWith(": done") ? 0 : 1;
    }

    /** A file of the desktop ("open with"): the command line opened it, it is stdin. The app cannot read a path (scoped storage), so the broker gives it a document URI. */
    static int startFile(PackageManager pm, String pkg, String path) throws Exception {
        android.os.Bundle in = new android.os.Bundle(), r;
        in.putString("name", new java.io.File(path).getName());
        in.putParcelable("fd", android.os.ParcelFileDescriptor.dup(java.io.FileDescriptor.in));
        try { r = config("file", pkg, in); }
        catch (IllegalArgumentException e) { log("Error: " + e.getMessage()); return 2; }
        String type = r.getString("type");
        if (r.getString("uri") == null) { log("Error: " + pkg + " takes no file of type " + type); return 1; }
        android.net.Uri u = android.net.Uri.parse(r.getString("uri"));
        return launch(new Intent(r.getString("action")).setDataAndType(u, type).setPackage(pkg), pkg);
    }

    static int launch(Intent launch, String pkg) throws Exception {
        launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        log("Starting: " + (launch.getComponent() != null ? launch.getComponent().flattenToShortString() : launch.toString()));
        String size = env("AHL_START_SIZE");
        if (size != null && !size.isEmpty()) {
            android.os.Bundle put = new android.os.Bundle();
            put.putString("size", size);
            try { config("put", pkg, put); } catch (IllegalArgumentException e) { log("Error: " + e.getMessage()); return 2; }
        }
        // the desktop launcher's activation token (xdg-activation-v1): its window may take the focus (DesktopTasks)
        String token = env("AHL_START_ACTIVATION");
        android.os.Bundle activation = new android.os.Bundle();
        if (token != null && !token.isEmpty()) {
            activation.putString("token", token);
            config("activation", pkg, activation);
        }
        // --debug as `am start -D`, for an app with android:debuggable only: only its processes have JDWP, any other would wait for ever
        if ("debug".equals(env("AHL_START_DEBUG"))) {
            android.content.pm.ApplicationInfo ai;
            try { ai = android.app.AppGlobals.getPackageManager().getApplicationInfo(pkg, 0, 0); }
            catch (android.os.RemoteException e) { ai = null; }
            if (ai == null || (ai.flags & android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) == 0) {
                log("Error: " + pkg + " is not debuggable (android:debuggable): no debugger can attach to it");
                return 1;
            }
            int r;
            try {
                r = android.app.ActivityTaskManager.getService().startActivity(null, "com.android.shell", null, launch,
                        launch.getType(), null, null, 0, android.app.ActivityManager.START_FLAG_DEBUG, null, null);
            } finally {
                if (!activation.isEmpty()) config("activation", pkg, new android.os.Bundle());
            }
            if (r < 0) { log("Error: startActivity " + r); return 1; }
            log("Status: waiting for a debugger");
            return 0;
        }
        long since = System.currentTimeMillis();
        android.app.WaitResult w;
        try {
            w = android.app.ActivityTaskManager.getService().startActivityAndWait(null, "com.android.shell", null, launch,
                    launch.getType(), null, null, 0, 0, null, null, 0);
        } finally {
            if (!activation.isEmpty()) config("activation", pkg, new android.os.Bundle());
        }
        if (DesktopIdle.away()) Splash.tell("done");   // no window comes before the desktop is active again
        if (w.result < 0) { log("Error: startActivity " + w.result); return 1; }
        if (w.result == android.app.ActivityManager.START_TASK_TO_FRONT) log("Warning: Activity not started, its current task has been brought to the front");
        if (w.result == android.app.ActivityManager.START_DELIVERED_TO_TOP) log("Warning: Activity not started, intent has been delivered to currently running top-most instance.");
        log("Status: " + (w.timeout ? "timeout" : "ok"));
        log("LaunchState: " + android.app.WaitResult.launchStateToString(w.launchState));
        if (w.who != null) log("Activity: " + w.who.flattenToShortString());
        if (w.totalTime >= 0) log("TotalTime: " + w.totalTime);
        log("Complete");
        // no launch state: the process ended before its activity was shown, or no window was launched: the intent went to a running activity, also through one that only hands it on (a player's second file)
        boolean other = w.who != null && !w.who.getPackageName().equals(pkg);
        if (other) log("Warning: " + w.who.flattenToShortString() + " is shown first");
        if (!w.timeout && !other && w.launchState == android.app.WaitResult.LAUNCH_STATE_UNKNOWN && w.result != android.app.ActivityManager.START_DELIVERED_TO_TOP
                && w.result != android.app.ActivityManager.START_TASK_TO_FRONT && stopped(pkg, since)) {
            log("Error: " + pkg + " stopped before its window was shown (crash: see ahl debug " + pkg + ")");
            return 1;
        }
        return 0;
    }

    /** whether pkg crashed or its process ended since the start; unless a window of it is there, its exit is waited for (AppExitInfoTracker has it once the zygote told) */
    private static boolean stopped(String pkg, long since) throws Exception {
        android.app.IActivityManager am = android.app.ActivityManager.getService();
        int uid = android.app.AppGlobals.getPackageManager().getPackageUid(pkg, 0, 0);
        for (int i = 0; i < 20; i++) {
            java.util.List<android.app.ApplicationExitInfo> ends = am.getHistoricalProcessExitReasons(pkg, 0, 1, 0).getList();
            if (!ends.isEmpty() && ends.get(0).getTimestamp() >= since) return true;
            java.util.List<android.app.ActivityManager.ProcessErrorStateInfo> errors = am.getProcessesInErrorState();   // at its crash dialog: no exit yet
            if (errors != null) for (android.app.ActivityManager.ProcessErrorStateInfo e : errors)
                if (e.uid == uid && e.condition == android.app.ActivityManager.ProcessErrorStateInfo.CRASHED) return true;
            for (android.app.ActivityManager.RunningTaskInfo t : android.app.ActivityTaskManager.getInstance().getTasks(Integer.MAX_VALUE))
                if (t.isVisible && t.topActivity != null && t.topActivity.getPackageName().equals(pkg)) return false;
            Thread.sleep(100);
        }
        return false;
    }

    static int input(android.hardware.input.IInputManager im, String[] a) throws Exception {
        String c = a.length < 2 ? "" : a[1];
        long now = android.os.SystemClock.uptimeMillis();
        switch (c) {
            case "tap": case "swipe": {
                float x1 = Float.parseFloat(a[2]), y1 = Float.parseFloat(a[3]);
                float x2 = c.equals("tap") ? x1 : Float.parseFloat(a[4]), y2 = c.equals("tap") ? y1 : Float.parseFloat(a[5]);
                long ms = c.equals("tap") ? 0 : a.length > 6 ? Long.parseLong(a[6]) : 300;
                motion(im, android.view.MotionEvent.ACTION_DOWN, now, now, x1, y1);
                for (long t = now + 10; t < now + ms; t += 10) { Thread.sleep(10); float f = (t - now) / (float) ms;
                    motion(im, android.view.MotionEvent.ACTION_MOVE, now, t, x1 + (x2 - x1) * f, y1 + (y2 - y1) * f); }
                motion(im, android.view.MotionEvent.ACTION_UP, now, now + ms, x2, y2);
                return 0;
            }
            case "keyevent":
                for (int i = 2; i < a.length; i++) {
                    int k = a[i].matches("\\d+") ? Integer.parseInt(a[i]) : android.view.KeyEvent.keyCodeFromString(a[i]);
                    if (k == android.view.KeyEvent.KEYCODE_UNKNOWN) { log("Error: unknown key " + a[i]); return 1; }
                    for (int act : new int[] {android.view.KeyEvent.ACTION_DOWN, android.view.KeyEvent.ACTION_UP}) {
                        long t = android.os.SystemClock.uptimeMillis();
                        im.injectInputEvent(new android.view.KeyEvent(t, t, act, k, 0, 0, android.view.KeyCharacterMap.VIRTUAL_KEYBOARD, 0, 0,
                                android.view.InputDevice.SOURCE_KEYBOARD), 2);
                    }
                }
                return 0;
            default:
                log("usage: input tap X Y | input swipe X1 Y1 X2 Y2 [MS] | input keyevent KEY...");
                return 2;
        }
    }

    static void motion(android.hardware.input.IInputManager im, int action, long down, long t, float x, float y) throws Exception {
        android.view.MotionEvent.PointerProperties[] pp = {new android.view.MotionEvent.PointerProperties()};
        pp[0].id = 0; pp[0].toolType = android.view.MotionEvent.TOOL_TYPE_FINGER;
        android.view.MotionEvent.PointerCoords[] pc = {new android.view.MotionEvent.PointerCoords()};
        pc[0].x = x; pc[0].y = y; pc[0].pressure = 1f; pc[0].size = 1f;
        android.view.MotionEvent e = android.view.MotionEvent.obtain(down, t, action, 1, pp, pc, 0, 0, 1f, 1f, 0, 0,
                android.view.InputDevice.SOURCE_TOUCHSCREEN, 0);
        im.injectInputEvent(e, 2);
        e.recycle();
    }
}

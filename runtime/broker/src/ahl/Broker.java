package ahl;

import android.os.Binder;
import android.os.IBinder;
import android.os.Process;
import android.os.UserHandle;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;

/** The broker: the process of AOSP's unchanged system services and their service manager. One RPC binder socket per app uid (bound into that app's sandbox only), one per native service and one for the shell (uid 2000); libbinder gives every call the caller's identity. */
final class Broker {
    static final Map<String, IBinder> SERVICES = new ConcurrentHashMap<>();
    /** the names of the broker's own services: no other process replaces them */
    private static final Set<String> OWN = ConcurrentHashMap.newKeySet();
    static void own(String n, IBinder b) { OWN.add(n); SERVICES.put(n, b); }
    /** AHL's own services, made when first looked up; a supplier that fails: "no such service". */
    static final Map<String, java.util.function.Supplier<IBinder>> LAZY = new ConcurrentHashMap<>();
    static IBinder service(String n) {
        IBinder b = SERVICES.get(n);
        java.util.function.Supplier<IBinder> s = b == null ? LAZY.get(n) : null;
        if (s == null) return b != null ? b : ClientCallbacks.get(n);
        long id = Binder.clearCallingIdentity();
        try {
            synchronized (s) {
                b = SERVICES.get(n);
                if (b != null || LAZY.get(n) != s) return b;
                try { b = s.get(); }
                catch (Throwable e) { D.warn("broker: no service " + n + ": " + android.util.Log.getStackTraceString(e)); LAZY.remove(n); }
                if (b != null) { own(n, b); D.log("broker: service " + n + " created"); }
                return b;
            }
        } finally { Binder.restoreCallingIdentity(id); }
    }
    /** What was logged once. Apps choose parts of it: at its bound nothing more is noted or logged. */
    private static final Set<String> SEEN = ConcurrentHashMap.newKeySet();
    private static boolean first(String what) { return SEEN.size() < 4096 && SEEN.add(what); }
    static void who(String what) {
        int uid = Binder.getCallingUid();
        if (first(what + "/" + uid)) D.log("broker: " + what + " from uid " + uid + " pid " + Binder.getCallingPid());
        Thread t = Thread.currentThread();
        if (first("thread/" + t.getId())) D.log("broker: serving thread " + t.getId() + " " + t.getName() + " (first call " + what + " uid " + uid + ")");
    }

    static RuntimeException unimplemented(Binder stub, int code) {
        String n;
        try { n = (String) stub.getClass().getMethod("getTransactionName", int.class).invoke(stub, code); }
        catch (ReflectiveOperationException e) { n = String.valueOf(code); }
        String what = stub.getClass().getSuperclass().getEnclosingClass().getSimpleName() + "." + n;
        if (first("unimpl/" + what)) D.log("broker: UNIMPLEMENTED " + what);
        return new UnsupportedOperationException("ahl broker: " + what + " not implemented");
    }

    static class Sm extends android.os.IServiceManager.Stub {
        /** The caller of the service manager. On a device it is a process of its own; here another process' call arrives as a transaction (onTransact) while this process' own code calls the method directly, so the caller is told apart by this flag. */
        private static final ThreadLocal<int[]> REMOTE = ThreadLocal.withInitial(() -> new int[1]);
        static int callerUid() { return REMOTE.get()[0] > 0 ? Binder.getCallingUid() : Process.SYSTEM_UID; }
        static int callerPid() { return REMOTE.get()[0] > 0 ? Binder.getCallingPid() : Process.myPid(); }
        @Override public boolean onTransact(int code, android.os.Parcel d, android.os.Parcel r, int f) throws android.os.RemoteException {
            int[] n = REMOTE.get();
            n[0]++;
            try { return super.onTransact(code, d, r, f); } catch (AbstractMethodError e) { throw unimplemented(this, code); }
            finally { n[0]--; }
        }
        /** AHL's own services, which AOSP's policy does not know: the thread priority service for every app process (isolated ones too), the starter's settings for apps (AppConfig checks its callers itself); the others (ahl.desktop) for the system only. */
        static final Map<String, Boolean> OWN_FOR_ISOLATED = Map.of("ahl.thread_priority", true, "ahl.app_config", false);
        /** AHL's service ahl.bluetooth, the way to the desktop's BlueZ: for the Bluetooth stack app alone (the Bluetooth uid); the service checks its callers' uid itself as well. */
        static final String BLUETOOTH_HELPER = "ahl.bluetooth";
        /** servicemanager's isValidServiceName: no service has another name */
        private static boolean validName(String n) {
            if (n == null || n.isEmpty() || n.length() > 127) return false;
            for (int i = 0; i < n.length(); i++) {
                char c = n.charAt(i);
                if (!(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '_' || c == '-' || c == '.' || c == '/')) return false;
            }
            return true;
        }
        /** servicemanager's Access::canFind for the caller. The system's uids find every service (a named deviation: no domain per native service); an app's process is checked by its SELinux context (appContext) against the service's in service_contexts. */
        static boolean canFind(String n) {
            if (!validName(n)) return false;
            int uid = callerUid();
            if (n.equals(BLUETOOTH_HELPER)) return UserHandle.getAppId(uid) == Process.BLUETOOTH_UID;
            if (UserHandle.getAppId(uid) < Process.FIRST_APPLICATION_UID) return true;
            Boolean own = OWN_FOR_ISOLATED.get(n);
            if (own != null) return own || !Process.isIsolated(uid);
            if (n.startsWith("ahl.")) return false;
            String ctx = appContext(uid);
            boolean r = Rpc.mayFind(ctx, n);
            if (!r && first("denied/" + n + "/" + uid)) D.warn("broker: servicemanager: uid " + uid + " (" + ctx + ") may not find " + n);
            return r;
        }
        public IBinder getService(String n) { who("servicemanager.getService"); return canFind(n) ? serviceOrStart(n) : null; }
        static IBinder serviceOrStart(String n) {
            if (n.equals(android.content.Context.MIDI_SERVICE) && UserHandle.getAppId(callerUid()) >= Process.FIRST_APPLICATION_UID) {
                int pid = callerPid();
                long id = Binder.clearCallingIdentity();
                try { DesktopMidi.wanted(pid); } finally { Binder.restoreCallingIdentity(id); }
            }
            String card = n.equals(Hals.ALLOCATOR) ? SystemZygote.AppZygote.cardOf(callerUid()) : null;
            if (card != null) return Hals.allocator(card);
            IBinder b = service(n);
            if (b == null && Hals.declared(n)) Hals.start(n);
            else if (b == null) Hals.startLazy(n);
            return b;
        }
        public IBinder checkService(String n) { return getService(n); }
        public android.os.Service getService2(String n) {
            who("servicemanager.getService2");
            IBinder b = canFind(n) ? serviceOrStart(n) : null;
            if (b == null && first("nosvc/" + n)) D.log("broker: no service " + n);
            android.os.ServiceWithMetadata w = new android.os.ServiceWithMetadata();
            w.service = b;
            return android.os.Service.serviceWithMetadata(w);
        }
        public android.os.Service checkService2(String n) { return getService2(n); }
        public void addService(String n, IBinder b, boolean iso, int prio) {
            if (callerPid() == Process.myPid()) OWN.add(n);
            else if (OWN.contains(n) || LAZY.containsKey(n)) {   // (on a device the policy gives each service one domain)
                D.warn("broker: service " + n + " not replaced from uid " + callerUid() + " pid " + callerPid() + ": the broker's own");
                throw new SecurityException("addService " + n + " not allowed for uid " + callerUid());
            }
            if (Hals.add(n, b)) { Rpc.serviceAdded(n, b); return; }
            // the system services of this process and the system's native processes (uid 1000, native services' own uids: keystore2) add theirs, as on a device
            if (callerPid() == Process.myPid() || callerUid() == Process.SYSTEM_UID || Hals.nativeUid(callerUid())) {
                // servicemanager's binderDied: a dead process' service is not handed out any more (its next process adds it again)
                if (callerPid() == Process.myPid()) SERVICES.put(n, b);
                else if (!Hals.addRemote(n, b, "broker: service ")) return;
                Rpc.serviceAdded(n, b); Hals.notifyAdded(n, b); return;
            }
            // the phone process (uid radio) adds the telephony services, the NFC app (uid nfc) the service nfc, as servicemanager lets their domains add them: AOSP's policy decides
            int app = UserHandle.getAppId(callerUid());
            if ((app == Process.PHONE_UID || app == Process.NFC_UID) && Rpc.mayAdd(context(app), n)) {
                if (!Hals.addRemote(n, b, "broker: service ")) return;
                Rpc.serviceAdded(n, b); Hals.notifyAdded(n, b); return;
            }
            D.warn("broker: service " + n + " not added from uid " + callerUid() + " pid " + callerPid() + ": no process of the system");
            throw new SecurityException("addService not allowed for uid " + callerUid());
        }
        /** servicemanager's canAddService as far as addService above has it: no app adds a service; which system process added the one named is checked by its pid (ClientCallbacks). */
        private static void mayAdd() {
            if (UserHandle.getAppId(callerUid()) >= Process.FIRST_APPLICATION_UID) throw new SecurityException("SELinux denied for service.");
        }
        public void registerClientCallback(String n, IBinder b, android.os.IClientCallback c) {
            Objects.requireNonNull(c, "Callback null."); mayAdd(); ClientCallbacks.register(n, b, c);
        }
        public void tryUnregisterService(String n, IBinder b) { Objects.requireNonNull(b, "Null service."); mayAdd(); ClientCallbacks.tryUnregister(n, b); }
        public String[] listServices(int prio) { Set<String> s = new TreeSet<>(SERVICES.keySet()); s.addAll(LAZY.keySet()); s.addAll(ClientCallbacks.names()); s.removeIf(n -> !canFind(n)); return s.toArray(new String[0]); }
        private static void mayFind(String n) { if (!canFind(n)) throw new SecurityException("SELinux"); }
        public boolean isDeclared(String n) { mayFind(n); return Hals.declaredAnywhere(n); }
        public String[] getDeclaredInstances(String iface) {
            List<String> r = new ArrayList<>(Hals.declaredInstances(iface));
            return r.stream().filter(i -> canFind(iface + "/" + i)).toArray(String[]::new);
        }
        public String updatableViaApex(String n) { mayFind(n); return null; }
        public String[] getUpdatableNames(String apex) { return new String[0]; }
        public android.os.ConnectionInfo getConnectionInfo(String n) { mayFind(n); return null; }
        public void registerForNotifications(String n, android.os.IServiceCallback c) {
            mayFind(n);
            if (Process.isIsolated(callerUid())) throw new SecurityException("isolated app");
            Objects.requireNonNull(c, "Null callback");
            String card = n.equals(Hals.ALLOCATOR) ? SystemZygote.AppZygote.cardOf(callerUid()) : null;
            if (card != null) {   // (never the world's, whose buffers its card may not take)
                IBinder its = Hals.allocator(card);
                if (its != null) try { c.onRegistration(n, its); } catch (android.os.RemoteException e) { }   // (the app is gone)
                return;
            }
            Hals.registerForNotifications(n, c);
        }
        public void unregisterForNotifications(String n, android.os.IServiceCallback c) {
            mayFind(n); Objects.requireNonNull(c, "Null callback"); Hals.unregisterForNotifications(n, c);
        }
        public android.os.ServiceDebugInfo[] getServiceDebugInfo() {
            List<android.os.ServiceDebugInfo> r = new ArrayList<>();
            for (String n : listServices(0)) {
                android.os.ServiceDebugInfo i = new android.os.ServiceDebugInfo();
                i.name = n; i.debugPid = Hals.pid(n, Process.myPid()); r.add(i);
            }
            return r.toArray(new android.os.ServiceDebugInfo[0]);
        }
    }

    /** The uid the kernel has for pid, -1 if there is no such process. */
    private static int kernelUid(int pid) {
        long[] uid = {-1};
        Process.readProcLines("/proc/" + pid + "/status", new String[] {"Uid:"}, uid);
        return (int) uid[0];
    }

    /** The SELinux context of a process the system zygote forks for uid, or of the shell, as seapp_contexts gives it. Null for a system uid without an app here: a service that decides by the context (keystore2) refuses it. */
    static String context(int uid) {
        switch (UserHandle.getAppId(uid)) {
            case Process.SYSTEM_UID: return "u:r:system_app:s0";
            case Process.PHONE_UID: return "u:r:radio:s0";
            case Process.BLUETOOTH_UID: return "u:r:bluetooth:s0";
            case Process.NFC_UID: return "u:r:nfc:s0";
            case Process.SHELL_UID: return "u:r:shell:s0";
            case Process.SHARED_RELRO_UID: return "u:r:shared_relro:s0:" + levelsOfApp(Process.SHARED_RELRO_UID, UserHandle.getUserId(uid));
            default: return UserHandle.getAppId(uid) >= Process.FIRST_APPLICATION_UID ? appContext(uid) : null;
        }
    }

    /** The SELinux context of an app's process as seapp_contexts gives it (levels as libselinux android_seapp.c computes them): isolated_app, platform_app and priv_app (levelFrom=user), else untrusted_app (levelFrom=all). */
    static String appContext(int uid) {
        int user = UserHandle.getUserId(uid);
        if (Process.isIsolated(uid)) return "u:r:isolated_app:s0:" + levelsOfUser(user);
        String domain = appDomain(uid);
        if (domain != null) return "u:r:" + domain + ":s0:" + levelsOfUser(user);
        return "u:r:untrusted_app:s0:" + levelsOfApp(UserHandle.getAppId(uid) - Process.FIRST_APPLICATION_UID, user);
    }

    private static String levelsOfUser(int user) { return "c" + (512 + (user & 0xff)) + ",c" + (768 + ((user >> 8) & 0xff)); }
    private static String levelsOfApp(int app, int user) { return "c" + (app & 0xff) + ",c" + (256 + ((app >> 8) & 0xff)) + "," + levelsOfUser(user); }

    /** The domain seapp_contexts gives the uid's apps where it is not untrusted_app: platform_app for the platform's key, priv_app for a privileged one; null: untrusted_app. */
    static String appDomain(int uid) {
        long id = Binder.clearCallingIdentity();
        try {
            android.content.pm.PackageManager pm = SystemServices.ctx.getPackageManager();
            String[] names = pm.getPackagesForUid(uid);
            if (names == null) return null;
            String r = null;
            for (String n : names) {
                android.content.pm.ApplicationInfo ai = pm.getApplicationInfo(n, 0);
                if (ai.isSignedWithPlatformKey()) return "platform_app";
                if (ai.isPrivilegedApp()) r = "priv_app";
            }
            return r;
        } catch (android.content.pm.PackageManager.NameNotFoundException e) { return null; }
        finally { Binder.restoreCallingIdentity(id); }
    }

    static Sm sm; static String sockDir;
    static final String SHELL = System.getenv("AHL_SHELL") + "/broker.sock";
    private static final java.util.concurrent.CountDownLatch SERVES = new java.util.concurrent.CountDownLatch(1);
    /** The service manager of the shell's socket: a call waits until the world serves. */
    private static final class ShellSm extends Sm {
        @Override public boolean onTransact(int code, android.os.Parcel d, android.os.Parcel r, int f) throws android.os.RemoteException {
            try { SERVES.await(); } catch (InterruptedException e) { throw new IllegalStateException(e); }
            return super.onTransact(code, d, r, f);
        }
    }

    static void serveUid(int uid) throws java.io.IOException { serveAt(sockDir + "/" + uid + ".sock", uid, uid, context(uid)); }
    static void stopUid(int uid) { Rpc.stop(sockDir + "/" + uid + ".sock"); }

    /** A socket for the uid (an isolated one: in its app's zygote directory), listening when this returns; sandbox: the app uid of its zygote, 0 for none; context: the SELinux context of its processes, null: none (Rpc.serve). */
    static void serveAt(String path, int uid, int sandbox, String context) throws java.io.IOException { serveAt(path, sm, uid, sandbox, context); }
    static void serveAt(String path, Sm root, int uid, int sandbox, String context) throws java.io.IOException {
        Rpc.stop(path);
        Files.deleteIfExists(Paths.get(path));
        if (!Rpc.serve(path, root, uid, sandbox, context)) throw new java.io.IOException("cannot listen on " + path);
    }

    /** ro.ahl.fs_verity: whether the file system of /data/app has fs-verity (XFS has none), tried once at boot; VerityUtils.isFsVeritySupported asks it. */
    private static void reportFsVerity() {
        java.nio.file.Path p = Paths.get("/data/app/.fs-verity-probe");
        boolean has = false;
        try {
            Files.deleteIfExists(p);
            Files.write(p, new byte[1]);
            com.android.internal.security.VerityUtils.setUpFsverity(p.toString());
            has = true;
        } catch (java.io.IOException e) { D.log("broker: " + e.getMessage()); }
        try { Files.deleteIfExists(p); } catch (java.io.IOException e) { D.warn("broker: " + e); }
        android.os.SystemProperties.set("ro.ahl.fs_verity", String.valueOf(has));
        D.log("broker: fs-verity of the apps' file system: " + has);
    }

    /** usage: broker SOCKDIR (SOCKDIR gets UID.sock per app and shell.sock). AOSP's system services unchanged, started in SystemServer's order with this process' service manager; then the shell's socket. */
    static void run(String sockDir, long t0) throws Throwable {
        // as SystemServer.run: the system's services have dalvik.vm.heapsize, not an app's dalvik.vm.heapgrowthlimit
        Class<?> vm = Class.forName("dalvik.system.VMRuntime");
        vm.getMethod("clearGrowthLimit").invoke(vm.getMethod("getRuntime").invoke(null));
        AppConfig.logs(true);
        sm = new Sm(); Broker.sockDir = sockDir;
        DesktopTray.early();
        own("apexservice", new ApexService("/apex/apex-info-list.xml"));
        own("ahl.audio_devices", new AudioDevices());
        // an app thread's priority the kernel refuses (setpriority of libahl_d_rt asks here): libahl_d_prio's ahl_raise keeps it without effect; without the service HandlerThread.run throws in the app
        LAZY.put("ahl.thread_priority", Priority::new);
        LAZY.put("ahl.app_config", AppConfig.Service::new);
        // the shared storage's FUSE mounts, before the first sandbox
        StorageProgram.start();
        AppNet.start();
        D.brokerSm = sm;
        D.setServiceManager(sm);
        Rpc.setServiceManager(sm);
        SystemZygote.reportProtection();
        ProcessMemory.reportHeaps();
        reportFsVerity();
        // the kernel reports the uid of a process' sandbox, not the one it was started for: Process.getUidForPid takes the broker's record of the start (Rpc.uidOf);
        // one without a record, this process above all, is the system's if it has the desktop user's uid, as this one
        final int kernelUid = kernelUid(Process.myPid());
        android.os.Process.setRecordedUidOfPid(pid -> { int u = Rpc.uidOf(pid); return u < 0 && kernelUid(pid) == kernelUid ? Process.myUid() : u; });
        Hals.serveControl();
        // the shell's socket is there from here on: the command that started the world makes its sandbox and its VM ready while the services start
        serveAt(sockDir + "/shell.sock", new ShellSm(), Process.SHELL_UID, 0, context(Process.SHELL_UID));
        Files.deleteIfExists(Paths.get(SHELL));
        Files.createLink(Paths.get(SHELL), Paths.get(sockDir + "/shell.sock"));
        SystemServices.boot(System.getenv("AHL_B") + "/system-services.txt");
        // a CTS test world's run-as (tests/cts/broker), a dex of the tree's test part
        if (Jdwp.ADBD != null) Class.forName("ahl.RunAs").getDeclaredMethod("serve").invoke(null);
        SERVES.countDown();
        Commands.serve();
        D.warn("broker: serving " + sockDir + " broker pid " + Process.myPid() + " uid " + Process.myUid() + " rss_kb=" + D.rssKb()
                + " heap_mb=" + (Runtime.getRuntime().maxMemory() >> 20) + " ready " + D.ms(t0) + " ms");
        Performance.ready();
        Reserve.ready();
        AppLogs.start();
        PackageEvents.start(SystemServices.ctx);
        DesktopOpen.clean();
        EndedStarts.watch(SystemServices.ams);
        try { AppEnds.start(SystemServices.ctx); } catch (android.os.RemoteException e) { D.warn("broker: app ends: " + e); }
        try { Recording.start(); } catch (android.os.RemoteException e) { D.warn("broker: recordings: " + e); }
        try { DeviceLife.start(); } catch (android.os.RemoteException e) { D.warn("broker: life: " + e); }
        SystemServices.watched();
        // SystemServer's main looper. A named deviation: an exception there is logged and the looper goes on (system_server would end); AlarmManagerService's fallback without kernel alarm timers threw there, the guard stays
        for (;;) try {
            android.os.Looper.loop();
            throw new IllegalStateException("main looper ended");
        } catch (RuntimeException e) { D.warn("broker: main looper: " + android.util.Log.getStackTraceString(e)); }
    }

}

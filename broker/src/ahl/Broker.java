package ahl;

import android.os.Binder;
import android.os.IBinder;
import android.os.Process;
import android.os.UserHandle;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;

/**
 * The broker: the process of AOSP's unchanged system services (SystemServices) and their service manager.
 * One RPC binder socket per app uid (bound into that app's sandbox only, ahl.SystemZygote), one per native service
 * (ahl.Hals) and one for the shell (uid 2000); libbinder gives every call the caller's identity, so
 * Binder.getCallingUid/Pid and clearCallingIdentity behave as with kernel binder.
 */
final class Broker {
    static final Map<String, IBinder> SERVICES = new ConcurrentHashMap<>();
    /** AHL's own services, made when they are first looked up; a supplier that fails: "no such service". */
    static final Map<String, java.util.function.Supplier<IBinder>> LAZY = new ConcurrentHashMap<>();
    static IBinder service(String n) {
        IBinder b = SERVICES.get(n);
        java.util.function.Supplier<IBinder> s = b == null ? LAZY.get(n) : null;
        if (s == null) return b != null ? b : ClientCallbacks.get(n);   // or one kept by its client callbacks (a lazy service)
        long id = Binder.clearCallingIdentity();
        try {
            synchronized (s) {
                b = SERVICES.get(n);
                if (b != null || LAZY.get(n) != s) return b;   // made, or failed, meanwhile
                try { b = s.get(); }
                catch (Throwable e) { D.warn("broker: no service " + n + ": " + android.util.Log.getStackTraceString(e)); LAZY.remove(n); }
                if (b != null) { SERVICES.put(n, b); D.log("broker: service " + n + " created"); }
                return b;
            }
        } finally { Binder.restoreCallingIdentity(id); }
    }
    static final Set<String> SEEN = ConcurrentHashMap.newKeySet();
    /** Logs the first call of each kind per caller uid, and every new serving thread. */
    static void who(String what) {
        int uid = Binder.getCallingUid();
        if (SEEN.add(what + "/" + uid)) D.log("broker: " + what + " from uid " + uid + " pid " + Binder.getCallingPid());
        Thread t = Thread.currentThread();
        if (SEEN.add("thread/" + t.getId())) D.log("broker: serving thread " + t.getId() + " " + t.getName() + " (first call " + what + " uid " + uid + ")");
    }

    /** Called for AIDL methods this broker does not implement (AbstractMethodError): logged once, caller gets an exception. */
    static RuntimeException unimplemented(Binder stub, int code) {
        String n;
        try { n = (String) stub.getClass().getMethod("getTransactionName", int.class).invoke(stub, code); }
        catch (ReflectiveOperationException e) { n = String.valueOf(code); }
        String what = stub.getClass().getSuperclass().getEnclosingClass().getSimpleName() + "." + n;
        if (SEEN.add("unimpl/" + what)) D.log("broker: UNIMPLEMENTED " + what);
        return new UnsupportedOperationException("ahl broker: " + what + " not implemented");
    }

    static final class Sm extends android.os.IServiceManager.Stub {
        /** The caller of the service manager. On a device it is a process of its own: whatever identity a thread of
         *  system_server holds while it serves an app (Binder.getCallingUid in that call), its lookup reaches servicemanager
         *  as system_server's. Here another process' call arrives as a transaction (onTransact: an RPC session), this
         *  process' own code calls the methods (ServiceManager.sServiceManager, RpcLoader's InProcessServiceManager);
         *  REMOTE counts the transactions the thread serves here. A call of this process is the system's (system_server:
         *  uid 1000), a transaction's the identity libbinder gives it (cleared within: this process') */
        private static final ThreadLocal<int[]> REMOTE = ThreadLocal.withInitial(() -> new int[1]);
        static int callerUid() { return REMOTE.get()[0] > 0 ? Binder.getCallingUid() : Process.SYSTEM_UID; }
        static int callerPid() { return REMOTE.get()[0] > 0 ? Binder.getCallingPid() : Process.myPid(); }
        @Override public boolean onTransact(int code, android.os.Parcel d, android.os.Parcel r, int f) throws android.os.RemoteException {
            int[] n = REMOTE.get();
            n[0]++;
            try { return super.onTransact(code, d, r, f); } catch (AbstractMethodError e) { throw unimplemented(this, code); }
            finally { n[0]--; }
        }
        /** AHL's own services, which AOSP's policy does not know (on a device the product's policy would give them a type):
         *  the thread priority service for every process of an app, isolated ones too (libahl_d_rt: setpriority), the starter's
         *  settings for apps (AppConfig checks its callers itself), the shared storage by path for apps (Storage, AHL 8.3 §15);
         *  the others (ahl.desktop) for the system only. */
        static final Map<String, Boolean> OWN_FOR_ISOLATED = Map.of("ahl.thread_priority", true, "ahl.app_config", false, Storage.NAME, false);
        /** AHL's service ahl.bluetooth (aosp/vendor/ahl/hal/bluetooth), the way to the desktop's BlueZ: for the Bluetooth stack
         *  app alone (the Bluetooth uid), no other process of the system or of an app finds it; the service checks its
         *  callers' uid itself as well. */
        static final String BLUETOOTH_HELPER = "ahl.bluetooth";
        /** the SELinux context of the uid radio's processes (seapp_contexts: user=radio domain=radio) */
        static final String RADIO_CONTEXT = "u:r:radio:s0";
        /** the SELinux context of the uid system's apps (seapp_contexts: user=system seinfo=platform domain=system_app) */
        static final String SYSTEM_APP_CONTEXT = "u:r:system_app:s0";
        /** servicemanager's Access::canFind for the caller (callerUid). The system's uids (system_server, the native services, the
         *  shell) find every service: their domains are not modelled here (a named deviation: no domain per native service).
         *  An app's process is checked as servicemanager checks it: its SELinux context (appContext) against the service's in
         *  service_contexts, by AOSP's compiled policy (AHL 8.3 §6.2). */
        static boolean canFind(String n) {
            int uid = callerUid();
            if (n.equals(BLUETOOTH_HELPER)) return UserHandle.getAppId(uid) == Process.BLUETOOTH_UID;
            if (UserHandle.getAppId(uid) < Process.FIRST_APPLICATION_UID) return true;
            Boolean own = OWN_FOR_ISOLATED.get(n);
            if (own != null) return own || !Process.isIsolated(uid);
            if (n.startsWith("ahl.")) return false;
            String ctx = appContext(uid);
            boolean r = Rpc.mayFind(ctx, n);
            if (!r && SEEN.add("denied/" + n + "/" + uid)) D.warn("broker: servicemanager: uid " + uid + " (" + ctx + ") may not find " + n);
            return r;
        }
        public IBinder getService(String n) { who("servicemanager.getService"); return canFind(n) ? serviceOrStart(n) : null; }
        /** a declared HAL instance not added yet: its process starts (servicemanager's tryStartService), null meanwhile */
        static IBinder serviceOrStart(String n) {
            IBinder b = service(n);
            if (b == null && Hals.declared(n)) Hals.start(n);
            else if (b == null) Hals.startLazy(n);   // a lazy native service (artd)
            return b;
        }
        public IBinder checkService(String n) { return getService(n); }
        public android.os.Service getService2(String n) {
            who("servicemanager.getService2");
            IBinder b = canFind(n) ? serviceOrStart(n) : null;
            if (b == null && SEEN.add("nosvc/" + n)) D.log("broker: no service " + n);
            android.os.ServiceWithMetadata w = new android.os.ServiceWithMetadata();
            w.service = b; // null = not found, as servicemanager answers
            return android.os.Service.serviceWithMetadata(w);
        }
        public android.os.Service checkService2(String n) { return getService2(n); }
        public void addService(String n, IBinder b, boolean iso, int prio) {
            if (Hals.add(n, b)) { Rpc.serviceAdded(n, b); return; }   // a HAL process' declared instance
            // the system services of this process (SystemServices.boot) and the system's native processes (uid 1000, and the
            // native services' own uids: keystore2) add theirs, as on a device (servicemanager: the SELinux contexts of
            // system_server and the native services)
            if (callerPid() == Process.myPid() || callerUid() == Process.SYSTEM_UID || Hals.nativeUid(callerUid())) {
                // servicemanager's binderDied: a dead process' service is not handed out any more (its next process adds it again)
                if (callerPid() == Process.myPid()) SERVICES.put(n, b);
                else if (!Hals.addRemote(n, b, "broker: service ")) return;
                Rpc.serviceAdded(n, b); Hals.notifyAdded(n, b); return;
            }
            // the phone process (com.android.phone, uid radio) adds the telephony services (phone, isub, iphonesubinfo ...),
            // as servicemanager lets the domain radio add them, which seapp_contexts gives the uid radio: AOSP's policy decides
            if (UserHandle.getAppId(callerUid()) == Process.PHONE_UID && Rpc.mayAdd(RADIO_CONTEXT, n)) {
                if (!Hals.addRemote(n, b, "broker: service ")) return;
                Rpc.serviceAdded(n, b); Hals.notifyAdded(n, b); return;
            }
            D.warn("broker: service " + n + " not added from uid " + callerUid() + " pid " + callerPid() + ": no process of the system");
            throw new SecurityException("addService not allowed for uid " + callerUid()); // servicemanager: SELinux denies apps
        }
        /** servicemanager's canAddService as far as addService above has it: no app adds a service. Which of the system's
         *  processes added the one named is checked by its pid (ClientCallbacks). */
        private static void mayAdd() {
            if (UserHandle.getAppId(callerUid()) >= Process.FIRST_APPLICATION_UID) throw new SecurityException("SELinux denied for service.");
        }
        /** a lazy service (LazyServiceRegistrar: ART's artd) hears whether it has clients, and unregisters before it exits */
        public void registerClientCallback(String n, IBinder b, android.os.IClientCallback c) {
            Objects.requireNonNull(c, "Callback null."); mayAdd(); ClientCallbacks.register(n, b, c);
        }
        public void tryUnregisterService(String n, IBinder b) { Objects.requireNonNull(b, "Null service."); mayAdd(); ClientCallbacks.tryUnregister(n, b); }
        public String[] listServices(int prio) { Set<String> s = new TreeSet<>(SERVICES.keySet()); s.addAll(LAZY.keySet()); s.addAll(ClientCallbacks.names()); s.removeIf(n -> !canFind(n)); return s.toArray(new String[0]); }
        // as servicemanager (ServiceManager.cpp): what the caller may not find is refused (there: SELinux), a null callback too
        private static void mayFind(String n) { if (!canFind(n)) throw new SecurityException("SELinux"); }
        /** the VINTF manifests: the device's and the framework's fragments (Hals) */
        public boolean isDeclared(String n) { mayFind(n); return Hals.declaredAnywhere(n); }
        public String[] getDeclaredInstances(String iface) {
            List<String> r = new ArrayList<>(Hals.declaredInstances(iface));
            return r.stream().filter(i -> canFind(iface + "/" + i)).toArray(String[]::new);
        }
        /** no HAL instance comes from an updatable APEX; none is reached over a network (no accessor) */
        public String updatableViaApex(String n) { mayFind(n); return null; }
        public String[] getUpdatableNames(String apex) { return new String[0]; }
        public android.os.ConnectionInfo getConnectionInfo(String n) { mayFind(n); return null; }
        public void registerForNotifications(String n, android.os.IServiceCallback c) {
            mayFind(n); Objects.requireNonNull(c, "Null callback"); Hals.registerForNotifications(n, c);
        }
        public void unregisterForNotifications(String n, android.os.IServiceCallback c) {
            mayFind(n); Objects.requireNonNull(c, "Null callback"); Hals.unregisterForNotifications(n, c);
        }
        /** the services the caller may find, with the pid that serves them: this process, or the HAL process that added it */
        public android.os.ServiceDebugInfo[] getServiceDebugInfo() {
            List<android.os.ServiceDebugInfo> r = new ArrayList<>();
            for (String n : listServices(0)) {
                android.os.ServiceDebugInfo i = new android.os.ServiceDebugInfo();
                i.name = n; i.debugPid = Hals.pid(n, Process.myPid()); r.add(i);
            }
            return r.toArray(new android.os.ServiceDebugInfo[0]);
        }
    }

    /** The SELinux context of an app's process as seapp_contexts gives it (the level as libselinux' android_seapp.c computes
     *  it; frameworks-native-0016 derives the same for RPC calls, without platform_app and priv_app): isolated_app
     *  (levelFrom=user), platform_app and priv_app (appDomain, levelFrom=user), else untrusted_app (levelFrom=all). */
    static String appContext(int uid) {
        int user = UserHandle.getUserId(uid), app = UserHandle.getAppId(uid) - Process.FIRST_APPLICATION_UID;
        String level = "c" + (512 + (user & 0xff)) + ",c" + (768 + ((user >> 8) & 0xff));
        if (Process.isIsolated(uid)) return "u:r:isolated_app:s0:" + level;
        String domain = appDomain(uid);
        if (domain != null) return "u:r:" + domain + ":s0:" + level;
        return "u:r:untrusted_app:s0:c" + (app & 0xff) + ",c" + (256 + ((app >> 8) & 0xff)) + "," + level;
    }

    /** The domain seapp_contexts gives the uid's apps where it is not untrusted_app: platform_app for one signed with the
     *  platform's key (seinfo platform), priv_app for a privileged one (isPrivApp); levelFrom=user for both. Null: untrusted_app. */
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
        } catch (android.content.pm.PackageManager.NameNotFoundException e) { return null; }   // removed meanwhile
        finally { Binder.restoreCallingIdentity(id); }
    }

    static Sm sm; static String sockDir;
    /** The shell's socket where its client sees it (box.sh am: its /data), so that a client can wait for it (D.await). */
    static final String SHELL = System.getenv("AHL_SHELL") + "/broker.sock";   // layout.sh
    /** The socket of an app's uid (its zygote's sandbox), listening when this returns. */
    static void serveUid(int uid) throws java.io.IOException { serveAt(sockDir + "/" + uid + ".sock", uid, uid); }
    static void stopUid(int uid) { Rpc.stop(sockDir + "/" + uid + ".sock"); }

    /** A socket for the uid (an isolated one: in its app's zygote directory, ahl.SystemZygote), listening when this returns;
     *  sandbox: the app uid of its zygote, 0 for none (Rpc.serve). */
    static void serveAt(String path, int uid, int sandbox) throws java.io.IOException {
        Rpc.stop(path);
        Files.deleteIfExists(Paths.get(path));   // left by a broker that was killed
        if (!Rpc.serve(path, sm, uid, sandbox)) throw new java.io.IOException("cannot listen on " + path);
    }

    /** usage: broker SOCKDIR (SOCKDIR gets UID.sock per app and shell.sock). AHL draft 7.2 §4, model L: AOSP's system
     *  services unchanged, started in SystemServer's order
     *  (data/system-services.txt, SystemServices.boot) with this process' service manager; then the shell's socket. The
     *  services themselves are found by the lookups of this process too (no local stand-ins: AMS hands the binders it looks
     *  up to every app, getCommonServicesLocked). */
    static void run(String sockDir, long t0) throws Throwable {
        AppConfig.logs(true);   // the starter's «Verbose logs», before anything is logged
        sm = new Sm(); Broker.sockDir = sockDir;
        SERVICES.put("apexservice", new ApexService("/apex/apex-info-list.xml"));
        // the audio HAL's report of the desktop's audio devices that come and go (AudioDevices), before it starts
        SERVICES.put("ahl.audio_devices", new AudioDevices());
        // an app thread's priority the kernel refuses (its setpriority, jni/ahlprio.c, asks here): libahl_d_prio's ahl_raise
        // keeps it without effect (draft 7.2 §5); without the service HandlerThread.run throws in the app
        LAZY.put("ahl.thread_priority", Priority::new);
        // the starter's settings of an app, behind the provider of the system package AhlAppConfig
        LAZY.put("ahl.app_config", AppConfig.Service::new);
        // the shared storage by path (AHL 8.3 §15): MediaProvider's FUSE daemon with the caller's identity
        LAZY.put(Storage.NAME, Storage::new);
        D.setServiceManager(sm);
        Rpc.setServiceManager(sm);   // and for its native code (InProcessServiceManager: no Parcel within the process)
        SystemZygote.reportProtection();   // before any app's process
        ProcessMemory.reportHeaps();
        // the kernel reports the uid of a process' sandbox, not the one it was started for: Process.getUidForPid (AMS:
        // ContentProviderHelper.isProcessAliveLocked, a provider's process still the one of its record; SchedulingPolicyService
        // on a device: a thread of audioserver) takes the broker's record of the start (Rpc.uidOf: the zygote's forks of app
        // processes, the socket a native service was started with), from before the native services start
        android.os.Process.setRecordedUidOfPid(Rpc::uidOf);
        Hals.serveControl();   // init's control messages, before the native services start
        SystemServices.boot(System.getenv("AHL_B") + "/system-services.txt");
        serveAt(sockDir + "/shell.sock", Process.SHELL_UID, 0);
        Files.deleteIfExists(Paths.get(SHELL));
        Files.createLink(Paths.get(SHELL), Paths.get(sockDir + "/shell.sock"));
        D.warn("broker: serving " + sockDir + " broker pid " + Process.myPid() + " uid " + Process.myUid() + " rss_kb=" + D.rssKb()
                + " ready " + D.ms(t0) + " ms");
        AppLogs.start();
        PackageEvents.start(SystemServices.ctx);
        try { AppEnds.start(SystemServices.ctx); } catch (android.os.RemoteException e) { D.warn("broker: app ends: " + e); }
        try { Recording.start(); } catch (android.os.RemoteException e) { D.warn("broker: recordings: " + e); }
        DeviceLife.start();
        // SystemServer's main looper. A named deviation: an exception there is logged and the looper goes on (system_server
        // would end). AlarmManagerService's fallback without the kernel's alarm timers threw there (AlarmManagerService.java:4682,
        // probe P6e f30); the timers are there since (jni/alarm_device.c), the guard stays
        for (;;) try {
            android.os.Looper.loop();
            throw new IllegalStateException("main looper ended");
        } catch (RuntimeException e) { D.warn("broker: main looper: " + android.util.Log.getStackTraceString(e)); }
    }

}

package ahl;

import android.os.Binder;
import android.os.IBinder;
import android.os.IServiceCallback;
import java.io.File;
import java.nio.file.Files;
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;

/**
 * The Android world's native HAL processes: unchanged AOSP HALs of the x86_64 device build (bionic), run as init and
 * servicemanager run them on a device. The device build's files are the device world itself (/system, /vendor, /apex:
 * broker/device-world.sh, components/device.sh), whose HALs include glibc programs of its host/ part (the audio HAL on
 * PipeWire: box.sh hal).
 * <ul>
 * <li>declared: the instances of the VINTF manifest fragments in vendor/etc/vintf/manifest (servicemanager's isDeclared),
 *     AIDL ones and native ones (passthrough libraries: openDeclaredPassthroughHal, the gralloc mapper);
 * <li>started: the init services of class early_hal and hal in vendor/etc/init/*.rc, all of them when an instance is first
 *     asked for (init's class_start early_hal and hal at boot, here on first need), each in a sandbox of its own as the rc
 *     file's user (box.sh hal), one of the group graphics with a render server of its own instead of /dev/dri;
 * <li>reached: a HAL process finds this broker's service manager at /dev/socket/rpc_servicemanager (libbinder without
 *     kernel binder), a socket of its own on which every call has its uid; it may add only declared instances, and only
 *     those of HAL processes with its uid (servicemanager's SELinux check on add).
 * <li>restarted: a service that exits and is not oneshot starts again, and its "onrestart restart NAME" commands restart
 *     the services they name (init's Service::Reap and Restart): audioserver and the audio HALs restart each other, as
 *     audioserver.rc and the HALs' rc files say.
 * </ul>
 * The property area the HAL processes read is made once before the first of them starts (box.sh properties): the device
 * build's build.prop files and servicemanager.ready (this broker is their service manager).
 */
final class Hals {
    /** uids of the rc files' users (system/core/libcutils/include/private/android_filesystem_config.h) */
    private static final Map<String, Integer> AID = Map.ofEntries(Map.entry("system", 1000), Map.entry("media", 1013), Map.entry("keystore", 1017),
            Map.entry("mediaex", 1040), Map.entry("audioserver", 1041), Map.entry("mediacodec", 1046), Map.entry("cameraserver", 1047),
            Map.entry("gps", 1021), Map.entry("radio", 1001), Map.entry("lmkd", 1069), Map.entry("gpu_service", 1072), Map.entry("artd", 1082), Map.entry("nobody", 9999));
    /** What of /data a service's domain uses on a device that its rc file does not name (system/sepolicy), by service:
     *  idmap2d writes the overlays' idmaps to /data/resource-cache, which init.rc makes for it (mkdir 0771 system system;
     *  idmap.te: resource_cache_data_file), and reads the overlays and their targets installed in /data/app (apk_data_file) */
    private static final Map<String, String> DATA = Map.of("idmap2d", "/data/resource-cache /data/app");

    private static final class Rc {
        final String name; final List<String> argv; final int uid;
        String aidl;       // "interface aidl NAME": a lazy service, started when NAME is asked for
        boolean allData;   // "capabilities DAC_OVERRIDE": init lets it reach all of /data (artd)
        boolean chown;     // "capabilities CHOWN": it may give files to other uids (artd: compiled code); here without effect (box.sh hal)
        boolean kill;      // "capabilities KILL": it may signal the processes of every uid (lmkd); here its sandbox has the world's processes (box.sh hal)
        boolean gpu;       // "group ... graphics": the GPU's group on a device (ueventd: /dev/dri); here a render server of its own (box.sh hal)
        boolean net;       // "group ... inet": sockets of the internet on a device (paranoid networking); here the network (box.sh hal)
        String sockets = "";   // "socket NAME TYPE PERM ...": init's sockets of the service at /dev/socket/NAME, as NAME:TYPE:PERM (box.sh hal)
        boolean oneshot;   // "oneshot": not started again when it exits
        List<String> onrestart = List.of();   // "onrestart restart NAME": the services restarted with it
        boolean display;   // the composer: the display hardware a device gives it (/dev/dri) is the desktop here (box.sh hal: Wayland)
        boolean vaapi;     // the Codec2 HAL of AHL: started through its VA-API helper (box.sh hal), the GPU's side
        boolean camera;    // AOSP's external camera HAL: started through the camera helper (box.sh hal), the side of the desktop's cameras
        boolean sensors;   // AOSP's sensors multi-HAL: started through the sensors helper (box.sh hal), the side of the desktop's sensors
        boolean bluetooth; // AHL's service ahl.bluetooth: started through the Bluetooth helper (box.sh hal), the side of the desktop's BlueZ
        boolean location;  // AHL's GNSS HAL: started through the location helper (box.sh hal), the side of the desktop's location
        boolean modem;     // AHL's radio HAL: started through the modem helper (box.sh hal), the side of the desktop's ModemManager
        boolean fprint;    // AHL's fingerprint HAL: started through the fingerprint helper (box.sh hal), the side of the desktop's fprintd
        String seclabel;   // "seclabel CONTEXT": its SELinux domain; without it the policy's transition from init's (domain())
        Process process;
        long started;         // SystemClock.uptimeMillis() of its last start
        boolean restarting;   // exited, its next start is due (init's SVC_RESTARTING)
        boolean restart;      // killed by a restart command: it starts again even if oneshot (init's SVC_RESTART)
        boolean stopped;      // ended by ctl.stop: not started again until ctl.start (init's SVC_DISABLED)
        boolean failed;       // exited too often (FATAL_CRASH_*): not started again in this world
        final ArrayDeque<Long> exits = new ArrayDeque<>();   // uptimeMillis of its exits within FATAL_CRASH_WINDOW_MS
        Rc(String name, List<String> argv, int uid) { this.name = name; this.argv = argv; this.uid = uid; }
    }
    /** the device build's composer3 service (device/generic/goldfish hals/hwc3/hwc3.rc): AHL's Wayland bridge (AHL draft 7.2 §8) */
    private static final String COMPOSER = "vendor.hwcomposer-3";
    private static final String CODEC2 = "vendor.media.c2-ahl";   // aosp/vendor/ahl/hal/codec2/ahl_codec2_hal.rc
    /** AOSP's external camera HAL (hardware/interfaces/camera/provider/default/android.hardware.camera.provider-V1-external-service.rc) */
    private static final String CAMERA = "vendor.camera.provider-ext";
    /** AOSP's sensors multi-HAL (hardware/interfaces/sensors/aidl/multihal/android.hardware.sensors-service-multihal.rc) */
    private static final String SENSORS = "vendor.sensors-hal-multihal";
    /** AHL's service ahl.bluetooth of the Bluetooth stack app (aosp/vendor/ahl/hal/bluetooth/ahl_bluetooth_service.rc) */
    private static final String BLUETOOTH = "ahl_bluetooth";
    /** AHL's GNSS HAL (aosp/vendor/ahl/hal/gnss/ahl_gnss.rc) */
    private static final String GNSS = "vendor.gnss-ahl";
    /** AHL's radio HAL (aosp/vendor/ahl/hal/radio/ahl_radio.rc) */
    private static final String RADIO = "vendor.radio-ahl";
    /** AHL's fingerprint HAL (aosp/vendor/ahl/hal/fingerprint/ahl_fingerprint.rc) */
    private static final String FINGERPRINT = "vendor.fingerprint-ahl";
    private static Set<String> declared;
    /** instances of the device's manifest this world does not declare (the GNSS HAL without the GPS): their HAL processes
     *  never start, neither with the class hal (start) nor as a lazy service (startLazy): their addService would be refused */
    private static final Set<String> undeclared = new HashSet<>();
    private static Set<String> frameworkDeclared;
    private static List<Rc> services;
    private static final Map<String, List<IServiceCallback>> CALLBACKS = new ConcurrentHashMap<>();

    /** servicemanager's isDeclared: an AIDL instance of a manifest fragment */
    static synchronized boolean declared(String name) {
        if (declared == null) {
            declared = readManifests(new File("/vendor/etc/vintf/manifest"));
            // AHL's GNSS HAL is the device's GPS: declared with the feature android.hardware.location.gps alone, which
            // device-world.sh gives a world with AHL Settings' mode gps or a satellite receiver of the desktop (hal/README.md,
            // decision F-R26); without it LocationManagerService has no GPS provider (GnssNative.isSupported), as CTS
            // SystemFeaturesTest wants them together
            if (!new File("/product/etc/permissions/android.hardware.location.gps.xml").exists()) {
                for (String d : declared) if (d.startsWith("android.hardware.gnss.")) undeclared.add(d);
                if (declared.removeAll(undeclared)) D.log("hals: no GPS in this world: the GNSS HAL is not declared");
            }
        }
        return declared.contains(name);
    }

    /** servicemanager's isDeclared, which reads the framework's manifest as well as the device's: the framework's fragments
     *  in system/etc/vintf/manifest declare the services of system processes and APEXes (mediaserver's declares the software
     *  Codec2 store that media.swcodec of the APEX com.android.media.swcodec serves); they are no HALs this broker starts */
    static synchronized boolean declaredAnywhere(String name) {
        if (frameworkDeclared == null) frameworkDeclared = readManifests(new File("/system/etc/vintf/manifest"));
        return declared(name) || frameworkDeclared.contains(name);
    }

    /** servicemanager's getDeclaredInstances: the instances of the manifest fragments for the interface, both manifests */
    static synchronized List<String> declaredInstances(String iface) {
        declaredAnywhere("");
        Set<String> all = new TreeSet<>(declared);
        all.addAll(frameworkDeclared);
        List<String> r = new ArrayList<>();
        for (String d : all) if (d.startsWith(iface + "/")) r.add(d.substring(iface.length() + 1));
        return r;
    }

    /** the uids of the native services started (startNative): they add their services as on a device, where
     *  servicemanager lets their SELinux domain add them */
    private static final Set<Integer> NATIVE_UIDS = ConcurrentHashMap.newKeySet();
    static boolean nativeUid(int uid) { return NATIVE_UIDS.contains(uid); }

    private static final Map<String, Integer> PIDS = new ConcurrentHashMap<>();
    /** the pid of the process that added the service (a HAL's instance, a native service's), else orElse (servicemanager's debugPid) */
    static int pid(String name, int orElse) { return PIDS.getOrDefault(name, orElse); }

    /** The thread the HAL processes are started from: they end with the thread that started them (spawn's and bwrap's
     *  parent-death signal), and the thread of a lookup ends with its caller's session; this one with the broker. */
    private static final java.util.concurrent.ExecutorService LAUNCHER = java.util.concurrent.Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "hals"); t.setDaemon(true); return t;
    });

    /** servicemanager's tryStartService: the HAL processes start (they add their instances themselves) */
    static synchronized void start(String name) {
        if (!declared(name)) return;
        if (services == null) services = readRcFiles(new File("/vendor/etc/init"), null);
        // one about to restart starts at its time (init's restart_period, reaped), one that failed not at all
        for (Rc s : services) if ((s.process == null || !s.process.isAlive()) && !s.restarting && !s.failed && !undeclared.contains(s.aidl)) {
            try { LAUNCHER.submit(() -> { launch(s); return null; }).get(); }
            catch (InterruptedException | java.util.concurrent.ExecutionException e) {
                D.log("hals: cannot start " + s.name + ": " + (e.getCause() != null ? e.getCause() : e));
            }
        }
    }

    /** init's directories of the system's rc files (system/core/init/init.cpp LoadBootScripts: /system/etc/init, then
     *  /system_ext/etc/init) and of the APEXes (their etc) */
    private static List<File> systemRcDirs() {
        List<File> dirs = new ArrayList<>(List.of(new File("/system/etc/init"), new File("/system_ext/etc/init")));
        File[] apexes = new File("/apex").listFiles(File::isDirectory);
        if (apexes != null) for (File a : apexes) dirs.add(new File(a, "etc"));
        return dirs;
    }

    /** init's start of a native service of the system's rc files or of an APEX's etc (init reads both; media.swcodec of the
     *  APEX com.android.media.swcodec), e.g. surfaceflinger: its process, before the system services that wait for it (AHL
     *  draft 7.2 §3: native services unchanged as bionic processes) */
    static synchronized void startNative(String name) throws java.io.IOException {
        for (File d : systemRcDirs()) for (Rc s : readRcFiles(d, name)) {
            try { LAUNCHER.submit(() -> { launch(s); return null; }).get(); }
            catch (InterruptedException | java.util.concurrent.ExecutionException e) { throw new java.io.IOException("cannot start " + name, e); }
            NATIVE_UIDS.add(s.uid);
            return;
        }
        throw new java.io.IOException("no init service " + name + " in /system/etc/init, /system_ext/etc/init or an APEX's etc");
    }

    private static Map<String, Rc> lazy;
    /** servicemanager's tryStartService for a name no one added: init's ctl.interface_start of the service whose rc file
     *  declares it (interface aidl NAME) in the world's system rc files or an APEX's etc (ART's artd); started once while it
     *  lives. A lazy service ends itself when it has no clients (ClientCallbacks), and is started again here when asked for. */
    static synchronized void startLazy(String name) {
        declared(name);
        if (undeclared.contains(name)) return;
        Rc s = lazyRc(name);
        if (s == null || (s.process != null && s.process.isAlive()) || s.restarting || s.failed) return;
        try { LAUNCHER.submit(() -> { launch(s); return null; }).get(); NATIVE_UIDS.add(s.uid); }
        catch (InterruptedException | java.util.concurrent.ExecutionException e) {
            D.log("hals: cannot start " + s.name + ": " + (e.getCause() != null ? e.getCause() : e));
        }
    }

    private static Rc lazyRc(String name) {
        if (lazy == null) {
            lazy = new HashMap<>();
            for (File d : systemRcDirs()) for (Rc s : readRcFiles(d, "")) if (s.aidl != null) lazy.putIfAbsent(s.aidl, s);
        }
        return lazy.get(name);
    }

    /** servicemanager's addService from a HAL process: a declared instance, from a HAL process of the caller's uid. False:
     *  the name is no instance of the device's manifest (a service of the system or of a native service: the caller's
     *  matter, Broker.addService), or no HAL process has the caller's uid (logged, as servicemanager logs its refusals) */
    static boolean add(String name, IBinder b) {
        int uid = Binder.getCallingUid();
        synchronized (Hals.class) {
            if (!declared(name)) return false;
            if (services == null || services.stream().noneMatch(s -> s.uid == uid)) {
                D.log("hals: " + name + " not added from uid " + uid + ": no HAL process of that uid");
                return false;
            }
        }
        if (!addRemote(name, b, "hals: ")) return true;
        // the pid as servicemanager's debugPid, and the uid the system server finds for it (Process.getUidForPid: the broker's
        // record of the process' start, Rpc.serve: its socket's uid; the kernel would answer the sandbox's)
        int pid = Binder.getCallingPid();
        D.log("hals: " + name + " added by uid " + uid + " pid " + pid + " (getUidForPid " + android.os.Process.getUidForPid(pid) + ")");
        notifyAdded(name, b);
        return true;
    }

    private static final Map<String, IBinder.DeathRecipient> DEATHS = new ConcurrentHashMap<>();   // of the services of other processes, by name

    /** servicemanager's addService for a service of another process (the caller): kept with the pid that serves it and
     *  handed out until that process dies (servicemanager's linkToDeath and binderDied, logged as "WHO NAME died"); one
     *  whose name has client callbacks is kept by them (ClientCallbacks.added). False: it is dead already. */
    static boolean addRemote(String name, IBinder b, String who) {
        int pid = Binder.getCallingPid();
        if (ClientCallbacks.added(name, b, pid, !CALLBACKS.getOrDefault(name, List.of()).isEmpty())) { PIDS.put(name, pid); return true; }
        Broker.SERVICES.put(name, b);
        PIDS.put(name, pid);
        IBinder.DeathRecipient died = new IBinder.DeathRecipient() {
            @Override public void binderDied() {
                if (!Broker.SERVICES.remove(name, b)) return;   // added again meanwhile, or kept by its client callbacks
                DEATHS.remove(name, this); PIDS.remove(name, pid); D.log(who + name + " died");
            }
        };
        try { b.linkToDeath(died, 0); }
        catch (android.os.RemoteException e) { Broker.SERVICES.remove(name, b); PIDS.remove(name, pid); return false; }
        DEATHS.put(name, died);
        return true;
    }

    /** The service is kept by its client callbacks from now on (ClientCallbacks), not as its Java proxy b */
    static void forget(String name, IBinder b) {
        IBinder.DeathRecipient died = DEATHS.remove(name);
        if (died != null) b.unlinkToDeath(died, 0);
        Broker.SERVICES.remove(name, b);
    }

    /** The service is not registered any more */
    static void forgetPid(String name) { PIDS.remove(name); }

    /** servicemanager's notification of an added service to those registered for its name (also for the native services'
     *  own services: AudioService waits for media.audio_policy this way, DefaultAudioPolicyFacade) */
    static void notifyAdded(String name, IBinder b) {
        for (IServiceCallback c : CALLBACKS.getOrDefault(name, List.of())) {
            // servicemanager does not look at the callbacks' results either: none of them stops the add
            try { c.onRegistration(name, b); } catch (android.os.RemoteException | RuntimeException e) {
                D.log("hals: callback for " + name + " dropped: " + e); CALLBACKS.get(name).remove(c);
            }
        }
    }

    static void registerForNotifications(String name, IServiceCallback c) {
        CALLBACKS.computeIfAbsent(name, n -> new java.util.concurrent.CopyOnWriteArrayList<>()).add(c);
        IBinder b = Broker.SERVICES.get(name);
        if (b == null) b = ClientCallbacks.get(name);
        if (b != null) { try { c.onRegistration(name, b); } catch (android.os.RemoteException e) { CALLBACKS.get(name).remove(c); } }
    }

    static void unregisterForNotifications(String name, IServiceCallback c) {
        List<IServiceCallback> l = CALLBACKS.get(name);
        if (l != null) l.removeIf(x -> x.asBinder() == c.asBinder());
    }

    /** init's restart_period: a service that exits starts again that long after its last start at the earliest */
    private static final long RESTART_PERIOD_MS = 5000;
    private static final Map<String, Rc> STARTED = new ConcurrentHashMap<>();   // the services started, by name
    private static final java.util.concurrent.ScheduledExecutorService RESTARTS = java.util.concurrent.Executors.newSingleThreadScheduledExecutor(r -> {
        Thread t = new Thread(r, "hals-restart"); t.setDaemon(true); return t;
    });

    /** init's fatal crash window (Service::Reap: fatal_crash_window_ 4 minutes, more than 4 crashes): there a critical
     *  service reboots the device; here a service that exits more often than that within the window, unasked, is not
     *  started again in this world, neither by its restart nor by a lookup (a NAMED DEVIATION: on a device a service that is
     *  not critical restarts for ever; a HAL in such a loop, R12D b1-b4: the radio HAL aborting at every start, filled the
     *  desktop with crash reports). ctl.start starts it again. */
    private static final long FATAL_CRASH_WINDOW_MS = 4 * 60_000;
    private static final int FATAL_CRASH_COUNT = 4;

    /** init's Service::Reap for a service whose process p exited */
    private static synchronized void reaped(Rc s, Process p) {
        if (s.process != p) return;
        s.process = null;
        boolean commanded = s.restart;
        s.restart = false;
        if (s.stopped) { status(s, "stopped"); D.log("hals: " + s.name + " stopped"); return; }
        if (s.oneshot && !commanded) { status(s, "stopped"); D.log("hals: " + s.name + " exited"); return; }
        if (!commanded) {
            long now = android.os.SystemClock.uptimeMillis();
            s.exits.addLast(now);
            while (!s.exits.isEmpty() && s.exits.peekFirst() < now - FATAL_CRASH_WINDOW_MS) s.exits.removeFirst();
            if (s.exits.size() > FATAL_CRASH_COUNT) {
                s.failed = true; s.restarting = false; status(s, "stopped");
                D.log("hals: " + s.name + " exited " + s.exits.size() + " times within 4 minutes: not started again in this world");
                return;
            }
        }
        s.restarting = true;
        status(s, "restarting");
        D.log("hals: " + s.name + " exited, restarting");
        for (String name : s.onrestart) restart(name);
        RESTARTS.schedule(() -> {
            synchronized (Hals.class) {
                if (!s.restarting || s.stopped) return;   // started meanwhile (a lookup, a restart command), or stopped
                try { LAUNCHER.submit(() -> { launch(s); return null; }).get(); }
                catch (InterruptedException | java.util.concurrent.ExecutionException e) {
                    D.log("hals: cannot restart " + s.name + ": " + (e.getCause() != null ? e.getCause() : e));
                }
            }
        }, Math.max(0, s.started + RESTART_PERIOD_MS - android.os.SystemClock.uptimeMillis()), java.util.concurrent.TimeUnit.MILLISECONDS);
    }

    /** init's command "restart NAME" (Service::Restart): a running service is killed and starts again as one that exited
     *  (its sandbox ends with its launcher, as init kills the service's process group); one about to restart is left to
     *  that; a name that is no service started here (another device's HAL in AOSP's rc files) is none of this world.
     *  As init, which waits for the killed process group's end and reaps it before it starts any service again: the
     *  service has exited and its own onrestart commands have run when this returns, so they find the service that
     *  restarts it about to restart, not its next process. */
    private static void restart(String name) {
        Rc s = STARTED.get(name);
        Process p = s == null ? null : s.process;
        if (p == null || !p.isAlive()) return;
        s.restart = true;
        p.destroyForcibly();
        try { p.waitFor(); } catch (InterruptedException e) { Thread.currentThread().interrupt(); return; }
        reaped(s, p);
    }

    /** init's property of a service's state, init.svc.NAME (Service::NotifyStateChange), which AOSP reads (SystemService.isRunning:
     *  OverlayManagerService's IdmapDaemon starts idmap2d only when it is not running, and stops it after 10 s without use) */
    private static void status(Rc s, String state) {
        try { android.os.SystemProperties.set("init.svc." + s.name, state); }
        catch (RuntimeException e) { D.log("hals: init.svc." + s.name + "=" + state + ": " + e); }
    }

    /** The control messages of init (ctl.start, ctl.stop, ctl.restart NAME: SystemService.start/stop), which the property
     *  service hands on (ahl_property_area: one line NAME=VALUE per connection) for the native services of this world (those
     *  it started at least once); another service's is only logged, as before. Handled one after another on a thread of
     *  their own: the property service does not wait for them, as init queues them for its main loop. */
    private static android.net.LocalSocket control;   // kept: its descriptor is the listening socket's

    static void serveControl() throws java.io.IOException {
        android.net.LocalSocket l = control = new android.net.LocalSocket(android.net.LocalSocket.SOCKET_STREAM);
        l.bind(new android.net.LocalSocketAddress("/dev/socket/ahl_control", android.net.LocalSocketAddress.Namespace.FILESYSTEM));
        android.net.LocalServerSocket srv = new android.net.LocalServerSocket(l.getFileDescriptor());
        java.util.concurrent.ExecutorService handler = java.util.concurrent.Executors.newSingleThreadExecutor(r -> {
            Thread t = new Thread(r, "hals-control"); t.setDaemon(true); return t;
        });
        Thread t = new Thread(() -> {
            for (;;) {
                android.net.LocalSocket c;
                try { c = srv.accept(); } catch (java.io.IOException e) { D.log("hals: control: accept: " + e); return; }
                try (android.net.LocalSocket cc = c;
                        java.io.BufferedReader r = new java.io.BufferedReader(new java.io.InputStreamReader(cc.getInputStream()))) {
                    String m = r.readLine();
                    int eq = m == null ? -1 : m.indexOf('=');
                    if (eq > 0 && m.substring(0, eq).equals(CONTEXT_OF)) {   // answered here, at once: the property service waits
                        cc.getOutputStream().write((contextOf(m.substring(eq + 1)) + "\n").getBytes(java.nio.charset.StandardCharsets.UTF_8));
                    } else if (eq > 0) handler.execute(() -> control(m.substring(0, eq), m.substring(eq + 1)));
                } catch (java.io.IOException e) { D.log("hals: control: " + e); }
            }
        }, "hals-control-accept");
        t.setDaemon(true);
        t.start();
    }

    /** The property service's question for a sender of the sandbox of the system's packages (ahl_property_area: its socket
     *  property_service_apps), "ahl.context_of=PID" (the pid as this process sees it): "UID CONTEXT", the Android uid the
     *  system zygote forked the process (or its nearest forked ancestor) for, and the SELinux context seapp_contexts gives
     *  it there (owner's decisions P1 of 18.12.2026 and 20.12.2026): radio for the uid radio (the phone process), system_app
     *  for the uid system (Settings); AOSP's policy then decides each property. "-" for every other uid, "-1 -" for a process
     *  without a record. */
    static final String CONTEXT_OF = "ahl.context_of";

    static String contextOf(String pid) {
        int uid;
        try { uid = Rpc.uidOf(Integer.parseInt(pid.trim())); } catch (NumberFormatException e) { uid = -1; }
        if (uid < 0) return uid + " -";
        switch (android.os.UserHandle.getAppId(uid)) {
            case android.os.Process.PHONE_UID: return uid + " " + Broker.Sm.RADIO_CONTEXT;
            case android.os.Process.SYSTEM_UID: return uid + " " + Broker.Sm.SYSTEM_APP_CONTEXT;
            default: return uid + " -";
        }
    }

    private static synchronized void control(String msg, String name) {
        Rc s = STARTED.get(name);
        if (s == null) { D.log("hals: control message " + msg + "=" + name + " not handled: no service of this world"); return; }
        Process p = s.process;
        switch (msg) {
            case "ctl.start":   // Service::Start: a running one is left as it is
                if (p != null && p.isAlive()) return;
                s.stopped = false; s.restarting = false; s.failed = false; s.exits.clear();
                try { LAUNCHER.submit(() -> { launch(s); return null; }).get(); }
                catch (InterruptedException | java.util.concurrent.ExecutionException e) {
                    D.log("hals: cannot start " + s.name + ": " + (e.getCause() != null ? e.getCause() : e));
                }
                return;
            case "ctl.stop":   // Service::Stop: ended, and not started again (its sandbox ends with its launcher)
                s.stopped = true; s.restarting = false;
                if (p == null || !p.isAlive()) { status(s, "stopped"); return; }
                p.destroyForcibly();
                try { p.waitFor(); } catch (InterruptedException e) { Thread.currentThread().interrupt(); return; }
                reaped(s, p);
                return;
            case "ctl.restart":   // Service::Restart: a stopped one starts
                if (p != null && p.isAlive()) restart(name); else control("ctl.start", name);
                return;
            default:
                D.log("hals: control message " + msg + "=" + name + " not handled");
        }
    }

    private static void launch(Rc s) throws java.io.IOException {
        // init starts no service while it shuts down (its main loop skips HandleProcessActions)
        if (!SessionEnd.mayStart()) throw new java.io.IOException("the session ends: no sandbox for " + s.name);
        // in the device world in its /dev/socket, as init's sockets: a path under the data directory can pass the 108 bytes of
        // sockaddr_un (libbinder aborts)
        String sock = "/dev/socket/hal-" + s.name + ".sock";
        Broker.serveAt(sock, s.uid, 0);   // a sandbox of one process: no calls forwarded within it
        List<String> cmd = new ArrayList<>(List.of("/bin/bash", System.getenv("AHL_B") + "/box.sh", "hal", sock, String.valueOf(s.uid)));
        cmd.addAll(s.argv);
        ProcessBuilder pb = new ProcessBuilder(cmd).redirectErrorStream(true).redirectOutput(ProcessBuilder.Redirect.appendTo(D.logFile(s.name)));
        if (s.allData) pb.environment().put("AHL_HAL_ALL_DATA", "1");   // box.sh hal: the world's /data
        if (DATA.containsKey(s.name)) pb.environment().put("AHL_HAL_DATA", DATA.get(s.name));   // box.sh hal: those of /data
        if (s.chown) pb.environment().put("AHL_HAL_CHOWN", "1");         // box.sh hal: libahl_d_owner
        if (s.kill) pb.environment().put("AHL_HAL_PIDS", "1");           // box.sh hal: the world's pid namespace
        if (s.gpu) pb.environment().put("AHL_HAL_GPU", "1");            // box.sh hal: Vulkan over its own render server
        if (s.net) pb.environment().put("AHL_HAL_NET", "1");            // box.sh hal: the network
        if (!s.sockets.isEmpty()) pb.environment().put("AHL_HAL_SOCKETS", s.sockets.trim());   // box.sh hal: its /dev/socket in the world's
        if (s.display) pb.environment().put("AHL_HAL_DISPLAY", "1");    // box.sh hal: the desktop's Wayland socket and the broker's desktop sockets
        if (s.vaapi) pb.environment().put("AHL_HAL_VAAPI", "1");        // box.sh hal: its VA-API helper (ahl_vaapi) with the control socket
        if (s.camera) pb.environment().put("AHL_HAL_CAMERA", "1");      // box.sh hal: its camera helper (ahl_camera) and capture devices (libahl_v4l2)
        if (s.sensors) pb.environment().put("AHL_HAL_SENSORS", "1");    // box.sh hal: its sensors helper (ahl_sensors)
        if (s.bluetooth) pb.environment().put("AHL_HAL_BLUETOOTH", "1");   // box.sh hal: its Bluetooth helper (ahl_bluetooth)
        if (s.location) pb.environment().put("AHL_HAL_LOCATION", "1");     // box.sh hal: its location helper (ahl_location)
        if (s.modem) pb.environment().put("AHL_HAL_MODEM", "1");           // box.sh hal: its modem helper (ahl_modem)
        if (s.fprint) pb.environment().put("AHL_HAL_FPRINT", "1");         // box.sh hal: its fingerprint helper (ahl_fprint)
        String domain = domain(s);
        if (domain != null) pb.environment().put("AHL_HAL_DOMAIN", domain);   // box.sh hal: AOSP's policy decides its SELinux checks
        Process p = s.process = pb.start();
        s.started = android.os.SystemClock.uptimeMillis(); s.restarting = false; s.stopped = false; STARTED.put(s.name, s);
        status(s, "running");
        Thread reaper = new Thread(() -> { try { p.waitFor(); reaped(s, p); } catch (InterruptedException e) { } }, "hals-reap-" + s.name);
        reaper.setDaemon(true); reaper.start();
        D.log("hals: started " + s.name + " (" + String.join(" ", s.argv) + ") as uid " + s.uid + (domain != null ? " in " + domain : ", no domain"));
    }

    /** The SELinux domain init gives the service (system/core/init/service.cpp Start): its seclabel, else the transition from
     *  init's domain on its executable's label (Rpc.execDomain: the partitions' file_contexts, AHL's own vendor programs in
     *  aosp/vendor/ahl/sepolicy, an APEX's programs as its image labels them). Null for a glibc program of the world's host/ part (no
     *  libselinux of AOSP) and where AOSP's policy has none for it: the service then makes its SELinux checks without the
     *  policy (external-selinux-0001: the kernel decides). */
    private static String domain(Rc s) {
        if (s.seclabel != null) return s.seclabel;
        String exe = s.argv.get(0);
        return exe.startsWith("/host/") ? null : Rpc.execDomain(exe);
    }

    /** AIDL instances (PACKAGE.INTERFACE/INSTANCE) of VINTF manifest fragments: fqname, or interface name + instance */
    private static Set<String> readManifests(File dir) {
        Set<String> r = new HashSet<>();
        File[] fs = dir.listFiles((d, n) -> n.endsWith(".xml"));
        if (fs == null) return r;
        for (File f : fs) try {
            org.w3c.dom.NodeList hals = javax.xml.parsers.DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(f).getElementsByTagName("hal");
            for (int i = 0; i < hals.getLength(); i++) {
                org.w3c.dom.Element h = (org.w3c.dom.Element) hals.item(i);
                String pkg = text(h, "name");
                if ("native".equals(h.getAttribute("format"))) {   // a passthrough library (mapper): NAME/INSTANCE, as servicemanager's NativeName
                    org.w3c.dom.NodeList in = h.getElementsByTagName("instance");
                    for (int k = 0; k < in.getLength(); k++) r.add(pkg + "/" + in.item(k).getTextContent().trim());
                    org.w3c.dom.NodeList fq = h.getElementsByTagName("fqname");   // as assembled: @VERSION/INSTANCE
                    for (int k = 0; k < fq.getLength(); k++) { String q = fq.item(k).getTextContent().trim(); r.add(pkg + q.substring(q.lastIndexOf('/'))); }
                    continue;
                }
                if (!"aidl".equals(h.getAttribute("format"))) continue;   // HIDL: no RPC binder
                org.w3c.dom.NodeList fq = h.getElementsByTagName("fqname");
                for (int j = 0; j < fq.getLength(); j++) r.add(pkg + "." + fq.item(j).getTextContent().trim());
                org.w3c.dom.NodeList itf = h.getElementsByTagName("interface");
                for (int j = 0; j < itf.getLength(); j++) {
                    org.w3c.dom.Element e = (org.w3c.dom.Element) itf.item(j);
                    org.w3c.dom.NodeList in = e.getElementsByTagName("instance");
                    for (int k = 0; k < in.getLength(); k++) r.add(pkg + "." + text(e, "name") + "/" + in.item(k).getTextContent().trim());
                }
            }
        } catch (Exception e) { D.log("hals: " + f + ": " + e); }
        D.log("hals: declared " + r);
        return r;
    }
    private static String text(org.w3c.dom.Element e, String tag) {
        org.w3c.dom.NodeList l = e.getElementsByTagName(tag);
        return l.getLength() == 0 ? "" : l.item(0).getTextContent().trim();
    }

    /** init services of class early_hal or hal, the one named only, or ("") those with an AIDL interface: "service NAME PATH ARGS", "class hal", "user USER",
     *  "interface aidl NAME", "capabilities", "group", "socket NAME TYPE PERM", "oneshot", "onrestart restart NAME", "seclabel" (init's service parser, those keywords) */
    private static List<Rc> readRcFiles(File dir, String only) {
        List<Rc> r = new ArrayList<>();
        File[] fs = dir.listFiles((d, n) -> n.endsWith(".rc"));
        if (fs == null) return r;
        for (File f : fs) try {
            String name = null, user = "root", aidl = null, sockets = "", seclabel = null; List<String> argv = null, onrestart = new ArrayList<>(); boolean take = false, all = false, own = false, kill = false, gpu = false, net = false, oneshot = false;
            for (String line : Files.readAllLines(f.toPath())) {
                String[] w = line.replaceAll("#.*", "").trim().split("\\s+");
                if (w[0].equals("service") && w.length >= 3 || w[0].equals("on")) {
                    if (name != null && take) r.add(rc(name, argv, user, aidl, all, own, kill, gpu, net, sockets, oneshot, onrestart, seclabel));
                    name = null;
                }
                if (w[0].equals("service") && w.length >= 3) {
                    name = w[1]; argv = List.of(w).subList(2, w.length); user = "root"; aidl = null; take = false; all = false; own = false; kill = false; gpu = false; net = false; sockets = ""; oneshot = false; onrestart = new ArrayList<>(); seclabel = null;
                } else if (name != null && w[0].equals("class"))
                    take = take || (only == null ? List.of(w).contains("hal") || List.of(w).contains("early_hal") : name.equals(only));
                else if (name != null && w[0].equals("user") && w.length > 1) user = w[1];
                else if (name != null && w[0].equals("interface") && w.length > 2 && w[1].equals("aidl")) { aidl = w[2]; take = take || "".equals(only); }
                else if (name != null && w[0].equals("capabilities")) { all = List.of(w).contains("DAC_OVERRIDE"); own = List.of(w).contains("CHOWN"); kill = List.of(w).contains("KILL"); }
                else if (name != null && w[0].equals("group")) { gpu = List.of(w).subList(1, w.length).contains("graphics"); net = List.of(w).subList(1, w.length).contains("inet"); }
                else if (name != null && w[0].equals("socket") && w.length > 3) sockets += " " + w[1] + ":" + w[2] + ":" + w[3];
                else if (name != null && w[0].equals("oneshot")) oneshot = true;
                else if (name != null && w[0].equals("seclabel") && w.length > 1) seclabel = w[1];
                else if (name != null && w[0].equals("onrestart") && w.length > 2 && w[1].equals("restart")) onrestart.add(w[w.length - 1]);   // the name, after "--only-if-running"
            }
            if (name != null && take) r.add(rc(name, argv, user, aidl, all, own, kill, gpu, net, sockets, oneshot, onrestart, seclabel));
        } catch (java.io.IOException e) { D.log("hals: " + f + ": " + e); }
        r.removeIf(Objects::isNull);
        return r;
    }
    private static Rc rc(String name, List<String> argv, String user, String aidl, boolean allData, boolean chown, boolean kill, boolean gpu, boolean net, String sockets,
            boolean oneshot, List<String> onrestart, String seclabel) {
        Integer uid = AID.get(user);
        if (uid != null) {
            Rc s = new Rc(name, argv, uid); s.aidl = aidl; s.allData = allData; s.chown = chown; s.kill = kill; s.gpu = gpu; s.net = net; s.sockets = sockets;
            s.display = name.equals(COMPOSER); s.vaapi = name.equals(CODEC2); s.camera = name.equals(CAMERA); s.sensors = name.equals(SENSORS); s.bluetooth = name.equals(BLUETOOTH); s.location = name.equals(GNSS); s.modem = name.equals(RADIO); s.fprint = name.equals(FINGERPRINT); s.oneshot = oneshot; s.onrestart = onrestart; s.seclabel = seclabel;
            return s;
        }
        D.log("hals: " + name + " not started: its user " + user + " has no uid here");
        return null;
    }
}

package ahl;

import android.os.Binder;
import android.os.IBinder;
import android.os.IServiceCallback;
import java.io.File;
import java.nio.file.Files;
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;

/** The Android world's native HAL processes: unchanged AOSP HALs of the device build (bionic), started as init and servicemanager start them on a device; the device world's files are /system, /vendor, /apex. Declared instances come from the VINTF manifest fragments, started services from the class early_hal and hal rc files. */
final class Hals {
    /** uids of the rc files' users (android_filesystem_config.h) */
    private static final Map<String, Integer> AID = Map.ofEntries(Map.entry("system", 1000), Map.entry("media", 1013), Map.entry("keystore", 1017),
            Map.entry("mediaex", 1040), Map.entry("audioserver", 1041), Map.entry("mediacodec", 1046), Map.entry("cameraserver", 1047),
            Map.entry("gps", 1021), Map.entry("radio", 1001), Map.entry("tombstoned", 1058), Map.entry("lmkd", 1069), Map.entry("gpu_service", 1072), Map.entry("artd", 1082), Map.entry("nobody", 9999));
    /** What of /data a service's domain uses on a device that its rc file does not name (sepolicy): idmap2d writes idmaps to /data/resource-cache and reads overlays in /data/app, tombstoned keeps the reports no one asked for */
    private static final Map<String, String> DATA = Map.of("idmap2d", "/data/resource-cache /data/app", "tombstoned", "/data/tombstones /data/anr");

    private static final class Rc {
        final String name; final List<String> argv; final int uid;
        String aidl;
        boolean allData;
        boolean chown;
        boolean kill;
        boolean gpu;
        boolean net;
        String sockets = "";
        boolean oneshot;
        boolean disabled;
        List<String> onrestart = List.of();
        boolean display;
        boolean vaapi;
        boolean audio;
        boolean camera;
        boolean sensors;
        boolean bluetooth;
        boolean location;
        boolean modem;
        boolean fprint;
        boolean nfc;
        String seclabel;
        CardSm cards;   // an allocator beside the world's (allocator)
        Process process;
        long started;
        boolean restarting;
        boolean restart;
        boolean stopped;
        long period;   // of its restarts; 0: none yet
        Rc(String name, List<String> argv, int uid) { this.name = name; this.argv = argv; this.uid = uid; }
    }
    /** the device build's composer3 service (hwc3.rc): AHL's Wayland bridge */
    private static final String COMPOSER = "vendor.hwcomposer-3";
    private static final String CODEC2 = "vendor.media.c2-ahl";
    private static final String AUDIO = "vendor.audio-hal-aidl";
    private static final String CAMERA = "vendor.camera.provider-ext";
    private static final String SENSORS = "vendor.sensors-hal-multihal";
    private static final String BLUETOOTH = "ahl_bluetooth";
    private static final String GNSS = "vendor.gnss-ahl";
    private static final String RADIO = "vendor.radio-ahl";
    private static final String FINGERPRINT = "vendor.fingerprint-ahl";
    private static final String NFC = "vendor.nfc-ahl";
    private static final String NFC_HAL = "android.hardware.nfc.INfc/default";
    /** minigbm's allocator, whose rc file names no interface */
    private static final String GRALLOC = "vendor.graphics.allocator";
    static final String ALLOCATOR = "android.hardware.graphics.allocator.IAllocator/default";
    private static Set<String> declared;
    /** instances of the device's manifest this world does not declare (the GNSS HAL without GPS, the NFC HAL without a reader): their HALs never start, their addService would be refused */
    private static final Set<String> undeclared = new HashSet<>();
    private static Set<String> frameworkDeclared;
    private static List<Rc> services;
    private static final Map<String, List<IServiceCallback>> CALLBACKS = new ConcurrentHashMap<>();

    static synchronized boolean declared(String name) {
        if (declared == null) {
            declared = readManifests(new File("/vendor/etc/vintf/manifest"));
            // AHL's GNSS HAL is the device's GPS: declared only with the feature android.hardware.location.gps, which ahl world gives a world with a GPS mode or satellite receiver; without it LocationManagerService has no GPS provider (CTS SystemFeaturesTest wants both)
            if (!new File("/product/etc/permissions/android.hardware.location.gps.xml").exists()) {
                for (String d : declared) if (d.startsWith("android.hardware.gnss.")) undeclared.add(d);
                if (declared.removeAll(undeclared)) D.log("hals: no GPS in this world: the GNSS HAL is not declared");
            }
            // AHL's NFC HAL likewise: declared only in a world with a contactless reader (ahl world)
            if (!new File("/product/etc/permissions/android.hardware.nfc.xml").exists() && declared.remove(NFC_HAL)) undeclared.add(NFC_HAL);
        }
        return declared.contains(name);
    }

    /** servicemanager's isDeclared also reads the framework's manifest (system/etc/vintf/manifest: services of system processes and APEXes); those are no HALs this broker starts */
    static synchronized boolean declaredAnywhere(String name) {
        if (frameworkDeclared == null) frameworkDeclared = readManifests(new File("/system/etc/vintf/manifest"));
        return declared(name) || frameworkDeclared.contains(name);
    }

    /** an instance the broker answers itself: declared, as in the manifest of the service AHL does not have */
    static synchronized void standIn(String name) { declaredAnywhere(name); frameworkDeclared.add(name); }

    static synchronized List<String> declaredInstances(String iface) {
        declaredAnywhere("");
        Set<String> all = new TreeSet<>(declared);
        all.addAll(frameworkDeclared);
        List<String> r = new ArrayList<>();
        for (String d : all) if (d.startsWith(iface + "/")) r.add(d.substring(iface.length() + 1));
        return r;
    }

    /** uids of the native services started (startNative): their SELinux domain may add services, as on a device */
    private static final Set<Integer> NATIVE_UIDS = ConcurrentHashMap.newKeySet();
    static boolean nativeUid(int uid) { return NATIVE_UIDS.contains(uid); }

    private static final Map<String, Integer> PIDS = new ConcurrentHashMap<>();
    static int pid(String name, int orElse) { return PIDS.getOrDefault(name, orElse); }

    /** The HAL processes end with the thread that started them (parent-death signal), and a lookup's thread ends with its caller's session: so they start from this one, which lives as long as the broker. */
    private static final java.util.concurrent.ExecutorService LAUNCHER = java.util.concurrent.Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "hals"); t.setDaemon(true); return t;
    });

    static synchronized void start(String name) {
        if (!declared(name)) return;
        if (services == null) services = readRcFiles(new File("/vendor/etc/init"), null);
        // one about to restart starts at its time (init's restart_period)
        for (Rc s : services) if ((s.process == null || !s.process.isAlive()) && !s.restarting && !undeclared.contains(s.aidl)
                && (!s.disabled || name.equals(s.aidl))) {   // init's "disabled": not with its class, only for its interface
            try { LAUNCHER.submit(() -> { launch(s); return null; }).get(); }
            catch (InterruptedException | java.util.concurrent.ExecutionException e) {
                D.warn("hals: cannot start " + s.name + ": " + (e.getCause() != null ? e.getCause() : e));
            }
        }
    }

    /** init's rc directories (LoadBootScripts: /system/etc/init, /system_ext/etc/init) and the APEXes' etc */
    private static List<File> systemRcDirs() {
        List<File> dirs = new ArrayList<>(List.of(new File("/system/etc/init"), new File("/system_ext/etc/init")));
        File[] apexes = new File("/apex").listFiles(File::isDirectory);
        if (apexes != null) for (File a : apexes) dirs.add(new File(a, "etc"));
        return dirs;
    }

    /** init's start of a native service of the system rc files or an APEX's etc (surfaceflinger, media.swcodec), before the system services that wait for it */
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
    /** servicemanager's tryStartService for a name no one added: init's ctl.interface_start of the service whose rc declares it (interface aidl NAME); a lazy service ends itself without clients (ClientCallbacks) and is started again here */
    static synchronized void startLazy(String name) {
        declared(name);
        if (undeclared.contains(name)) return;
        Rc s = lazyRc(name);
        if (s == null || (s.process != null && s.process.isAlive()) || s.restarting) return;
        try { LAUNCHER.submit(() -> { launch(s); return null; }).get(); NATIVE_UIDS.add(s.uid); }
        catch (InterruptedException | java.util.concurrent.ExecutionException e) {
            D.warn("hals: cannot start " + s.name + ": " + (e.getCause() != null ? e.getCause() : e));
        }
    }

    private static Rc lazyRc(String name) {
        if (lazy == null) {
            lazy = new HashMap<>();
            for (File d : systemRcDirs()) for (Rc s : readRcFiles(d, "")) if (s.aidl != null) lazy.putIfAbsent(s.aidl, s);
        }
        return lazy.get(name);
    }

    /** servicemanager's addService from a HAL process: a declared instance from a process of the caller's uid. False: not an instance of the device's manifest (the caller's matter, Broker.addService), or no HAL process has the caller's uid (logged) */
    static boolean add(String name, IBinder b) {
        int uid = Binder.getCallingUid();
        synchronized (Hals.class) {
            if (!declared(name)) return false;
            if (services == null || services.stream().noneMatch(s -> s.uid == uid)) {
                D.warn("hals: " + name + " not added from uid " + uid + ": no HAL process of that uid");
                return false;
            }
        }
        if (!addRemote(name, b, "hals: ")) return true;
        // the pid as servicemanager's debugPid, and the uid the system server finds for it (Process.getUidForPid: the broker's record, Rpc.serve; the kernel would answer the sandbox's)
        int pid = Binder.getCallingPid();
        D.log("hals: " + name + " added by uid " + uid + " pid " + pid + " (getUidForPid " + android.os.Process.getUidForPid(pid) + ")");
        notifyAdded(name, b);
        return true;
    }

    /** The service manager of another card's allocator, which adds itself under the name of the world's: its own is handed out to the apps of that card alone. */
    private static final class CardSm extends Broker.Sm {
        final String card;
        private IBinder service;
        CardSm(String card) { this.card = card; }
        @Override public synchronized void addService(String n, IBinder b, boolean iso, int prio) {
            if (!n.equals(ALLOCATOR)) throw new SecurityException("addService " + n + " not allowed for a card's allocator");
            service = b;
            notifyAll();
        }
        /** ... once it has added itself: a caller is an app that is about to draw */
        synchronized IBinder service() {
            for (long end = System.nanoTime() + 10_000_000_000L; (service == null || !service.isBinderAlive()) && System.nanoTime() < end; )
                try { wait(100); } catch (InterruptedException e) { Thread.currentThread().interrupt(); return null; }
            if (service == null) D.warn("hals: no allocator of the card " + card);
            return service;
        }
    }
    private static final Map<String, Rc> ALLOCATORS = new HashMap<>();   // by card
    private static int allocators;

    /** The allocator of the apps that draw with a card of their own (ahl.Cards): AOSP's program again, unchanged, with that card. Windows' buffers it puts where the world's card reaches them. */
    static IBinder allocator(String card) {
        Rc s;
        synchronized (Hals.class) {
            start(ALLOCATOR);   // (reads the rc files)
            s = ALLOCATORS.get(card);
            if (s == null) {
                Rc world = services.stream().filter(r -> r.name.equals(GRALLOC)).findFirst().orElse(null);
                if (world == null) { D.warn("hals: no service " + GRALLOC + " for the card " + card); return null; }
                Rc of = s = new Rc(world.name + "-card" + ++allocators, world.argv, world.uid);
                of.gpu = world.gpu; of.seclabel = world.seclabel;
                of.cards = new CardSm(card);
                ALLOCATORS.put(card, of);
                try { LAUNCHER.submit(() -> { launch(of); return null; }).get(); }
                catch (InterruptedException | java.util.concurrent.ExecutionException e) {
                    ALLOCATORS.remove(card);
                    D.warn("hals: cannot start " + of.name + ": " + (e.getCause() != null ? e.getCause() : e));
                    return null;
                }
            }
        }
        return s.cards.service();
    }

    /** No app draws with the card any more: a laptop's can sleep. Buffers live on without their allocator. */
    static void endAllocator(String card) {
        synchronized (Hals.class) {
            Rc s = ALLOCATORS.remove(card);
            if (s == null) return;
            s.stopped = true; s.restarting = false;
            if (s.process != null) s.process.destroyForcibly();
        }
    }

    private static final Map<String, IBinder.DeathRecipient> DEATHS = new ConcurrentHashMap<>();

    /** servicemanager's addService for another process's service: kept with the serving pid until it dies (linkToDeath; logged "WHO NAME died"); one with client callbacks is kept by them (ClientCallbacks.added). False: dead already. */
    static boolean addRemote(String name, IBinder b, String who) {
        int pid = Binder.getCallingPid();
        if (ClientCallbacks.added(name, b, pid, !CALLBACKS.getOrDefault(name, List.of()).isEmpty())) { PIDS.put(name, pid); return true; }
        Broker.SERVICES.put(name, b);
        PIDS.put(name, pid);
        IBinder.DeathRecipient died = new IBinder.DeathRecipient() {
            @Override public void binderDied() {
                if (!Broker.SERVICES.remove(name, b)) return;
                DEATHS.remove(name, this); PIDS.remove(name, pid); D.warn(who + name + " died");
            }
        };
        try { b.linkToDeath(died, 0); }
        catch (android.os.RemoteException e) { Broker.SERVICES.remove(name, b); PIDS.remove(name, pid); return false; }
        DEATHS.put(name, died);
        return true;
    }

    static void forget(String name, IBinder b) {
        IBinder.DeathRecipient died = DEATHS.remove(name);
        if (died != null) b.unlinkToDeath(died, 0);
        Broker.SERVICES.remove(name, b);
    }

    static void forgetPid(String name) { PIDS.remove(name); }

    /** servicemanager's notification of an added service to those registered for its name (also for native services: AudioService waits for media.audio_policy) */
    static void notifyAdded(String name, IBinder b) {
        for (IServiceCallback c : CALLBACKS.getOrDefault(name, List.of())) {
            // none of the callbacks' results stops the add, as in servicemanager
            try { c.onRegistration(name, b); } catch (android.os.RemoteException | RuntimeException e) {
                D.warn("hals: callback for " + name + " dropped: " + e); CALLBACKS.get(name).remove(c);
            }
        }
    }

    /** servicemanager's binderDied for the callbacks: those of an ended process go */
    private static final IBinder.DeathRecipient CALLBACK_DIED = new IBinder.DeathRecipient() {
        @Override public void binderDied() { }
        @Override public void binderDied(IBinder who) { for (List<IServiceCallback> l : CALLBACKS.values()) l.removeIf(x -> x.asBinder() == who); }
    };

    static void registerForNotifications(String name, IServiceCallback c) {
        try { c.asBinder().linkToDeath(CALLBACK_DIED, 0); } catch (android.os.RemoteException e) { return; }
        CALLBACKS.computeIfAbsent(name, n -> new java.util.concurrent.CopyOnWriteArrayList<>()).add(c);
        IBinder b = Broker.SERVICES.get(name);
        if (b == null) b = ClientCallbacks.get(name);
        if (b != null) { try { c.onRegistration(name, b); } catch (android.os.RemoteException e) { CALLBACKS.get(name).remove(c); } }
    }

    static void unregisterForNotifications(String name, IServiceCallback c) {
        List<IServiceCallback> l = CALLBACKS.get(name);
        if (l != null && l.removeIf(x -> x.asBinder() == c.asBinder())) c.asBinder().unlinkToDeath(CALLBACK_DIED, 0);
    }

    /** init's restart_period, from start to start; doubled up to the longest for a service that ends again and again (NAMED DEVIATION: init stays at 5 s; a HAL aborting at every start filled the desktop with crash reports), the first again after a quiet run. */
    private static final long RESTART_PERIOD_MS = 5000, RESTART_PERIOD_MAX_MS = 60_000, QUIET_RUN_MS = 4 * 60_000;
    private static final Map<String, Rc> STARTED = new ConcurrentHashMap<>();
    private static final java.util.concurrent.ScheduledExecutorService RESTARTS = java.util.concurrent.Executors.newSingleThreadScheduledExecutor(r -> {
        Thread t = new Thread(r, "hals-restart"); t.setDaemon(true); return t;
    });

    private static synchronized void reaped(Rc s, Process p) {
        if (s.process != p) return;
        s.process = null;
        boolean commanded = s.restart;
        s.restart = false;
        if (s.stopped) { status(s, "stopped"); D.log("hals: " + s.name + " stopped"); return; }
        if (s.oneshot && !commanded) { status(s, "stopped"); D.log("hals: " + s.name + " exited"); return; }
        if (!commanded) {
            boolean quiet = s.period == 0 || android.os.SystemClock.uptimeMillis() - s.started >= QUIET_RUN_MS;
            s.period = quiet ? RESTART_PERIOD_MS : Math.min(2 * s.period, RESTART_PERIOD_MAX_MS);
        }
        s.restarting = true;
        status(s, "restarting");
        long wait = Math.max(0, s.started + (commanded ? RESTART_PERIOD_MS : s.period) - android.os.SystemClock.uptimeMillis());
        D.warn("hals: " + s.name + " exited, restarting in " + wait + " ms");
        for (String name : s.onrestart) restart(name);
        restartIn(s, wait);
    }

    private static void restartIn(Rc s, long wait) {
        RESTARTS.schedule(() -> {
            synchronized (Hals.class) {
                if (!s.restarting || s.stopped) return;
                try { LAUNCHER.submit(() -> { launch(s); return null; }).get(); }
                catch (InterruptedException | java.util.concurrent.ExecutionException e) {
                    D.warn("hals: cannot restart " + s.name + ": " + (e.getCause() != null ? e.getCause() : e));
                    if (SessionEnd.mayStart()) restartIn(s, RESTART_PERIOD_MAX_MS);
                }
            }
        }, wait, java.util.concurrent.TimeUnit.MILLISECONDS);
    }

    /** init's "restart NAME": a running service is killed and starts again (its sandbox ends with its launcher); one about to restart is left to that; a name not started here is none of this world. As init, it returns after the killed process group is reaped, so onrestart commands find the service about to restart, not its next process. */
    private static void restart(String name) {
        if (name.equals("zygote")) { restartZygote(); return; }
        Rc s = STARTED.get(name);
        Process p = s == null ? null : s.process;
        if (p == null || !p.isAlive()) return;
        s.restart = true;
        p.destroyForcibly();
        try { p.waitFor(); } catch (InterruptedException e) { Thread.currentThread().interrupt(); return; }
        reaped(s, p);
    }

    /** init's "restart --only-if-running zygote" (surfaceflinger.rc): system_server and every app end with zygote and start anew. The broker is both, so the world does: init's reboot, which `ahl` answers with the next world. Not while Android shuts down or the session ends. */
    private static void restartZygote() {
        if (!SystemZygote.serves || !android.os.SystemProperties.get("sys.shutdown.requested").isEmpty() || !SessionEnd.mayStart()) return;
        D.warn("hals: zygote restarts, and the world with it");
        try { android.os.SystemProperties.set("sys.powerctl", "reboot,ahl-zygote"); }
        catch (RuntimeException e) { D.warn("hals: sys.powerctl: " + e); }
    }

    /** init.svc.NAME (Service::NotifyStateChange), which AOSP reads (SystemService.isRunning: IdmapDaemon starts idmap2d only when it is not running) */
    private static void status(Rc s, String state) {
        try { android.os.SystemProperties.set("init.svc." + s.name, state); }
        catch (RuntimeException e) { D.warn("hals: init.svc." + s.name + "=" + state + ": " + e); }
    }

    /** The control messages of init (ctl.start, ctl.stop, ctl.restart NAME) from the property service (ahl_property_area: one NAME=VALUE line per connection) for the native services this world started; handled one after another on their own thread, as init queues them. */

    static void serveControl() throws java.io.IOException {
        Server srv = new Server("/dev/socket/ahl_control", android.net.LocalSocket.SOCKET_STREAM);
        java.util.concurrent.ExecutorService handler = java.util.concurrent.Executors.newSingleThreadExecutor(r -> {
            Thread t = new Thread(r, "hals-control"); t.setDaemon(true); return t;
        });
        D.thread("hals-control-accept", () -> {
            for (android.net.LocalSocket c; (c = srv.accept()) != null; ) {
                try (android.net.LocalSocket cc = c;
                        java.io.BufferedReader r = new java.io.BufferedReader(new java.io.InputStreamReader(cc.getInputStream()))) {
                    String m = r.readLine();
                    int eq = m == null ? -1 : m.indexOf('=');
                    if (eq > 0 && m.substring(0, eq).equals(CONTEXT_OF)) {   // answered here, at once: the property service waits
                        cc.getOutputStream().write((contextOf(m.substring(eq + 1)) + "\n").getBytes(java.nio.charset.StandardCharsets.UTF_8));
                    } else if (eq > 0) handler.execute(() -> control(m.substring(0, eq), m.substring(eq + 1)));
                } catch (java.io.IOException e) { D.warn("hals: control: " + e); }
            }
        });
    }

    /** The property service's question for a sender in the system packages' sandbox ("ahl.context_of=PID"): "UID CONTEXT", the uid the system zygote forked the process for and the SELinux context seapp_contexts gives it: radio for uid radio, nfc for uid nfc, system_app for uid system; AOSP's policy decides each property. "-" for every other uid, "-1 -" without a record. */
    static final String CONTEXT_OF = "ahl.context_of";

    static String contextOf(String pid) {
        int uid;
        try { uid = Rpc.uidOf(Integer.parseInt(pid.trim())); } catch (NumberFormatException e) { uid = -1; }
        if (uid < 0) return uid + " -";
        switch (android.os.UserHandle.getAppId(uid)) {
            case android.os.Process.PHONE_UID: case android.os.Process.NFC_UID: case android.os.Process.SYSTEM_UID: return uid + " " + Broker.context(uid);
            default: return uid + " -";
        }
    }

    private static synchronized void control(String msg, String name) {
        Rc s = STARTED.get(name);
        if (s == null) { D.warn("hals: control message " + msg + "=" + name + " not handled: no service of this world"); return; }
        Process p = s.process;
        switch (msg) {
            case "ctl.start":
                if (p != null && p.isAlive()) return;
                s.stopped = false; s.restarting = false; s.period = 0;
                try { LAUNCHER.submit(() -> { launch(s); return null; }).get(); }
                catch (InterruptedException | java.util.concurrent.ExecutionException e) {
                    D.warn("hals: cannot start " + s.name + ": " + (e.getCause() != null ? e.getCause() : e));
                }
                return;
            case "ctl.stop":
                s.stopped = true; s.restarting = false;
                if (p == null || !p.isAlive()) { status(s, "stopped"); return; }
                p.destroyForcibly();
                try { p.waitFor(); } catch (InterruptedException e) { Thread.currentThread().interrupt(); return; }
                reaped(s, p);
                return;
            case "ctl.restart":
                if (p != null && p.isAlive()) restart(name); else control("ctl.start", name);
                return;
            default:
                D.warn("hals: control message " + msg + "=" + name + " not handled");
        }
    }

    private static void launch(Rc s) throws java.io.IOException {
        // init starts no service while it shuts down
        if (!SessionEnd.mayStart()) throw new java.io.IOException("the session ends: no sandbox for " + s.name);
        // in /dev/socket of the device world, as init's sockets: a path under the data directory can pass the 108 bytes of sockaddr_un (libbinder aborts)
        String sock = "/dev/socket/hal-" + s.name + ".sock";
        String domain = domain(s);
        Broker.serveAt(sock, s.cards != null ? s.cards : Broker.sm, s.uid, 0, domain);
        List<String> cmd = new ArrayList<>(List.of(System.getenv("AHL_N") + "/bin/ahl", "sandbox", "hal", sock, String.valueOf(s.uid)));
        cmd.addAll(s.argv);
        ProcessBuilder pb = new ProcessBuilder(cmd).redirectErrorStream(true);
        if (s.allData) pb.environment().put("AHL_HAL_ALL_DATA", "1");
        if (DATA.containsKey(s.name)) pb.environment().put("AHL_HAL_DATA", DATA.get(s.name));
        if (s.chown) pb.environment().put("AHL_HAL_CHOWN", "1");
        if (s.kill) pb.environment().put("AHL_HAL_PIDS", "1");
        if (s.gpu) pb.environment().put("AHL_HAL_GPU", "1");
        if (s.name.equals("surfaceflinger")) pb.environment().put("AHL_HAL_COMPOSES", "1");
        if (s.cards != null) { pb.environment().put(Cards.CARD, s.cards.card); pb.environment().put(Cards.SHOWN_ELSEWHERE, "1"); }
        if (s.net) pb.environment().put("AHL_HAL_NET", "1");
        if (!s.sockets.isEmpty()) pb.environment().put("AHL_HAL_SOCKETS", s.sockets.trim());
        if (s.display) pb.environment().put("AHL_HAL_DISPLAY", "1");
        if (s.vaapi) pb.environment().put("AHL_HAL_VAAPI", "1");
        if (s.audio) pb.environment().put("AHL_HAL_AUDIO", "1");
        if (s.camera) pb.environment().put("AHL_HAL_CAMERA", "1");
        if (s.sensors) pb.environment().put("AHL_HAL_SENSORS", "1");
        if (s.bluetooth) pb.environment().put("AHL_HAL_BLUETOOTH", "1");
        if (s.location) pb.environment().put("AHL_HAL_LOCATION", "1");
        if (s.modem) pb.environment().put("AHL_HAL_MODEM", "1");
        if (s.fprint) pb.environment().put("AHL_HAL_FPRINT", "1");
        if (s.nfc) pb.environment().put("AHL_HAL_NFC", "1");
        if (domain != null) pb.environment().put("AHL_HAL_DOMAIN", domain);
        Process p = s.process = pb.start();
        D.follow(p, s.name);
        s.started = android.os.SystemClock.uptimeMillis(); s.restarting = false; s.stopped = false; STARTED.put(s.name, s);
        status(s, "running");
        Thread reaper = new Thread(() -> { try { p.waitFor(); reaped(s, p); } catch (InterruptedException e) { } }, "hals-reap-" + s.name);
        reaper.setDaemon(true); reaper.start();
        D.log("hals: started " + s.name + " (" + String.join(" ", s.argv) + ") as uid " + s.uid + (domain != null ? " in " + domain : ", no domain"));
    }

    /** The SELinux domain init gives the service: its seclabel, else the transition from init's domain on its executable's label (Rpc.execDomain). Null where AOSP's policy has none: the service's SELinux checks then run without the policy (external/selinux userspace-policy). */
    private static String domain(Rc s) {
        if (s.seclabel != null) return s.seclabel;
        return Rpc.execDomain(s.argv.get(0));
    }

    private static Set<String> readManifests(File dir) {
        Set<String> r = new HashSet<>();
        File[] fs = dir.listFiles((d, n) -> n.endsWith(".xml"));
        if (fs == null) return r;
        for (File f : fs) try {
            org.w3c.dom.NodeList hals = javax.xml.parsers.DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(f).getElementsByTagName("hal");
            for (int i = 0; i < hals.getLength(); i++) {
                org.w3c.dom.Element h = (org.w3c.dom.Element) hals.item(i);
                String pkg = text(h, "name");
                if ("native".equals(h.getAttribute("format"))) {
                    org.w3c.dom.NodeList in = h.getElementsByTagName("instance");
                    for (int k = 0; k < in.getLength(); k++) r.add(pkg + "/" + in.item(k).getTextContent().trim());
                    org.w3c.dom.NodeList fq = h.getElementsByTagName("fqname");
                    for (int k = 0; k < fq.getLength(); k++) { String q = fq.item(k).getTextContent().trim(); r.add(pkg + q.substring(q.lastIndexOf('/'))); }
                    continue;
                }
                if (!"aidl".equals(h.getAttribute("format"))) continue;
                org.w3c.dom.NodeList fq = h.getElementsByTagName("fqname");
                for (int j = 0; j < fq.getLength(); j++) r.add(pkg + "." + fq.item(j).getTextContent().trim());
                org.w3c.dom.NodeList itf = h.getElementsByTagName("interface");
                for (int j = 0; j < itf.getLength(); j++) {
                    org.w3c.dom.Element e = (org.w3c.dom.Element) itf.item(j);
                    org.w3c.dom.NodeList in = e.getElementsByTagName("instance");
                    for (int k = 0; k < in.getLength(); k++) r.add(pkg + "." + text(e, "name") + "/" + in.item(k).getTextContent().trim());
                }
            }
        } catch (Exception e) { D.warn("hals: " + f + ": " + e); }
        D.log("hals: declared " + r);
        return r;
    }
    private static String text(org.w3c.dom.Element e, String tag) {
        org.w3c.dom.NodeList l = e.getElementsByTagName(tag);
        return l.getLength() == 0 ? "" : l.item(0).getTextContent().trim();
    }

    /** init services of class early_hal or hal, the one named only, or ("") those with an AIDL interface */
    private static List<Rc> readRcFiles(File dir, String only) {
        List<Rc> r = new ArrayList<>();
        File[] fs = dir.listFiles((d, n) -> n.endsWith(".rc"));
        if (fs == null) return r;
        for (File f : fs) try {
            String name = null, user = "root", aidl = null, sockets = "", seclabel = null; List<String> argv = null, onrestart = new ArrayList<>(); boolean take = false, all = false, own = false, kill = false, gpu = false, net = false, oneshot = false, disabled = false;
            for (String line : Files.readAllLines(f.toPath())) {
                String[] w = line.replaceAll("#.*", "").trim().split("\\s+");
                if (w[0].equals("service") && w.length >= 3 || w[0].equals("on")) {
                    if (name != null && take) r.add(rc(name, argv, user, aidl, all, own, kill, gpu, net, sockets, oneshot, disabled, onrestart, seclabel));
                    name = null;
                }
                if (w[0].equals("service") && w.length >= 3) {
                    name = w[1]; argv = List.of(w).subList(2, w.length); user = "root"; aidl = null; take = name.equals(only); all = false; own = false; kill = false; gpu = false; net = false; sockets = ""; oneshot = false; disabled = false; onrestart = new ArrayList<>(); seclabel = null;
                } else if (name != null && w[0].equals("class"))
                    take = take || (only == null ? List.of(w).contains("hal") || List.of(w).contains("early_hal") : name.equals(only));
                else if (name != null && w[0].equals("user") && w.length > 1) user = w[1];
                else if (name != null && w[0].equals("interface") && w.length > 2 && w[1].equals("aidl")) { aidl = w[2]; take = take || "".equals(only); }
                else if (name != null && w[0].equals("capabilities")) { all = List.of(w).contains("DAC_OVERRIDE"); own = List.of(w).contains("CHOWN"); kill = List.of(w).contains("KILL"); }
                else if (name != null && w[0].equals("group")) { gpu = List.of(w).subList(1, w.length).contains("graphics"); net = List.of(w).subList(1, w.length).contains("inet"); }
                else if (name != null && w[0].equals("socket") && w.length > 3) sockets += " " + w[1] + ":" + w[2] + ":" + w[3];
                else if (name != null && w[0].equals("oneshot")) oneshot = true;
                else if (name != null && w[0].equals("disabled")) disabled = true;
                else if (name != null && w[0].equals("seclabel") && w.length > 1) seclabel = w[1];
                else if (name != null && w[0].equals("onrestart") && w.length > 2 && w[1].equals("restart")) onrestart.add(w[w.length - 1]);
            }
            if (name != null && take) r.add(rc(name, argv, user, aidl, all, own, kill, gpu, net, sockets, oneshot, disabled, onrestart, seclabel));
        } catch (java.io.IOException e) { D.warn("hals: " + f + ": " + e); }
        r.removeIf(Objects::isNull);
        return r;
    }
    private static Rc rc(String name, List<String> argv, String user, String aidl, boolean allData, boolean chown, boolean kill, boolean gpu, boolean net, String sockets,
            boolean oneshot, boolean disabled, List<String> onrestart, String seclabel) {
        Integer uid = AID.get(user);
        if (uid != null) {
            Rc s = new Rc(name, argv, uid); s.aidl = aidl; s.allData = allData; s.chown = chown; s.kill = kill || name.equals("tombstoned"); s.gpu = gpu; s.net = net; s.sockets = sockets;
            s.display = name.equals(COMPOSER); s.vaapi = name.equals(CODEC2); s.audio = name.equals(AUDIO); s.camera = name.equals(CAMERA); s.sensors = name.equals(SENSORS); s.bluetooth = name.equals(BLUETOOTH); s.location = name.equals(GNSS); s.modem = name.equals(RADIO); s.fprint = name.equals(FINGERPRINT); s.nfc = name.equals(NFC); s.oneshot = oneshot; s.disabled = disabled; s.onrestart = onrestart; s.seclabel = seclabel;
            return s;
        }
        D.warn("hals: " + name + " not started: its user " + user + " has no uid here");
        return null;
    }
}

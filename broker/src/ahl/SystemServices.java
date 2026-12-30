package ahl;

import android.os.IBinder;
import com.android.server.LocalServices;
import com.android.server.SystemService;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/** AOSP's system services of services.jar, started by SystemServiceManager in SystemServer's order as data/system-services.txt names them. */
final class SystemServices {
    static android.content.Context ctx;
    private static com.android.server.SystemServiceManager ssm;
    private static com.android.server.utils.TimingsTraceAndSlog trace;
    private static com.android.server.compat.PlatformCompat compat;
    private static com.android.server.pm.Installer installer;
    private static com.android.server.wm.ActivityTaskManagerService atm;
    static com.android.server.am.ActivityManagerService ams;
    private static com.android.server.display.DisplayManagerService display;
    private static com.android.server.pm.PackageManagerService pms;
    private static com.android.server.input.InputManagerService input;
    private static com.android.server.wm.WindowManagerService wm;
    private static com.android.server.net.NetworkManagementService networkManagement;
    private static com.android.server.net.NetworkPolicyManagerService networkPolicy;
    private static com.android.server.VpnManagerService vpnManager;
    private static com.android.server.webkit.WebViewUpdateService webView;
    private static com.android.server.media.router.MediaRouterService mediaRouter;
    private static com.android.server.TelephonyRegistry telephonyRegistry;
    private static com.android.server.MmsServiceBroker mms;
    private static IBinder countryDetector;

    interface Step { void run() throws Throwable; }

    /** Packages of hardware the world does not have are hidden (not installed for the user, their data stays) and shown again in a world that has it: those of the uid radio (TeleService, TelephonyProvider; a modem), the camera app and the NFC app (a contactless reader). Runs before ActivityManagerService starts the persistent apps. */
    static void hardwarePackages() throws android.os.RemoteException {
        android.content.pm.PackageManager pm = ctx.getPackageManager();
        boolean modem = pm.hasSystemFeature(android.content.pm.PackageManager.FEATURE_TELEPHONY);
        for (android.content.pm.ApplicationInfo ai : pm.getInstalledApplications(android.content.pm.PackageManager.MATCH_UNINSTALLED_PACKAGES
                | android.content.pm.PackageManager.MATCH_DISABLED_COMPONENTS))
            if (ai.uid == android.os.Process.PHONE_UID) show(ai.packageName, modem, "modem");
        show("com.android.camera2", pm.hasSystemFeature(android.content.pm.PackageManager.FEATURE_CAMERA)
                || pm.hasSystemFeature(android.content.pm.PackageManager.FEATURE_CAMERA_FRONT), "camera");
        show("com.android.nfc", pm.hasSystemFeature(android.content.pm.PackageManager.FEATURE_NFC), "contactless reader");
    }

    private static void show(String pkg, boolean there, String hardware) throws android.os.RemoteException {
        android.content.pm.IPackageManager ipm = android.app.AppGlobals.getPackageManager();
        if (ipm.getApplicationHiddenSettingAsUser(pkg, 0) != there) return;
        if (ipm.setApplicationHiddenSettingAsUser(pkg, !there, 0))
            D.log("system services: " + pkg + (there ? " shown: the world has a " : " hidden: the world has no ") + hardware);
        else D.log("system services: " + pkg + " not " + (there ? "shown" : "hidden"));
    }

    /** The steps no app runs without, or none safely (permissions, the lock): as on a device, where system_server ends, one that fails ends the world. Another is only reported. */
    private static final java.util.Set<String> NEEDED = java.util.Set.of("ctx", "zygote", "compat", "installer", "urigrants", "access", "atms", "ams", "power",
            "display", "phase_display", "pms", "users", "setsys", "overlay", "resources", "providers", "content", "alarm", "input", "wms", "locksettings", "ready", "boot");

    /** The steps of the list in its order on SystemServer's main thread; one that fails is logged and the next ones go on, unless it is NEEDED. The native services start before the steps, as init starts them before system_server. */
    static void boot(String list) throws Throwable {
        System.loadLibrary("android_servers");
        List<String> want = new java.util.ArrayList<>();
        List<String[]> lines = new java.util.ArrayList<>();
        for (String line : java.nio.file.Files.readAllLines(java.nio.file.Paths.get(list))) {
            String[] w = line.trim().split("\\s+");
            lines.add(w);
            if (w[0].equals("step")) want.add(w[1]);
        }
        int natives = (int) lines.stream().filter(w -> w[0].equals("native")).count(), all = natives + want.size(), done = 0;
        DesktopBuffers.start();
        DesktopDensity.start();
        DesktopDisplay.headless();
        for (String[] w : lines) {
            if (w[0].equals("standin")) { Broker.own(w[1], StandIns.of(w[1], w[2], StandIns.zero(w[3]))); if (w[1].contains("/")) Hals.standIn(w[1]); }
            else if (w[0].equals("native")) { Splash.tell("services " + ++done + " " + all + " native service " + w[1]); Hals.startNative(w[1]); }
        }
        // as ZygoteInit.prefetchStandaloneSystemServerJars: the standalone jars' class loaders, which SystemServerClassLoaderFactory makes none of later (startServiceFromJar: statsd)
        java.lang.reflect.Method loader = Class.forName("com.android.internal.os.SystemServerClassLoaderFactory")
                .getDeclaredMethod("createClassLoader", String.class, ClassLoader.class);
        loader.setAccessible(true);
        String standalone = System.getenv("STANDALONE_SYSTEMSERVER_JARS");
        if (standalone != null) for (String jar : standalone.split(":")) if (!jar.isEmpty()) loader.invoke(null, jar, SystemService.class.getClassLoader());
        Map<String, Step> steps = steps();
        long t0 = System.nanoTime();
        // a step over 8 s: where every thread is, once
        java.util.concurrent.ScheduledExecutorService slow = java.util.concurrent.Executors.newSingleThreadScheduledExecutor(r -> {
            Thread t = new Thread(r, "system-services-watch"); t.setDaemon(true); return t;
        });
        for (String n : want) {
            Splash.tell("services " + (natives + want.indexOf(n) + 1) + " " + all + " system service " + n);
            Step s = steps.get(n);
            if (s == null) throw new IllegalArgumentException(list + ": no step " + n);
            long s0 = System.nanoTime();
            java.util.concurrent.ScheduledFuture<?> w = slow.schedule(() -> {
                StringBuilder b = new StringBuilder("system services: step " + n + " runs 8 s, threads:");
                Thread.getAllStackTraces().forEach((t, st) -> {
                    b.append("\n\"").append(t.getName()).append("\" ").append(t.getState());
                    for (StackTraceElement e : st) b.append("\n  at ").append(e);
                });
                D.log(b.toString());
            }, 8, java.util.concurrent.TimeUnit.SECONDS);
            try {
                s.run();
                D.log("system services: step " + n + " ok " + (System.nanoTime() - s0) / 1000000 + " ms");
            } catch (Throwable e) {
                D.warn("system services: step " + n + " FAILED " + (System.nanoTime() - s0) / 1000000 + " ms: " + android.util.Log.getStackTraceString(e));
                if (NEEDED.contains(n)) throw new IllegalStateException("Android's service step \"" + n + "\" failed, without which nothing runs: the world ends", e);
            }
            w.cancel(false);
        }
        slow.shutdown();
        D.log("system services: " + want.size() + " steps after " + (System.nanoTime() - t0) / 1000000 + " ms");
    }

    /** The main looper runs from here on. */
    static void watched() {
        com.android.server.Watchdog.getInstance().registerSettingsObserver(ctx);
        com.android.server.Watchdog.getInstance().resumeWatchingCurrentThread("start");
    }

    /** The Watchdog asks before it kills this process: run/hung has the next world started after this one (rust/world), as init starts zygote again. */
    private static final class Hang extends android.app.IActivityController.Stub {
        @Override public int systemNotResponding(String what) {
            D.warn("system services: no answer for too long, the world starts anew: " + what);
            try { java.nio.file.Files.writeString(java.nio.file.Path.of(System.getenv("AHL_RUN"), "hung"), ""); }
            catch (java.io.IOException e) { D.warn("system services: run/hung: " + e); }
            return -1;
        }
        // (ActivityManagerService has a controller of its own for the rest)
        @Override public boolean activityStarting(android.content.Intent i, String pkg) { return true; }
        @Override public boolean activityResuming(String pkg) { return true; }
        @Override public boolean appCrashed(String process, int pid, String shortMsg, String longMsg, long time, String stack) { return true; }
        @Override public int appEarlyNotResponding(String process, int pid, String annotation) { return 0; }
        @Override public int appNotResponding(String process, int pid, String stats) { return 0; }
    }

    private static Map<String, Step> steps() {
        Map<String, Step> steps = new HashMap<>();
        steps.put("ctx", SystemServices::context);
        steps.put("zygote", SystemZygote::serveZygote);
        steps.put("art", () -> {
            Class<?> m = Class.forName("android.os.ArtModuleServiceManager");
            call("com.android.server.art.ArtModuleServiceInitializer", "setArtModuleServiceManager", new Class<?>[] {m}, m.getConstructor().newInstance());
        });
        // As SystemServer: an end of the world where its services block each other for 60 s. This thread runs the steps, however slow the machine, and is watched from watched() on.
        steps.put("watchdog", () -> {
            com.android.server.Watchdog w = com.android.server.Watchdog.getInstance();
            w.pauseWatchingCurrentThread("start");
            w.setActivityController(new Hang());
            w.start();
        });
        steps.put("compat", () -> {
            compat = new com.android.server.compat.PlatformCompat(ctx);
            android.os.ServiceManager.addService(android.content.Context.PLATFORM_COMPAT_SERVICE, compat);
            android.os.ServiceManager.addService(android.content.Context.PLATFORM_COMPAT_NATIVE_SERVICE, new com.android.server.compat.PlatformCompatNative(compat));
            call("android.app.AppCompatCallbacks", "install", new Class<?>[] {long[].class, long[].class, boolean.class},
                    android.app.AppCompatCallbacks.CHANGES_DISABLED_FOR_SYSTEM_UID, new long[0], false);
        });
        steps.put("fileintegrity", () -> ssm.startService("com.android.server.security.FileIntegrityService"));
        steps.put("installer", () -> installer = ssm.startService(com.android.server.pm.Installer.class));
        steps.put("deviceidentifiers", () -> ssm.startService(com.android.server.os.DeviceIdentifiersPolicyService.class));
        steps.put("urigrants", () -> ssm.startService(com.android.server.uri.UriGrantsManagerService.Lifecycle.class));
        steps.put("access", () -> {
            LocalServices.addService(com.android.server.pm.permission.PermissionMigrationHelper.class, new com.android.server.pm.permission.PermissionMigrationHelperImpl());
            LocalServices.addService(com.android.server.appop.AppOpMigrationHelper.class, new com.android.server.appop.AppOpMigrationHelperImpl());
            ssm.startService(com.android.server.permission.access.AccessCheckingService.class);
        });
        steps.put("atms", () -> atm = ssm.startService(com.android.server.wm.ActivityTaskManagerService.Lifecycle.class).getService());
        steps.put("ams", () -> {
            ams = com.android.server.am.ActivityManagerService.Lifecycle.startService(ssm, atm);
            ams.setSystemServiceManager(ssm);
            ams.setInstaller(installer);
        });
        steps.put("power", () -> {
            ssm.startService(com.android.server.power.PowerManagerService.class);
            ssm.startService(com.android.server.power.thermal.ThermalManagerService.class);
            ams.initPowerManagement();
        });
        steps.put("lights", () -> ssm.startService(com.android.server.lights.LightsService.class));
        steps.put("display", () -> display = ssm.startService(com.android.server.display.DisplayManagerService.class));
        steps.put("phase_display", () -> ssm.startBootPhase(trace, SystemService.PHASE_WAIT_FOR_DEFAULT_DISPLAY));
        steps.put("pms", () -> {
            com.android.server.pm.verify.domain.DomainVerificationService dv = new com.android.server.pm.verify.domain.DomainVerificationService(
                    ctx, com.android.server.SystemConfig.getInstance(), compat);
            ssm.startService(dv);
            pms = com.android.server.pm.PackageManagerService.main(ctx, installer, dv, false);
            Class<?> du = Class.forName("com.android.server.art.DexUseManagerLocal");
            call(com.android.server.LocalManagerRegistry.class.getName(), "addManager", new Class<?>[] {Class.class, Object.class},
                    du, call(du.getName(), "createInstance", new Class<?>[] {android.content.Context.class}, ctx));
        });
        steps.put("systemzygote", SystemZygote::startSystem);
        steps.put("users", () -> ssm.startService(com.android.server.pm.UserManagerService.LifeCycle.class));
        steps.put("setsys", () -> {
            call("com.android.internal.policy.AttributeCache", "init", new Class<?>[] {android.content.Context.class}, ctx);
            ams.setSystemProcess();
            compat.registerPackageReceiver(ctx);   // the shell's overrides of an app are checked again when it is installed or updated
            com.android.server.Watchdog.getInstance().init(ctx, ams);
        });
        steps.put("overlay", () -> ssm.startService(new com.android.server.om.OverlayManagerService(ctx)));
        steps.put("resources", () -> {
            com.android.server.resources.ResourcesManagerService resources = new com.android.server.resources.ResourcesManagerService(ctx);
            resources.setActivityManagerService(ams);
            ssm.startService(resources);
        });
        steps.put("sensorprivacy", () -> ssm.startService(new com.android.server.sensorprivacy.SensorPrivacyService(ctx)));
        steps.put("sensor", () -> ssm.startService("com.android.server.sensors.SensorService"));
        steps.put("sysconfig", () -> ssm.startService("com.android.server.SystemConfigService"));
        // the health HAL BatteryService asks for (IHealth/default) on the desktop's power state (HealthHal: UPower)
        steps.put("battery", () -> { HealthHal.start(); ssm.startService(com.android.server.BatteryService.class); });
        steps.put("usage", () -> {
            ssm.startService(com.android.server.usage.UsageStatsService.class);
            ams.setUsageStatsManager(LocalServices.getService(android.app.usage.UsageStatsManagerInternal.class));
        });
        steps.put("webview", () -> {
            if (!ctx.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_WEBVIEW)) return;
            android.webkit.WebViewFactory.prepareWebViewInZygote();   // the system server has it from its zygote: the library's address, which it tells the native WebView zygote
            webView = ssm.startService(com.android.server.webkit.WebViewUpdateService.class);
        });
        steps.put("rollback", () -> ssm.startService(com.android.server.rollback.RollbackManagerService.class));
        steps.put("tombstones", () -> {
            ssm.startService(com.android.server.os.NativeTombstoneManagerService.class);
            Crashes.serve();
        });
        steps.put("gpu", () -> ssm.startService("com.android.server.gpu.GpuService"));
        steps.put("keyattestation", () -> {
            ssm.updateOtherServicesStartIndex();   // startOtherServices begins: from here on a further user's start runs in parallel
            android.os.ServiceManager.addService("sec_key_att_app_id_provider", new com.android.server.security.KeyAttestationApplicationIdProviderService(ctx));
        });
        steps.put("keychain", () -> ssm.startService("com.android.server.security.keychain.KeyChainSystemService"));
        steps.put("schedulingpolicy", () -> android.os.ServiceManager.addService("scheduling_policy",
                new com.android.server.os.SchedulingPolicyService()));
        steps.put("telecom", () -> ssm.startService(com.android.server.telecom.TelecomLoaderService.class));
        steps.put("telephonyregistry", () -> android.os.ServiceManager.addService("telephony.registry",
                telephonyRegistry = new com.android.server.TelephonyRegistry(ctx, new com.android.server.TelephonyRegistry.ConfigurationProvider())));
        steps.put("accounts", () -> ssm.startService("com.android.server.accounts.AccountManagerService$Lifecycle"));
        steps.put("content", () -> ssm.startService("com.android.server.content.ContentService$Lifecycle"));
        steps.put("providers", () -> ams.getContentProviderHelper().installSystemProviders());
        steps.put("dropbox", () -> ssm.startService(com.android.server.DropBoxManagerService.class));
        // SystemServer starts it under enhancedConfirmationModeApisEnabled, whose class is not on the class path here; the flag is on (PermissionController asks for the service)
        steps.put("ecm", () -> ssm.startService("com.android.ecm.EnhancedConfirmationService"));
        steps.put("hint", () -> ssm.startService(com.android.server.power.hint.HintManagerService.class));
        steps.put("allowlist", () -> ssm.startService("com.android.server.allowlist.AllowlistService"));
        steps.put("role", () -> {
            com.android.server.LocalManagerRegistry.addManager(com.android.server.role.RoleServicePlatformHelper.class,
                    new com.android.server.policy.role.RoleServicePlatformHelperImpl(ctx));
            ssm.startService("com.android.role.RoleService");
            ssm.startService("com.android.server.supervision.SupervisionService$Lifecycle");
        });
        steps.put("vibrator", () -> ssm.startService("com.android.server.vibrator.VibratorManagerService$Lifecycle"));
        steps.put("multisensory", () -> ssm.startService("com.android.server.multisensory.MultisensoryService$Lifecycle"));
        steps.put("alarm", () -> ssm.startService("com.android.server.alarm.AlarmManagerService"));
        steps.put("input", () -> input = ssm.startService(com.android.server.input.InputManagerService.Lifecycle.class).getService());
        steps.put("devicestate", () -> ssm.startService(com.android.server.devicestate.DeviceStateManagerService.class));
        steps.put("cameraproxy", () -> {
            if (!android.os.SystemProperties.getBoolean("config.disable_cameraservice", false))
                ssm.startService("com.android.server.camera.CameraServiceProxy");
        });
        steps.put("wms", () -> {
            ssm.startBootPhase(trace, SystemService.PHASE_WAIT_FOR_SENSOR_SERVICE);
            wm = com.android.server.wm.WindowManagerService.main(ctx, input, true, new com.android.server.policy.PhoneWindowManager(), atm);
            android.os.ServiceManager.addService(android.content.Context.WINDOW_SERVICE, wm, false,
                    1 | 1 << 1 | 1 << 4 /* DUMP_FLAG_PRIORITY_CRITICAL, _HIGH, DUMP_FLAG_PROTO */);
            ams.setWindowManager(wm);
            wm.onInitReady();
            input.setWindowManagerCallbacks(wm.getInputManagerCallback());
            input.start();
            display.windowManagerAndInputReady();
            DesktopTasks.serve(atm, ctx);
        });
        steps.put("ipmetrics", () -> ssm.startService(com.android.server.connectivity.IpConnectivityMetrics.class));
        steps.put("watchlist", () -> ssm.startService(com.android.server.net.watchlist.NetworkWatchlistService.Lifecycle.class));
        steps.put("pinner", () -> ssm.startService(com.android.server.pinner.PinnerService.class));
        steps.put("appintegrity", () -> ssm.startService("com.android.server.integrity.AppIntegrityManagerService"));
        steps.put("logcat", () -> ssm.startService(com.android.server.logcat.LogcatManagerService.class));
        steps.put("appinteraction", () -> ssm.startService("com.android.server.appinteraction.AppInteractionManagerService"));
        steps.put("appfunction", () -> ssm.startService("com.android.server.appfunctions.AppFunctionManagerService"));
        steps.put("pccsandbox", () -> ssm.startService(com.android.server.privatecompute.PccSandboxManagerService.class));
        steps.put("advancedprotection", () -> ssm.startService("com.android.server.security.advancedprotection.AdvancedProtectionService$Lifecycle"));
        steps.put("inputmethod", () -> ssm.startService(new com.android.server.inputmethod.InputMethodManagerService.Lifecycle(ctx, false)));
        steps.put("accessibility", () -> ssm.startService("com.android.server.accessibility.AccessibilityManagerService$Lifecycle"));
        steps.put("displayready", () -> wm.displayReady());
        steps.put("storage", () -> {
            ssm.startService("com.android.server.StorageManagerService$Lifecycle");
            android.os.storage.IStorageManager.Stub.asInterface(android.os.ServiceManager.getService("mount")).registerListener(Shell.STORAGE);
        });
        steps.put("storagestats", () -> ssm.startService("com.android.server.usage.StorageStatsService$Lifecycle"));
        steps.put("files", () -> ssm.startService("com.android.server.files.FileService"));
        steps.put("uimode", () -> ssm.startService("com.android.server.UiModeManagerService"));
        steps.put("locale", () -> ssm.startService("com.android.server.locales.LocaleManagerService"));
        steps.put("appwindowlayout", () -> ssm.startService("com.android.server.appwindowlayout.AppWindowLayoutSettingsService"));
        steps.put("hibernation", () -> ssm.startService(com.android.server.apphibernation.AppHibernationService.class));
        steps.put("artmanager", () -> call("com.android.server.pm.DexOptHelper", "initializeArtManagerLocal",
                new Class<?>[] {android.content.Context.class, com.android.server.pm.PackageManagerService.class}, ctx, pms));
        steps.put("updatepackages", () -> pms.updatePackagesIfNeeded());
        steps.put("locksettings", () -> ssm.startService("com.android.server.locksettings.LockSettingsService$Lifecycle"));
        steps.put("devicepolicy", () -> ssm.startService("com.android.server.devicepolicy.DevicePolicyManagerService$Lifecycle"));
        steps.put("voiceinteraction", () -> ssm.startService("com.android.server.voiceinteraction.VoiceInteractionManagerService"));
        steps.put("attention", () -> {
            if (com.android.server.attention.AttentionManagerService.isServiceConfigured(ctx)
                    || com.android.server.attention.AttentionManagerService.isInteractionProviderServiceEnabled(ctx))
                ssm.startService(com.android.server.attention.AttentionManagerService.class);
        });
        steps.put("statusbar", () -> {
            com.android.server.statusbar.StatusBarManagerService statusBar = new com.android.server.statusbar.StatusBarManagerService(ctx);
            statusBar.publishGlobalActionsProvider();
            android.os.ServiceManager.addService(android.content.Context.STATUS_BAR_SERVICE, statusBar, false,
                    1 << 2 | 1 << 4);
        });
        steps.put("texttospeech", () -> ssm.startService("com.android.server.texttospeech.TextToSpeechManagerService"));
        steps.put("speechrecognition", () -> ssm.startService("com.android.server.speech.SpeechRecognitionManagerService"));
        steps.put("deviceidle", () -> ssm.startService("com.android.server.DeviceIdleController"));
        steps.put("netmanagement", () -> {
            networkManagement = com.android.server.net.NetworkManagementService.create(ctx);
            android.os.ServiceManager.addService(android.content.Context.NETWORKMANAGEMENT_SERVICE, networkManagement);
        });
        steps.put("fonts", () -> ssm.startService(new com.android.server.graphics.fonts.FontManagerService.Lifecycle(ctx, false)));
        steps.put("textservices", () -> ssm.startService("com.android.server.textservices.TextServicesManagerService$Lifecycle"));
        steps.put("textclassification", () -> {
            if (!android.os.SystemProperties.getBoolean("config.disable_systemtextclassifier", false))
                ssm.startService("com.android.server.textclassifier.TextClassificationManagerService$Lifecycle");
        });
        steps.put("networkscore", () -> ssm.startService("com.android.server.NetworkScoreService$Lifecycle"));
        steps.put("netpolicy", () -> {
            call("android.net.TrafficStats", "init", new Class<?>[] {android.content.Context.class}, ctx);
            networkPolicy = new com.android.server.net.NetworkPolicyManagerService(ctx, ams, networkManagement);
            android.os.ServiceManager.addService(android.content.Context.NETWORK_POLICY_SERVICE, networkPolicy);
        });
        steps.put("wifi", () -> {
            // SystemServer: WifiService, then WifiScanningService, with FEATURE_WIFI (declared on every desktop; off without a Wi-Fi device, HostWifi); the other Wi-Fi services only with their features, which are not declared
            if (!ctx.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_WIFI)) return;
            String jar = "/apex/com.android.wifi/javalib/service-wifi.jar";
            ssm.startServiceFromJar("com.android.server.wifi.WifiService", jar);
            ssm.startServiceFromJar("com.android.server.wifi.scanner.WifiScanningService", jar);
        });
        steps.put("bluetooth", () -> {
            // SystemServer: with FEATURE_BLUETOOTH, declared on every desktop (a named deviation as Wi-Fi's)
            if (!ctx.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_BLUETOOTH)) return;
            // what the desktop had at the world's start (ahl world): a BlueZ adapter, and whether it is on
            java.util.List<String> desktop = java.nio.file.Files.readAllLines(java.nio.file.Paths.get(System.getenv("AHL_RUN"), "device", "bluetooth"));
            boolean adapter = desktop.contains("adapter");
            // Without an adapter Bluetooth is off and cannot be switched on: AOSP's user restriction DISALLOW_BLUETOOTH of the system user, read by BluetoothManagerService before any start; set at every start without an adapter, cleared with one.
            ctx.getSystemService(android.os.UserManager.class).setUserRestriction(android.os.UserManager.DISALLOW_BLUETOOTH, !adapter,
                    android.os.UserHandle.SYSTEM);
            if (!adapter) D.log("broker: Bluetooth off: the desktop had no Bluetooth adapter at the world's start");
            // Bluetooth follows the desktop's adapter: BluetoothManagerService switches on at the user's start when the setting says so
            android.provider.Settings.Global.putInt(ctx.getContentResolver(), android.provider.Settings.Global.BLUETOOTH_ON, desktop.contains("powered") ? 1 : 0);
            ssm.startServiceFromJar("com.android.server.bluetooth.BluetoothService", "/apex/com.android.bt/javalib/service-bluetooth.jar");
        });
        steps.put("pacproxy", () -> android.os.ServiceManager.addService(android.content.Context.PAC_PROXY_SERVICE,
                new com.android.server.connectivity.PacProxyService(ctx)));
        steps.put("connectivity", () -> {
            // ConnectivityService's BPF maps in memory, set in the class loader of its jar before startServiceFromJar constructs it
            String jar = "/apex/com.android.tethering/javalib/service-connectivity.jar";
            java.lang.reflect.Method loader = Class.forName("com.android.internal.os.SystemServerClassLoaderFactory")
                    .getDeclaredMethod("getOrCreateClassLoader", String.class, ClassLoader.class, boolean.class);
            loader.setAccessible(true);
            BpfMapsInMemory.install((ClassLoader) loader.invoke(null, jar, SystemService.class.getClassLoader(), false));
            ssm.startServiceFromJar("com.android.server.ConnectivityServiceInitializer", jar);
            networkPolicy.bindConnectivityManager();
        });
        steps.put("securitystate", () -> android.os.ServiceManager.addService(android.content.Context.SECURITY_STATE_SERVICE,
                new com.android.server.SecurityStateManagerService(ctx)));
        steps.put("vpnmanager", () -> {
            vpnManager = com.android.server.VpnManagerService.create(ctx);
            android.os.ServiceManager.addService(android.content.Context.VPN_MANAGEMENT_SERVICE, vpnManager);
        });
        steps.put("network", () -> {
            android.os.ServiceManager.addService("network_stack", new NetworkStack(ctx));
            new NetworkAgents(ctx);
        });
        steps.put("bitmapoffload", () -> ssm.startService(com.android.server.bitmapoffload.BitmapOffloadService.class));
        steps.put("contextualmode", () -> ssm.startService(com.android.server.modes.ContextualModeManagerService.class));
        steps.put("notification", () -> {
            // the system's notification channels (ConnectivityService's sign-in notification NETWORK_STATUS; without Wi-Fi no WifiService makes that one)
            ssm.startService(com.android.server.notification.NotificationManagerService.class);
            com.android.internal.notification.SystemNotificationChannels.removeDeprecated(ctx);
            com.android.internal.notification.SystemNotificationChannels.createAll(ctx);
        });
        steps.put("devicestorage", () -> ssm.startService("com.android.server.storage.DeviceStorageMonitorService"));
        steps.put("timedetector", () -> ssm.startService("com.android.server.timedetector.TimeDetectorService$Lifecycle"));
        steps.put("location", () -> ssm.startService("com.android.server.location.LocationManagerService$Lifecycle"));
        steps.put("countrydetector", () -> android.os.ServiceManager.addService(android.content.Context.COUNTRY_DETECTOR,
                countryDetector = (IBinder) Class.forName("com.android.server.CountryDetectorService").getConstructor(android.content.Context.class).newInstance(ctx)));
        steps.put("timezonedetector", () -> ssm.startService("com.android.server.timezonedetector.TimeZoneDetectorService$Lifecycle"));
        steps.put("search", () -> {
            if (!ctx.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_WATCH))
                ssm.startService(com.android.server.search.SearchManagerService.Lifecycle.class);
        });
        steps.put("theme", () -> ssm.startService(com.android.server.theming.ThemeManagerService.class));
        steps.put("audio", () -> {
            ssm.startService("com.android.server.audio.AudioService$Lifecycle");
            AppAudio.start(ctx, ams);
        });
        steps.put("soundtriggermiddleware", () -> ssm.startService("com.android.server.soundtrigger_middleware.SoundTriggerMiddlewareService$Lifecycle"));
        // the desktop's MIDI devices are ahl.DesktopMidi's
        steps.put("midi", () -> {
            if (ctx.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_MIDI))
                ssm.startService("com.android.server.midi.MidiService$Lifecycle");
        });
        steps.put("adb", () -> ssm.startService("com.android.server.adb.AdbService$Lifecycle"));
        steps.put("usb", () -> {
            // SystemServer: with FEATURE_USB_HOST (ahl world declares it when the portal had a USB device at the start); devices come from the portal (frameworks/base usb-devices-of-a-portal)
            if (!ctx.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_USB_HOST)) {
                D.log("broker: no USB service (the desktop's USB portal had no device at the world's start)");
                return;
            }
            LocalServices.addService(com.android.server.usb.UsbHostManager.Portal.class, new HostUsb());
            ssm.startService("com.android.server.usb.UsbService$Lifecycle");
        });
        steps.put("hardwareproperties", () -> android.os.ServiceManager.addService(android.content.Context.HARDWARE_PROPERTIES_SERVICE,
                new com.android.server.HardwarePropertiesManagerService(ctx)));
        steps.put("twilight", () -> ssm.startService("com.android.server.twilight.TwilightService"));
        steps.put("jobscheduler", () -> ssm.startService("com.android.server.job.JobSchedulerService"));
        steps.put("soundtrigger", () -> ssm.startService("com.android.server.soundtrigger.SoundTriggerService"));
        steps.put("trust", () -> ssm.startService("com.android.server.trust.TrustManagerService"));
        steps.put("appwidget", () -> {
            if (ctx.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_APP_WIDGETS)
                    || ctx.getResources().getBoolean(com.android.internal.R.bool.config_enableAppWidgetService))
                ssm.startService("com.android.server.appwidget.AppWidgetService");
        });
        steps.put("sensornotification", () -> ssm.startService(com.android.server.SensorNotificationService.class));
        steps.put("certblocklister", () -> new com.android.server.CertBlocklister(ctx));
        steps.put("blobstore", () -> ssm.startService("com.android.server.blob.BlobStoreManagerService"));
        steps.put("dream", () -> ssm.startService("com.android.server.dreams.DreamManagerService"));
        // SystemServer: with FEATURE_PRINTING, which ahl world declares when the desktop has the Print portal
        steps.put("print", () -> {
            if (ctx.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_PRINTING))
                ssm.startService(com.android.server.print.PrintManagerService.class);
        });
        steps.put("attestation", () -> ssm.startService("com.android.server.security.AttestationVerificationManagerService"));
        steps.put("restrictions", () -> ssm.startService(com.android.server.restrictions.RestrictionsManagerService.class));
        steps.put("mediasession", () -> ssm.startService(com.android.server.media.MediaSessionService.class));
        steps.put("mediaresourcemonitor", () -> {
            if (ctx.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_PICTURE_IN_PICTURE))
                ssm.startService("com.android.server.media.MediaResourceMonitorService");
        });
        steps.put("mediarouter", () -> {
            mediaRouter = new com.android.server.media.router.MediaRouterService(ctx);
            android.os.ServiceManager.addService(android.content.Context.MEDIA_ROUTER_SERVICE, mediaRouter);
        });
        // the sensor services start only with their feature; BiometricService and AuthService always, after them
        steps.put("biometric", () -> {
            android.content.pm.PackageManager pm = ctx.getPackageManager();
            if (pm.hasSystemFeature(android.content.pm.PackageManager.FEATURE_FACE)) ssm.startService("com.android.server.biometrics.sensors.face.FaceService");
            if (pm.hasSystemFeature(android.content.pm.PackageManager.FEATURE_IRIS)) ssm.startService("com.android.server.biometrics.sensors.iris.IrisService");
            if (pm.hasSystemFeature(android.content.pm.PackageManager.FEATURE_FINGERPRINT)) ssm.startService("com.android.server.biometrics.sensors.fingerprint.FingerprintService");
            ssm.startService("com.android.server.biometrics.BiometricService");
            ssm.startService("com.android.server.biometrics.AuthService");
        });
        // SystemServer's flags are fixed read only here, their classes not in the boot class path: agent_auth_xdevice_token and secure_lockdown are on
        steps.put("authenticationpolicy", () -> {
            ssm.startService("com.android.server.security.authenticationpolicy.AuthenticationPolicySettingsService");
            ssm.startService("com.android.server.security.authenticationpolicy.SecureLockDeviceService$Lifecycle");
            ssm.startService("com.android.server.security.authenticationpolicy.AuthenticationPolicyService");
        });
        steps.put("shortcut", () -> {
            ssm.startService("com.android.server.pm.ShortcutService$Lifecycle");
            ssm.startService("com.android.server.pm.LauncherAppsService");
            DesktopEntries.shortcuts(ctx);
        });
        steps.put("crossprofileapps", () -> ssm.startService("com.android.server.pm.CrossProfileAppsService"));
        steps.put("people", () -> ssm.startService("com.android.server.people.PeopleService"));
        steps.put("playbackmetrics", () -> ssm.startService("com.android.server.media.metrics.MediaMetricsManagerService"));
        steps.put("installcontrol", () -> {
            if (android.os.SystemProperties.getBoolean("ro.system_settings.service.backgound_install_control_enabled", true))
                ssm.startService("com.android.server.pm.BackgroundInstallControlService");
        });
        steps.put("mediaprojection", () -> ssm.startService("com.android.server.media.projection.MediaProjectionManagerService"));
        steps.put("colordisplay", () -> ssm.startService(com.android.server.display.color.ColorDisplayService.class));
        steps.put("grammatical", () -> ssm.startService("com.android.server.grammaticalinflection.GrammaticalInflectionService"));
        steps.put("slice", () -> {
            if (!ctx.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_SLICES_DISABLED))
                ssm.startService("com.android.server.slice.SliceManagerService$Lifecycle");
        });
        steps.put("stats", () -> ssm.startServiceFromJar("com.android.server.stats.StatsCompanion$Lifecycle",
                "/apex/com.android.os.statsd/javalib/service-statsd.jar"));
        steps.put("profiling", () -> ssm.startServiceFromJar("android.os.profiling.ProfilingService$Lifecycle",
                "/apex/com.android.profiling/javalib/service-profiling.jar"));
        steps.put("sdksandbox", () -> ssm.startService("com.android.server.sdksandbox.SdkSandboxManagerService$Lifecycle"));
        steps.put("companion", () -> {
            if (ctx.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_COMPANION_DEVICE_SETUP))
                ssm.startService("com.android.server.companion.CompanionDeviceManagerService");
        });
        steps.put("taskcontinuity", () -> ssm.startService("com.android.server.companion.datatransfer.continuity.TaskContinuityManagerService"));
        steps.put("virtualdevice", () -> {
            if (ctx.getResources().getBoolean(com.android.internal.R.bool.config_enableVirtualDeviceManager))
                ssm.startService("com.android.server.companion.virtual.VirtualDeviceManagerService");
        });
        // With the telephony feature: "imms", whose MMS app (com.android.mms.service) the world does not have: an app's MMS fails
        steps.put("mms", () -> {
            if (ctx.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_TELEPHONY))
                mms = ssm.startService(com.android.server.MmsServiceBroker.class);
        });
        steps.put("autofill", () -> {
            if (ctx.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_AUTOFILL))
                ssm.startService("com.android.server.autofill.AutofillManagerService");
        });
        steps.put("credential", () -> {
            if (ctx.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_CREDENTIALS)
                    && (Boolean) call("android.provider.DeviceConfig", "getBoolean", new Class<?>[] {String.class, String.class, boolean.class},
                            "credential_manager", "enable_credential_manager", true))
                ssm.startService("com.android.server.credentials.CredentialManagerService");
        });
        steps.put("clipboard", () -> ssm.startService(com.android.server.clipboard.ClipboardService.class));
        steps.put("selectiontoolbar", () -> ssm.startService("com.android.server.selectiontoolbar.SelectionToolbarManagerService"));
        steps.put("appbinding", () -> ssm.startService("com.android.server.appbinding.AppBindingService$Lifecycle"));
        steps.put("contentrestriction", () -> ssm.startService("com.android.server.contentrestriction.ContentRestrictionService$Lifecycle"));
        steps.put("mediacommunication", () -> ssm.startService("com.android.server.media.MediaCommunicationService"));
        // SystemServer's condition (sensitiveNotificationAppProtection || sensitiveContentAppProtection) is fixed here: both flags are fixed read only, their classes not in the boot class path; the view flag is on (ViewRootImpl asks this service)
        steps.put("sensitivecontent", () -> ssm.startService("com.android.server.SensitiveContentProtectionManagerService"));
        steps.put("ready", () -> {
            com.android.internal.widget.ILockSettings ls = com.android.internal.widget.ILockSettings.Stub.asInterface(android.os.ServiceManager.getService("lock_settings"));
            if (ls != null) ls.systemReady();
            ssm.startBootPhase(trace, SystemService.PHASE_LOCK_SETTINGS_READY);
            ssm.startBootPhase(trace, SystemService.PHASE_SYSTEM_SERVICES_READY);
            wm.systemReady();
            // the system context before the configuration change of wm.systemReady reaches it
            android.util.DisplayMetrics metrics = new android.util.DisplayMetrics();
            ctx.getDisplay().getMetrics(metrics);
            ctx.getResources().updateConfiguration(wm.computeNewConfiguration(android.view.Display.DEFAULT_DISPLAY), metrics);
            if (ctx.getTheme().getChangingConfigurations() != 0) ctx.getTheme().rebase();
            ssm.startService(com.android.server.policy.PermissionPolicyService.class);
            pms.systemReady();
            display.systemReady(false);
            ssm.startService("com.android.server.app.GameManagerService$Lifecycle");
            GameModes.started(ctx);
            // its flags are on (fixed read only), and the product declares FEATURE_BLUETOOTH_LE
            if (ctx.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_BLUETOOTH_LE))
                ssm.startServiceFromJar("com.android.server.ranging.RangingService", "/apex/com.android.uwb/javalib/service-ranging.jar");
            ssm.startBootPhase(trace, SystemService.PHASE_DEVICE_SPECIFIC_SERVICES_READY);
            ssm.startService("com.android.safetycenter.SafetyCenterService");
            ssm.startService("com.android.server.appsearch.AppSearchModule$Lifecycle");
            ssm.startService("com.android.server.compat.overrides.AppCompatOverridesService$Lifecycle");
            ssm.startService("com.android.server.healthconnect.HealthConnectManagerService");
            ams.systemReady(() -> {
                try { hardwarePackages(); }
                catch (Throwable e) { D.warn("system services: packages of hardware: " + android.util.Log.getStackTraceString(e)); }
                ssm.startBootPhase(trace, SystemService.PHASE_ACTIVITY_MANAGER_READY);
                AudioDevices.start(ctx);   // as UsbService and InputManagerService in this phase: AudioService broadcasts for a device, which AMS refuses before
                ams.startObservingNativeCrashes();
                try { ams.setAppOpsPolicy(new com.android.server.policy.AppOpsPolicy(ctx)); }
                catch (Throwable e) { D.warn("system services: app ops policy: " + android.util.Log.getStackTraceString(e)); }
                // the WebView provider's preparation (relro files) on the init thread pool, done before PHASE_THIRD_PARTY_APPS_CAN_START
                java.util.concurrent.Future<?> webViewPrep = webView == null ? null
                        : com.android.server.SystemServerInitThreadPool.submit(webView::prepareWebViewInSystemServer, "WebViewFactoryPreparation");
                java.util.concurrent.CountDownLatch np = null;
                try {
                    networkManagement.systemReady();
                    np = networkPolicy.networkScoreAndNetworkManagementServiceReady();
                    ctx.getSystemService(android.net.ConnectivityManager.class).systemReady();
                } catch (Throwable e) { D.warn("system services: network services ready: " + android.util.Log.getStackTraceString(e)); }
                try { if (vpnManager != null) vpnManager.systemReady(); }
                catch (Throwable e) { D.warn("system services: VPN manager ready: " + android.util.Log.getStackTraceString(e)); }
                try { networkPolicy.systemReady(np); }
                catch (Throwable e) { D.warn("system services: network policy ready: " + android.util.Log.getStackTraceString(e)); }
                if (webViewPrep != null) com.android.internal.util.ConcurrentUtils.waitForFutureNoInterrupt(webViewPrep, "WebViewFactoryPreparation");
                ssm.startBootPhase(trace, SystemService.PHASE_THIRD_PARTY_APPS_CAN_START);
                try {
                    if (countryDetector != null) {   // systemRunning is package private
                        java.lang.reflect.Method m = countryDetector.getClass().getDeclaredMethod("systemRunning");
                        m.setAccessible(true); m.invoke(countryDetector);
                    }
                }
                catch (Throwable e) { D.warn("system services: country detector running: " + android.util.Log.getStackTraceString(e)); }
                // TetheringManager's service, in this process (packages/modules/Connectivity tethering-in-the-system-process)
                try {
                    android.net.ConnectivityModuleConnector.getInstance().init(ctx);
                    android.net.ConnectivityModuleConnector.getInstance().startModuleService("android.net.ITetheringConnector",
                            android.net.NetworkStack.PERMISSION_MAINLINE_NETWORK_STACK, service -> android.os.ServiceManager.addService(android.content.Context.TETHERING_SERVICE,
                                    service, false, 1 << 1 | 1 << 2 /* DUMP_FLAG_PRIORITY_HIGH, _NORMAL */));
                } catch (Throwable e) { D.warn("system services: tethering: " + android.util.Log.getStackTraceString(e)); }
                // TelephonyRegistry hears default subscription changes (ACTION_DEFAULT_SUBSCRIPTION_CHANGED), else a listener gets no change after its first state
                try { if (telephonyRegistry != null) telephonyRegistry.systemRunning(); }
                catch (Throwable e) { D.warn("system services: telephony registry running: " + android.util.Log.getStackTraceString(e)); }
                try { if (mediaRouter != null) mediaRouter.systemRunning(); }
                catch (Throwable e) { D.warn("system services: media router running: " + android.util.Log.getStackTraceString(e)); }
                try { if (mms != null) mms.systemRunning(); }
                catch (Throwable e) { D.warn("system services: MMS broker running: " + android.util.Log.getStackTraceString(e)); }
            }, trace);
            // the synthetic password of unsecured users (first boot: user 0), before the user can be unlocked
            Class<?> lsc = Class.forName("com.android.server.locksettings.LockSettingsInternal");
            Object lsi = LocalServices.getService(lsc);
            if (lsi != null) lsc.getMethod("onThirdPartyAppsStarted").invoke(lsi);
            // startSystemUi: no SystemUI; WindowManager binds its keyguard (config_keyguardComponent: AhlDesktopFiles' DesktopKeyguard)
            wm.onSystemUiStarted();
        });
        // the product's upgrade steps of the settings of an older world
        steps.put("settingsupgrade", () -> SettingsUpgrade.run(ctx));
        // Android's colors from the desktop's accent color
        steps.put("desktoptheme", () -> DesktopTheme.start(ctx));
        // No home activity whose first idle ends the boot (checkFinishBootingLocked -> postFinishBooting): AMS' entry of that path. finishBooting gives phase 1000 and unlocks user 0 if it has no credential; a secured user once DesktopKeyguard verified its credential.
        steps.put("boot", () -> {
            // The world starts with the app the user opens, not once a day as a device boots: ActivityManagerService ends processes over config_customizedMaxCachedProcesses from the start, not 10 minutes after unlock. AOSP has the value only as a device config flag, set here.
            call("android.provider.DeviceConfig", "setProperty", new Class<?>[] {String.class, String.class, String.class, boolean.class},
                    "activity_manager", "no_kill_cached_processes_post_boot_completed_duration_millis", "0", false);
            // No download of the list of certificate logs (Certificate Transparency): Google no longer updates the format this Android reads, Conscrypt takes no list older than 70 days. CertificateTransparencyService reads the flag at boot completed.
            call("android.provider.DeviceConfig", "setProperty", new Class<?>[] {String.class, String.class, String.class, boolean.class},
                    "network_security", "CertificateTransparencyLogList__service_enabled", "false", false);
            ams.bootAnimationComplete();
            DesktopIdle.beforeBoot(ctx);
            java.lang.reflect.Method m = com.android.server.am.ActivityManagerService.class.getDeclaredMethod("ensureBootCompleted");
            m.setAccessible(true);
            m.invoke(ams);
        });
        // Android's display follows the desktop session (idle, screen saver, locked, sleep) through goToSleep and wakeUp; while Android keeps its display on, the desktop does not go idle
        steps.put("desktopidle", () -> DesktopIdle.start(ctx));
        // the desktop is the key of Android's screen lock (the Secret portal's secret)
        steps.put("desktopkey", () -> DesktopKey.start(ctx));
        // the desktop's time zone, dark theme and language, set as a user sets them in Settings
        steps.put("desktopstate", () -> DesktopState.start(ctx));
        // SystemUI's notification listener and status bar, with the desktop's notification service as their surface
        steps.put("desktopnotify", () -> DesktopNotifications.start(ctx));
        steps.put("desktopmedia", () -> DesktopMedia.start(ctx));
        steps.put("desktopclipboard", () -> DesktopClipboard.start(ctx));
        steps.put("desktopdrag", DesktopDrag::start);
        // MediaProvider learns of the desktop's changes in Download, Documents, Pictures, Music and Movies
        steps.put("desktopfolders", () -> DesktopFolders.start(ctx));
        steps.put("desktopinput", DesktopInput::start);
        // whether AHL's NFC HAL looks for tags: only while an app's window is shown
        steps.put("hostnfc", () -> HostNfc.start(ctx));
        // the world ends with the desktop session (logind's PrepareForShutdown, the end of the portal's session): AOSP's shutdown, and no sandbox starts any more
        steps.put("sessionend", () -> SessionEnd.start(ctx));
        steps.put("desktopapp", () -> DesktopApp.start(ctx));
        steps.put("desktoptray", () -> DesktopTray.start(ctx));
        return steps;
    }

    /** SystemServer.run's setup as far as the services need it */
    private static void context() throws Throwable {
        android.content.pm.PackageItemInfo.forceSafeLabels();
        android.os.BaseBundle.setShouldDefuse(true);   // a Bundle of an app that does not unparcel here is empty, no exception in the service
        android.os.Parcel.setStackTraceParceling(true);
        Class<?> shm = Class.forName("com.android.internal.os.ApplicationSharedMemory");
        call(shm.getName(), "setInstance", new Class<?>[] {shm}, call(shm.getName(), "create", new Class<?>[0]));
        android.app.ActivityThread at = android.app.ActivityThread.systemMain();
        ctx = at.getSystemContext();
        ctx.setTheme(com.android.internal.R.style.Theme_DeviceDefault_System);
        at.getSystemUiContext().setTheme(com.android.internal.R.style.Theme_DeviceDefault_System);
        android.app.ActivityThread.initializeMainlineModules();
        ssm = new com.android.server.SystemServiceManager(ctx);
        LocalServices.addService(com.android.server.SystemServiceManager.class, ssm);
        call("com.android.server.SystemServerInitThreadPool", "start", new Class<?>[0]);
        trace = new com.android.server.utils.TimingsTraceAndSlog("SystemServerTiming");
        // The Perfetto producer (else a later DataSource.register aborts: "Tracing not initialized")
        Class<?> ia = Class.forName("android.tracing.perfetto.InitArguments");
        call("android.tracing.perfetto.Producer", "init", new Class<?>[] {ia},
                ia.getConstructor(int.class, int.class).newInstance(ia.getField("PERFETTO_BACKEND_SYSTEM").getInt(null), 4 * 1024));
        android.os.SystemProperties.set("sys.system_server.start_count", "1");
    }

    /** WindowManager's display is on, at the latest after its boot timeout of 30 s. A task's surface made before has no bounds (Task.updateSurfaceSize): its window would be as large as the display. */
    private static volatile boolean displayOn;
    static void awaitDisplay() throws ReflectiveOperationException, InterruptedException {
        if (displayOn) return;
        java.lang.reflect.Method m = atm.getClass().getDeclaredMethod("getTransitionController");
        m.setAccessible(true);
        Object transitions = m.invoke(atm);
        java.lang.reflect.Field waiting = transitions.getClass().getDeclaredField("mIsWaitingForDisplayEnabled");
        waiting.setAccessible(true);
        long t0 = System.nanoTime();
        int i = 0;
        for (; i < 7000 && waiting.getBoolean(transitions); i++) Thread.sleep(5);
        if (!displayOn) D.log("system services: " + (i < 7000 ? "the display is on" : "the display is not on") + " after " + D.ms(t0) + " ms");
        if (!displayOn) reportWindows(t0);
        displayOn = true;
        DesktopIdle.displayOn();   // before the first command starts an app
    }

    /** SurfaceFlinger tells the input dispatcher of windows only since its boot finished, with a next frame: an app that drew its only one before would get no focus, key or click. This brings that frame */
    private static void reportWindows(long since) {
        new android.view.SurfaceControl.Transaction()
                .addWindowInfosReportedListener(() -> D.log("system services: the input dispatcher has the windows after " + D.ms(since) + " ms")).apply();
    }

    /** The packages' data directories are made (PackageManagerService does it on its own thread from its constructor on) */
    static void packagesReady() { pms.waitForAppDataPrepared(); }

    static Object call(String cls, String name, Class<?>[] types, Object... args) throws Throwable {
        java.lang.reflect.Method m = Class.forName(cls).getDeclaredMethod(name, types);
        m.setAccessible(true);
        try { return m.invoke(null, args); } catch (java.lang.reflect.InvocationTargetException e) { throw e.getCause(); }
    }
}

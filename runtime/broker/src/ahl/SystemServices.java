package ahl;

import android.os.IBinder;
import com.android.server.LocalServices;
import com.android.server.SystemService;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * AOSP's system services of services.jar, started in the broker by AOSP's SystemServiceManager in SystemServer's order,
 * as the switch-on list (data/system-services.txt) names them (AHL draft 7.2 §4, model L).
 */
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
    private static com.android.server.media.MediaRouterService mediaRouter;
    private static com.android.server.TelephonyRegistry telephonyRegistry;
    private static com.android.server.MmsServiceBroker mms;

    interface Step { void run() throws Throwable; }

    /** The steps of list (data/system-services.txt) in its order, on this thread (SystemServer's main thread): each as
     *  SystemServer does it at the line the list names; the stand-ins first. A failing step is logged with its stack and
     *  the next ones go on (AOSP's SystemServer would end). The native services start before the steps, as init starts
     *  them before system_server (their binders arrive while the steps run; a step that needs one waits for it). */
    /** The packages of the uid radio (AOSP's TeleService and TelephonyProvider: the phone process) are hidden at the
     *  start of a world without a modem (no FEATURE_TELEPHONY: device-world.sh), as if not installed for the user, and shown
     *  again at the start of a world that has one; their data stays (owner's decision P2 of 18.12.2026: no phone process
     *  without a modem). Before ActivityManagerService starts the persistent ones (its systemReady: startPersistentApps after
     *  the callback; AOSP keeps carrier apps from running at PackageManagerService.systemReady, CarrierAppUtils), where the
     *  package's broadcasts may be sent (a package shown again: PACKAGE_ADDED; "Cannot broadcast before boot completed" at
     *  PackageManagerService.systemReady, run R12D b2). Not as CarrierAppUtils does it (uninstalled for the user: their data goes, the SIMs' and
     *  later the messages' database) and not disabled: getPersistentApplications ignores the enabled state, AMS started a
     *  disabled TeleService (run R12D b1); a hidden package is not installed for it (PackageInfoUtils.checkUseInstalledOrHidden). */
    static void telephonyPackages() throws android.os.RemoteException {
        android.content.pm.PackageManager pm = ctx.getPackageManager();
        android.content.pm.IPackageManager ipm = android.app.AppGlobals.getPackageManager();
        boolean modem = pm.hasSystemFeature(android.content.pm.PackageManager.FEATURE_TELEPHONY);
        for (android.content.pm.ApplicationInfo ai : pm.getInstalledApplications(android.content.pm.PackageManager.MATCH_UNINSTALLED_PACKAGES
                | android.content.pm.PackageManager.MATCH_DISABLED_COMPONENTS)) {
            if (ai.uid != android.os.Process.PHONE_UID || ipm.getApplicationHiddenSettingAsUser(ai.packageName, 0) != modem) continue;
            if (ipm.setApplicationHiddenSettingAsUser(ai.packageName, !modem, 0))
                D.log("system services: " + ai.packageName + (modem ? " shown: the world has a modem" : " hidden: the world has no modem"));
            else D.log("system services: " + ai.packageName + " not " + (modem ? "shown" : "hidden"));
        }
    }

    static void boot(String list) throws Throwable {
        System.loadLibrary("android_servers");   // the natives of these services, as SystemServer.run
        List<String> want = new java.util.ArrayList<>();
        List<String[]> lines = new java.util.ArrayList<>();
        for (String line : java.nio.file.Files.readAllLines(java.nio.file.Paths.get(list))) {
            String[] w = line.trim().split("\\s+");
            lines.add(w);
            if (w[0].equals("step")) want.add(w[1]);
        }
        int natives = (int) lines.stream().filter(w -> w[0].equals("native")).count(), all = natives + want.size(), done = 0;
        for (String[] w : lines) {
            if (w[0].equals("standin")) Broker.SERVICES.put(w[1], StandIns.of(w[1], w[2], StandIns.zero(w[3])));
            else if (w[0].equals("native")) { Splash.tell("services " + ++done + " " + all + " native service " + w[1]); Hals.startNative(w[1]); }
        }
        // as ZygoteInit.prefetchStandaloneSystemServerJars before SystemServer.main: the class loaders of the standalone system
        // server jars (STANDALONE_SYSTEMSERVER_JARS), SystemServerClassLoaderFactory makes none later (startServiceFromJar:
        // statsd); their parent is the loader of this process' system server classes (ZygoteInit's: SYSTEMSERVERCLASSPATH)
        java.lang.reflect.Method loader = Class.forName("com.android.internal.os.SystemServerClassLoaderFactory")
                .getDeclaredMethod("createClassLoader", String.class, ClassLoader.class);
        loader.setAccessible(true);
        String standalone = System.getenv("STANDALONE_SYSTEMSERVER_JARS");
        if (standalone != null) for (String jar : standalone.split(":")) if (!jar.isEmpty()) loader.invoke(null, jar, SystemService.class.getClassLoader());
        Map<String, Step> steps = steps();
        long t0 = System.nanoTime();
        // a step that takes longer than 8 s: where every thread is, once (what it waits for)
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
            }
            w.cancel(false);
        }
        slow.shutdown();
        D.log("system services: " + want.size() + " steps after " + (System.nanoTime() - t0) / 1000000 + " ms");
    }

    private static Map<String, Step> steps() {
        Map<String, Step> steps = new HashMap<>();
        steps.put("ctx", SystemServices::context);
        steps.put("zygote", SystemZygote::serveZygote);
        steps.put("art", () -> {
            Class<?> m = Class.forName("android.os.ArtModuleServiceManager");
            call("com.android.server.art.ArtModuleServiceInitializer", "setArtModuleServiceManager", new Class<?>[] {m}, m.getConstructor().newInstance());
        });
        steps.put("compat", () -> {
            compat = new com.android.server.compat.PlatformCompat(ctx);
            android.os.ServiceManager.addService(android.content.Context.PLATFORM_COMPAT_SERVICE, compat);
            android.os.ServiceManager.addService(android.content.Context.PLATFORM_COMPAT_NATIVE_SERVICE, new com.android.server.compat.PlatformCompatNative(compat));
            call("android.app.AppCompatCallbacks", "install", new Class<?>[] {long[].class, long[].class, boolean.class}, new long[0], new long[0], false);
        });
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
            Class<?> du = Class.forName("com.android.server.art.DexUseManagerLocal");   // service-art.jar: not on the compile path
            call(com.android.server.LocalManagerRegistry.class.getName(), "addManager", new Class<?>[] {Class.class, Object.class},
                    du, call(du.getName(), "createInstance", new Class<?>[] {android.content.Context.class}, ctx));
        });
        steps.put("users", () -> ssm.startService(com.android.server.pm.UserManagerService.LifeCycle.class));
        steps.put("setsys", () -> {
            call("com.android.internal.policy.AttributeCache", "init", new Class<?>[] {android.content.Context.class}, ctx);
            ams.setSystemProcess();
        });
        steps.put("overlay", () -> ssm.startService(new com.android.server.om.OverlayManagerService(ctx)));
        steps.put("sensorprivacy", () -> ssm.startService(new com.android.server.sensorprivacy.SensorPrivacyService(ctx)));
        steps.put("sensor", () -> ssm.startService("com.android.server.sensors.SensorService"));
        steps.put("sysconfig", () -> ssm.startService("com.android.server.SystemConfigService"));
        // AHL: the health HAL BatteryService asks for (IHealth/default) on the desktop's power state (ahl.HealthHal: UPower)
        steps.put("battery", () -> { HealthHal.start(); ssm.startService(com.android.server.BatteryService.class); });
        steps.put("usage", () -> {
            ssm.startService(com.android.server.usage.UsageStatsService.class);
            ams.setUsageStatsManager(LocalServices.getService(android.app.usage.UsageStatsManagerInternal.class));
        });
        steps.put("webview", () -> {
            if (ctx.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_WEBVIEW))
                webView = ssm.startService(com.android.server.webkit.WebViewUpdateService.class);
        });
        steps.put("tombstones", () -> ssm.startService(com.android.server.os.NativeTombstoneManagerService.class));
        steps.put("gpu", () -> ssm.startService("com.android.server.gpu.GpuService"));
        steps.put("keyattestation", () -> android.os.ServiceManager.addService("sec_key_att_app_id_provider",
                new com.android.server.security.KeyAttestationApplicationIdProviderService(ctx)));
        steps.put("schedulingpolicy", () -> android.os.ServiceManager.addService("scheduling_policy",
                new com.android.server.os.SchedulingPolicyService()));
        steps.put("telephonyregistry", () -> android.os.ServiceManager.addService("telephony.registry",
                telephonyRegistry = new com.android.server.TelephonyRegistry(ctx, new com.android.server.TelephonyRegistry.ConfigurationProvider())));
        steps.put("accounts", () -> ssm.startService("com.android.server.accounts.AccountManagerService$Lifecycle"));
        steps.put("content", () -> ssm.startService("com.android.server.content.ContentService$Lifecycle"));
        steps.put("providers", () -> ams.getContentProviderHelper().installSystemProviders());
        steps.put("dropbox", () -> ssm.startService(com.android.server.DropBoxManagerService.class));
        // SystemServer starts it under the flag enhancedConfirmationModeApisEnabled, whose class is not on the system server's
        // class path here; the flag is on in this release (PermissionController, under the same flag, asks for the service)
        steps.put("ecm", () -> ssm.startService("com.android.ecm.EnhancedConfirmationService"));
        steps.put("hint", () -> ssm.startService(com.android.server.power.hint.HintManagerService.class));
        steps.put("role", () -> {
            com.android.server.LocalManagerRegistry.addManager(com.android.server.role.RoleServicePlatformHelper.class,
                    new com.android.server.policy.role.RoleServicePlatformHelperImpl(ctx));
            ssm.startService("com.android.role.RoleService");
            ssm.startService("com.android.server.supervision.SupervisionService$Lifecycle");
        });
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
            android.os.ServiceManager.addService(android.content.Context.WINDOW_SERVICE, wm);
            ams.setWindowManager(wm);
            wm.onInitReady();
            input.setWindowManagerCallbacks(wm.getInputManagerCallback());
            input.start();
            display.windowManagerAndInputReady();
            DesktopTasks.serve(atm, ctx);   // AHL: the desktop's close and focus of a task's window (the Wayland bridge)
        });
        steps.put("ipmetrics", () -> ssm.startService(com.android.server.connectivity.IpConnectivityMetrics.class));
        steps.put("watchlist", () -> ssm.startService(com.android.server.net.watchlist.NetworkWatchlistService.Lifecycle.class));
        steps.put("pinner", () -> ssm.startService(com.android.server.pinner.PinnerService.class));
        steps.put("logcat", () -> ssm.startService(com.android.server.logcat.LogcatManagerService.class));
        steps.put("inputmethod", () -> ssm.startService("com.android.server.inputmethod.InputMethodManagerService$Lifecycle"));
        steps.put("accessibility", () -> ssm.startService("com.android.server.accessibility.AccessibilityManagerService$Lifecycle"));
        steps.put("displayready", () -> wm.displayReady());
        steps.put("storage", () -> ssm.startService("com.android.server.StorageManagerService$Lifecycle"));
        steps.put("storagestats", () -> ssm.startService("com.android.server.usage.StorageStatsService$Lifecycle"));
        steps.put("uimode", () -> ssm.startService("com.android.server.UiModeManagerService"));
        steps.put("locale", () -> ssm.startService("com.android.server.locales.LocaleManagerService"));
        steps.put("hibernation", () -> ssm.startService(com.android.server.apphibernation.AppHibernationService.class));
        steps.put("artmanager", () -> call("com.android.server.pm.DexOptHelper", "initializeArtManagerLocal",
                new Class<?>[] {android.content.Context.class, com.android.server.pm.PackageManagerService.class}, ctx, pms));
        steps.put("updatepackages", () -> pms.updatePackagesIfNeeded());
        steps.put("locksettings", () -> ssm.startService("com.android.server.locksettings.LockSettingsService$Lifecycle"));
        steps.put("devicepolicy", () -> ssm.startService("com.android.server.devicepolicy.DevicePolicyManagerService$Lifecycle"));
        steps.put("statusbar", () -> {
            com.android.server.statusbar.StatusBarManagerService statusBar = new com.android.server.statusbar.StatusBarManagerService(ctx);
            statusBar.publishGlobalActionsProvider();
            android.os.ServiceManager.addService(android.content.Context.STATUS_BAR_SERVICE, statusBar, false,
                    1 << 2 | 1 << 4);   // IServiceManager's DUMP_FLAG_PRIORITY_NORMAL | DUMP_FLAG_PROTO (not in the compile SDK)
        });
        steps.put("deviceidle", () -> ssm.startService("com.android.server.DeviceIdleController"));
        steps.put("netmanagement", () -> {
            networkManagement = com.android.server.net.NetworkManagementService.create(ctx);
            android.os.ServiceManager.addService(android.content.Context.NETWORKMANAGEMENT_SERVICE, networkManagement);
        });
        steps.put("fonts", () -> ssm.startService(new com.android.server.graphics.fonts.FontManagerService.Lifecycle(ctx, false)));
        steps.put("textservices", () -> ssm.startService("com.android.server.textservices.TextServicesManagerService$Lifecycle"));
        steps.put("netpolicy", () -> {
            // NetworkStatsServiceInitializer.onStart initializes TrafficStats for system_server (its service: a stand-in here)
            call("android.net.TrafficStats", "init", new Class<?>[] {android.content.Context.class}, ctx);
            networkPolicy = new com.android.server.net.NetworkPolicyManagerService(ctx, ams, networkManagement);
            android.os.ServiceManager.addService(android.content.Context.NETWORK_POLICY_SERVICE, networkPolicy);
        });
        steps.put("wifi", () -> {
            // SystemServer :2203-2213: WifiService first, then WifiScanningService, with FEATURE_WIFI (the product declares it on
            // every desktop: off without a Wi-Fi device, ahl.HostWifi); RTT, Aware, Direct and USD only with their features, which are not declared
            if (!ctx.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_WIFI)) return;
            String jar = "/apex/com.android.wifi/javalib/service-wifi.jar";
            ssm.startServiceFromJar("com.android.server.wifi.WifiService", jar);
            ssm.startServiceFromJar("com.android.server.wifi.scanner.WifiScanningService", jar);
        });
        steps.put("bluetooth", () -> {
            // SystemServer :1767-1776: with FEATURE_BLUETOOTH, which the product declares on every desktop (a named deviation
            // as Wi-Fi's, round R27)
            if (!ctx.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_BLUETOOTH)) return;
            // What the desktop had at the world's start (device-world.sh): an adapter of BlueZ, and whether it is on
            java.util.List<String> desktop = java.nio.file.Files.readAllLines(java.nio.file.Paths.get(System.getenv("AHL_RUN"), "device", "bluetooth"));
            boolean adapter = desktop.contains("adapter");
            // Without an adapter Android's Bluetooth is off and cannot be switched on: AOSP's user restriction
            // DISALLOW_BLUETOOTH of the system user, which BluetoothManagerService reads before any start (its boot phase,
            // enable and enableBle of an app, the shell or Settings: false, no state change, no stack bound), as on a
            // managed device; set at every start without an adapter, cleared at a start with one (the system user's own
            // restriction, a persistent one of UserManagerService; a device policy's is its own and stays)
            ctx.getSystemService(android.os.UserManager.class).setUserRestriction(android.os.UserManager.DISALLOW_BLUETOOTH, !adapter,
                    android.os.UserHandle.SYSTEM);
            if (!adapter) D.log("broker: Bluetooth off: the desktop had no Bluetooth adapter at the world's start");
            // Android's Bluetooth follows the desktop's adapter: BluetoothManagerService switches on at the user's start
            // when the setting says so (handleOnBootPhase), which is when the adapter is on now
            android.provider.Settings.Global.putInt(ctx.getContentResolver(), android.provider.Settings.Global.BLUETOOTH_ON, desktop.contains("powered") ? 1 : 0);
            ssm.startServiceFromJar("com.android.server.bluetooth.BluetoothService", "/apex/com.android.bt/javalib/service-bluetooth.jar");
        });
        steps.put("pacproxy", () -> android.os.ServiceManager.addService(android.content.Context.PAC_PROXY_SERVICE,
                new com.android.server.connectivity.PacProxyService(ctx)));
        steps.put("connectivity", () -> {
            // ConnectivityService's BPF maps in memory, set in the class loader of its jar before startServiceFromJar
            // constructs it (the loader of the standalone jar, made in boot as ZygoteInit prefetches it)
            String jar = "/apex/com.android.tethering/javalib/service-connectivity.jar";
            java.lang.reflect.Method loader = Class.forName("com.android.internal.os.SystemServerClassLoaderFactory")
                    .getDeclaredMethod("getOrCreateClassLoader", String.class, ClassLoader.class, boolean.class);
            loader.setAccessible(true);
            BpfMapsInMemory.install((ClassLoader) loader.invoke(null, jar, SystemService.class.getClassLoader(), false));
            ssm.startServiceFromJar("com.android.server.ConnectivityServiceInitializer", jar);
            networkPolicy.bindConnectivityManager();
        });
        steps.put("vpnmanager", () -> {
            vpnManager = com.android.server.VpnManagerService.create(ctx);
            android.os.ServiceManager.addService(android.content.Context.VPN_MANAGEMENT_SERVICE, vpnManager);
        });
        steps.put("network", () -> {
            android.os.ServiceManager.addService("network_stack", new NetworkStack(ctx));
            new NetworkAgents(ctx);
        });
        steps.put("notification", () -> {
            // :2342-2344: the system's notification channels with it (ConnectivityService's sign-in notification:
            // NETWORK_STATUS; on a device without Wi-Fi no WifiService makes that one)
            ssm.startService(com.android.server.notification.NotificationManagerService.class);
            com.android.internal.notification.SystemNotificationChannels.removeDeprecated(ctx);
            com.android.internal.notification.SystemNotificationChannels.createAll(ctx);
        });
        steps.put("devicestorage", () -> ssm.startService("com.android.server.storage.DeviceStorageMonitorService"));
        steps.put("timedetector", () -> ssm.startService("com.android.server.timedetector.TimeDetectorService$Lifecycle"));
        steps.put("location", () -> ssm.startService("com.android.server.location.LocationManagerService$Lifecycle"));
        steps.put("timezonedetector", () -> ssm.startService("com.android.server.timezonedetector.TimeZoneDetectorService$Lifecycle"));
        steps.put("search", () -> {
            if (!ctx.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_WATCH))
                ssm.startService(com.android.server.search.SearchManagerService.Lifecycle.class);
        });
        steps.put("audio", () -> {
            ssm.startService("com.android.server.audio.AudioService$Lifecycle");
            AppAudio.start(ctx, ams);   // AHL: each app's sound on a bus of the audio HAL of its own (AppAudio)
            AudioDevices.start(ctx);   // AHL: the desktop's devices that come and go, which the audio HAL reports (AudioDevices)
        });
        steps.put("adb", () -> ssm.startService("com.android.server.adb.AdbService$Lifecycle"));
        steps.put("usb", () -> {
            // SystemServer :2504-2512: with FEATURE_USB_HOST (device-world.sh declares it when the desktop's USB portal had a
            // device at the world's start), else none, as a device without a USB host port. Its devices are the portal's
            // (frameworks-base-0038: UsbHostManager's Portal, registered before UsbService starts; ahl.HostUsb)
            if (!ctx.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_USB_HOST)) {
                D.log("broker: no USB service (the desktop's USB portal had no device at the world's start)");
                return;
            }
            LocalServices.addService(com.android.server.usb.UsbHostManager.Portal.class, new HostUsb());
            ssm.startService("com.android.server.usb.UsbService$Lifecycle");
        });
        steps.put("jobscheduler", () -> ssm.startService("com.android.server.job.JobSchedulerService"));
        steps.put("trust", () -> ssm.startService("com.android.server.trust.TrustManagerService"));
        steps.put("appwidget", () -> {   // with the feature, or where the device's configuration asks for it
            if (ctx.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_APP_WIDGETS)
                    || ctx.getResources().getBoolean(com.android.internal.R.bool.config_enableAppWidgetService))
                ssm.startService("com.android.server.appwidget.AppWidgetService");
        });
        steps.put("sensornotification", () -> ssm.startService(com.android.server.SensorNotificationService.class));
        steps.put("certblocklister", () -> new com.android.server.CertBlocklister(ctx));
        steps.put("restrictions", () -> ssm.startService(com.android.server.restrictions.RestrictionsManagerService.class));
        steps.put("mediasession", () -> ssm.startService(com.android.server.media.MediaSessionService.class));
        steps.put("mediarouter", () -> {
            mediaRouter = new com.android.server.media.MediaRouterService(ctx);
            android.os.ServiceManager.addService(android.content.Context.MEDIA_ROUTER_SERVICE, mediaRouter);
        });
        // the sensor services (FaceService, IrisService, FingerprintService) start only with their feature, which a device without
        // the sensor does not declare; BiometricService and AuthService always, after them
        steps.put("biometric", () -> {
            android.content.pm.PackageManager pm = ctx.getPackageManager();
            if (pm.hasSystemFeature(android.content.pm.PackageManager.FEATURE_FACE)) ssm.startService("com.android.server.biometrics.sensors.face.FaceService");
            if (pm.hasSystemFeature(android.content.pm.PackageManager.FEATURE_IRIS)) ssm.startService("com.android.server.biometrics.sensors.iris.IrisService");
            if (pm.hasSystemFeature(android.content.pm.PackageManager.FEATURE_FINGERPRINT)) ssm.startService("com.android.server.biometrics.sensors.fingerprint.FingerprintService");
            ssm.startService("com.android.server.biometrics.BiometricService");
            ssm.startService("com.android.server.biometrics.AuthService");
        });
        // :2789-2803 (not on a watch, TV or car). SystemServer's flags are fixed read only in this build, their values inlined where
        // they are read, their classes not in the boot class path (ClassNotFoundException from the broker): secure_lockdown on
        // (release bp4a: SecureLockDeviceService, whose local service AuthenticationPolicyService's constructor requires),
        // identity_check_watch off (not in bp4a: WatchRangingService not started)
        steps.put("authenticationpolicy", () -> {
            ssm.startService("com.android.server.security.authenticationpolicy.SecureLockDeviceService$Lifecycle");
            ssm.startService("com.android.server.security.authenticationpolicy.AuthenticationPolicyService");
        });
        steps.put("shortcut", () -> {   // LauncherAppsService uses ShortcutService
            ssm.startService("com.android.server.pm.ShortcutService$Lifecycle");
            ssm.startService("com.android.server.pm.LauncherAppsService");
            DesktopEntries.shortcuts();   // the default launcher's pinned shortcuts as desktop entries
        });
        steps.put("crossprofileapps", () -> ssm.startService("com.android.server.pm.CrossProfileAppsService"));
        steps.put("mediaprojection", () -> ssm.startService("com.android.server.media.projection.MediaProjectionManagerService"));
        steps.put("colordisplay", () -> ssm.startService(com.android.server.display.color.ColorDisplayService.class));
        steps.put("grammatical", () -> ssm.startService("com.android.server.grammaticalinflection.GrammaticalInflectionService"));
        steps.put("slice", () -> {
            if (!ctx.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_SLICES_DISABLED))
                ssm.startService("com.android.server.slice.SliceManagerService$Lifecycle");
        });
        steps.put("stats", () -> ssm.startServiceFromJar("com.android.server.stats.StatsCompanion$Lifecycle",
                "/apex/com.android.os.statsd/javalib/service-statsd.jar"));
        steps.put("companion", () -> {
            if (ctx.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_COMPANION_DEVICE_SETUP))
                ssm.startService("com.android.server.companion.CompanionDeviceManagerService");
        });
        // :3042-3047, with the feature of telephony (a modem: device-world.sh): "imms", whose MMS app (com.android.mms.service,
        // the MMS over the carrier's mobile data) the world does not have: an app's MMS fail (aosp/vendor/ahl/hal/README.md)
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
                            "credential_manager", "enable_credential_manager", true))   // NAMESPACE_CREDENTIAL, DEVICE_CONFIG_ENABLE_CREDENTIAL_MANAGER
                ssm.startService("com.android.server.credentials.CredentialManagerService");
        });
        steps.put("clipboard", () -> ssm.startService(com.android.server.clipboard.ClipboardService.class));
        steps.put("mediacommunication", () -> ssm.startService("com.android.server.media.MediaCommunicationService"));
        steps.put("devicelock", () -> {
            if (ctx.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_DEVICE_LOCK))
                ssm.startServiceFromJar("com.android.server.devicelock.DeviceLockService",
                        "/apex/com.android.devicelock/javalib/service-devicelock.jar");
        });
        // SystemServer's condition (sensitiveNotificationAppProtection || sensitiveContentAppProtection) is fixed in this build:
        // both flags are fixed read only, their values inlined where they are read, their classes not in the boot class path
        // (ClassNotFoundException from the broker); the view flag is on (ViewRootImpl of an app asks this service)
        steps.put("sensitivecontent", () -> ssm.startService("com.android.server.SensitiveContentProtectionManagerService"));
        steps.put("ready", () -> {
            com.android.internal.widget.ILockSettings ls = com.android.internal.widget.ILockSettings.Stub.asInterface(android.os.ServiceManager.getService("lock_settings"));
            if (ls != null) ls.systemReady();
            ssm.startBootPhase(trace, SystemService.PHASE_LOCK_SETTINGS_READY);
            ssm.startBootPhase(trace, SystemService.PHASE_SYSTEM_SERVICES_READY);
            wm.systemReady();
            ssm.startService(com.android.server.policy.PermissionPolicyService.class);
            pms.systemReady();
            display.systemReady(false);
            ssm.startBootPhase(trace, SystemService.PHASE_DEVICE_SPECIFIC_SERVICES_READY);
            ssm.startService("com.android.safetycenter.SafetyCenterService");   // :3278-3280
            ams.systemReady(() -> {
                try { telephonyPackages(); }   // (before startPersistentApps; broadcasts are allowed from here: mProcessesReady)
                catch (Throwable e) { D.warn("system services: packages of the uid radio: " + android.util.Log.getStackTraceString(e)); }
                ssm.startBootPhase(trace, SystemService.PHASE_ACTIVITY_MANAGER_READY);
                // :3360-3372, the WebView provider's preparation (relro files) on the init thread pool, done before :3471
                java.util.concurrent.Future<?> webViewPrep = webView == null ? null
                        : com.android.server.SystemServerInitThreadPool.submit(webView::prepareWebViewInSystemServer, "WebViewFactoryPreparation");
                try {
                    java.util.concurrent.CountDownLatch np = networkPolicy.networkScoreAndNetworkManagementServiceReady();
                    networkManagement.systemReady();
                    networkPolicy.systemReady(np);
                } catch (Throwable e) { D.warn("system services: network services ready: " + android.util.Log.getStackTraceString(e)); }
                try { if (vpnManager != null) vpnManager.systemReady(); }   // :3445-3452
                catch (Throwable e) { D.warn("system services: VPN manager ready: " + android.util.Log.getStackTraceString(e)); }
                if (webViewPrep != null) com.android.internal.util.ConcurrentUtils.waitForFutureNoInterrupt(webViewPrep, "WebViewFactoryPreparation");
                ssm.startBootPhase(trace, SystemService.PHASE_THIRD_PARTY_APPS_CAN_START);
                // :3529-3533: TelephonyRegistry hears the default subscription's changes (ACTION_DEFAULT_SUBSCRIPTION_CHANGED):
                // without it a listener of the default subscription gets no change after its first state (run R12D b3)
                try { if (telephonyRegistry != null) telephonyRegistry.systemRunning(); }
                catch (Throwable e) { D.warn("system services: telephony registry running: " + android.util.Log.getStackTraceString(e)); }
                try { if (mediaRouter != null) mediaRouter.systemRunning(); }   // :3538-3542
                catch (Throwable e) { D.warn("system services: media router running: " + android.util.Log.getStackTraceString(e)); }
                try { if (mms != null) mms.systemRunning(); }   // :3547-3554
                catch (Throwable e) { D.warn("system services: MMS broker running: " + android.util.Log.getStackTraceString(e)); }
            }, trace);
            // the synthetic password of unsecured users (first boot: user 0), before the user can be unlocked
            Class<?> lsc = Class.forName("com.android.server.locksettings.LockSettingsInternal");
            Object lsi = LocalServices.getService(lsc);
            if (lsi != null) lsc.getMethod("onThirdPartyAppsStarted").invoke(lsi);
            // :3594-3600 startSystemUi: no SystemUI; WindowManager binds its keyguard (config_keyguardComponent: AhlDesktopFiles'
            // DesktopKeyguard, the product's overlay)
            wm.onSystemUiStarted();
        });
        // There is no home activity whose first idle ends the boot (ActivityTaskSupervisor.checkFinishBootingLocked ->
        // AMS.postFinishBooting): AMS' entry of that path, once its boot animation counts as done. finishBooting gives phase
        // 1000 and unlocks user 0 if it has no credential (LockSettingsService.unlockUserKeyIfUnsecured); a secured user once its
        // credential is verified (DesktopKeyguard: the credential prompt, AhlDesktopFiles)
        // AHL: the product's upgrade steps of the settings of a world set up with an earlier version (ahl.SettingsUpgrade)
        steps.put("settingsupgrade", () -> SettingsUpgrade.run(ctx));
        steps.put("boot", () -> {
            // The world starts with the app the user opens, not once a day as a device boots: ActivityManagerService ends
            // the processes over its limit of cached ones (config_customizedMaxCachedProcesses, the product's overlay)
            // from the start, not only 10 minutes after the unlock (OomAdjuster.shouldKillExcessiveProcesses,
            // ActivityManagerConstants DEFAULT_NO_KILL_CACHED_PROCESSES_POST_BOOT_COMPLETED_DURATION_MILLIS). AOSP has the
            // value as a device config flag only
            // (DeviceConfig is a class of the configinfrastructure module, not of the jars the broker is compiled against)
            call("android.provider.DeviceConfig", "setProperty", new Class<?>[] {String.class, String.class, String.class, boolean.class},
                    "activity_manager", "no_kill_cached_processes_post_boot_completed_duration_millis", "0", false);
            ams.bootAnimationComplete();
            DesktopIdle.beforeBoot(ctx);   // the user present after the boot (USER_PRESENT), as SystemUI's keyguard hears it
            java.lang.reflect.Method m = com.android.server.am.ActivityManagerService.class.getDeclaredMethod("ensureBootCompleted");
            m.setAccessible(true);
            m.invoke(ams);
        });
        // AHL: Android's display follows the desktop session (idle, screen saver, locked, the machine's sleep), PowerManagerService's
        // goToSleep and wakeUp; while Android keeps its display on, the desktop does not go idle
        steps.put("desktopidle", () -> DesktopIdle.start(ctx));
        // AHL: the desktop is the key of Android's screen lock (the Secret portal's secret; owner's decision of 21.12.2026)
        steps.put("desktopkey", () -> DesktopKey.start(ctx));
        // AHL: the desktop's time zone, dark theme and language, set as a device's user sets them in Settings
        steps.put("desktopstate", () -> DesktopState.start(ctx));
        // AHL: SystemUI's notification listener and status bar, with the desktop's notification service as their surface
        steps.put("desktopnotify", () -> DesktopNotifications.start(ctx));
        // AHL: the apps' media sessions as players of the desktop (MPRIS)
        steps.put("desktopmedia", () -> DesktopMedia.start(ctx));
        // AHL: the desktop's clipboard and ClipboardService's clip (the Wayland bridge's wl_data_device)
        steps.put("desktopclipboard", () -> DesktopClipboard.start(ctx));
        // AHL: drag and drop between the desktop and the world's windows (the Wayland bridge's wl_data_device)
        steps.put("desktopdrag", DesktopDrag::start);
        // AHL: MediaProvider learns of the desktop's changes in its folders Download, Documents, Pictures, Music and Movies, which the world shows
        steps.put("desktopfolders", () -> DesktopFolders.start(ctx));
        // AHL: the desktop's text input for the world's input method (the Wayland bridge's zwp_text_input_v3)
        steps.put("desktopinput", DesktopInput::start);
        // AHL: the world ends with the desktop session (logind's PrepareForShutdown, the end of the session's Flatpak portal):
        // AOSP's shutdown, and no sandbox starts any more
        steps.put("sessionend", () -> SessionEnd.start(ctx));
        steps.put("desktopapp", () -> DesktopApp.start(ctx));
        return steps;
    }

    /** SystemServer.run's setup (SystemServer.java:968-1031) as far as the services need it */
    private static void context() throws Throwable {
        android.app.ActivityThread at = android.app.ActivityThread.systemMain();
        ctx = at.getSystemContext();
        ctx.setTheme(com.android.internal.R.style.Theme_DeviceDefault_System);
        android.app.ActivityThread.initializeMainlineModules();
        ssm = new com.android.server.SystemServiceManager(ctx);
        LocalServices.addService(com.android.server.SystemServiceManager.class, ssm);
        call("com.android.server.SystemServerInitThreadPool", "start", new Class<?>[0]);
        Class<?> shm = Class.forName("com.android.internal.os.ApplicationSharedMemory");
        call(shm.getName(), "setInstance", new Class<?>[] {shm}, call(shm.getName(), "create", new Class<?>[0]));
        trace = new com.android.server.utils.TimingsTraceAndSlog("SystemServerTiming");
        // :986-991 load the system fonts here only without the optimized loading in FontManagerService (step fonts), which
        // loads them itself, once only. That flag (com.android.text.flags.use_optimized_boottime_font_loading) is fixed read
        // only and on in this build, inlined in services.jar: FontManagerService logs "Using optimized boot-time font loading"
        // :846, the Perfetto producer (else a later DataSource.register aborts: "Tracing not initialized")
        Class<?> ia = Class.forName("android.tracing.perfetto.InitArguments");
        call("android.tracing.perfetto.Producer", "init", new Class<?>[] {ia},
                ia.getConstructor(int.class, int.class).newInstance(ia.getField("PERFETTO_BACKEND_SYSTEM").getInt(null), 4 * 1024));
        android.os.SystemProperties.set("sys.system_server.start_count", "1");   // :851
    }

    /** a static method the broker's compile SDK does not have or hides */
    static Object call(String cls, String name, Class<?>[] types, Object... args) throws Throwable {
        java.lang.reflect.Method m = Class.forName(cls).getDeclaredMethod(name, types);
        m.setAccessible(true);
        try { return m.invoke(null, args); } catch (java.lang.reflect.InvocationTargetException e) { throw e.getCause(); }
    }
}

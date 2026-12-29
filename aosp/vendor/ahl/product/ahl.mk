# What AHL's products of every architecture share (included by ahl_x86_64.mk and ahl_arm64.mk, which set AHL_BOARD, their name and
# what only they have): aosp_x86_64 and aosp_arm64 (build/make/target/product) with 64-bit code only, as aosp_64bitonly_x86_64 makes it
# (core_64_bit_only.mk), on a board without TARGET_2ND_ARCH (BoardConfig.mk of each). The runtime has no 32-bit
# processes; the device build's 32-bit variants were a fifth of the build's steps.
PRODUCT_USE_DYNAMIC_PARTITIONS := true
$(call inherit-product, $(SRC_TARGET_DIR)/product/core_64_bit_only.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/product/generic_system.mk)
PRODUCT_ENFORCE_ARTIFACT_PATH_REQUIREMENTS := relaxed
$(call inherit-product, $(SRC_TARGET_DIR)/product/handheld_system_ext.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/product/telephony_system_ext.mk)
# no packages/modules/Virtualization/apex/product_packages.mk: a device without virtual machines. com.android.virt is then AOSP's variant
# with the class path's jars alone (PRODUCT_AVF_ENABLED unset: no kernels, U-Boot, Microdroid or crosvm), and com.android.compos is not there
$(call inherit-product, $(SRC_TARGET_DIR)/product/aosp_product.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/board/$(AHL_BOARD)/device.mk)
AB_OTA_UPDATER := true
AB_OTA_PARTITIONS ?= system
MODULE_BUILD_FROM_SOURCE ?= true
$(call inherit-product, $(SRC_TARGET_DIR)/product/gsi_release.mk)
# The device's first API level (ro.product.first_api_level; init's ro.vendor.api_level 202404 of it: ahl world):
# 35, not the GSI's 34. From vendor API level 2024Q2 a device declares what of telephony
# it has by its features alone (calling, messaging, data: Build.VENDOR_API_2024_Q2), and TelephonyManager's
# isDeviceSmsCapable, isDeviceVoiceCapable and isDataCapable are those features, which the world has as its modem has them
# (ahl world); below it they are the framework's resources config_sms_capable, config_voice_capable and
# config_mobile_data_capable (true), also on a world without a modem. Telephony's services then refuse the calls of an app
# that need a feature the world does not have (UnsupportedOperationException for apps of target SDK 35 and above:
# TelephonyManager.enforceTelephonyFeatureWithException), as on any device of that level; the VSR checks of CTS at 2024Q2
# apply to the device. No HIDL services are installed any more (PRODUCT_PACKAGES_SHIPPING_API_LEVEL_34: hwservicemanager,
# HIDL's allocator and memory), which the device world never started (hwservicemanager.disabled, below)
PRODUCT_SHIPPING_API_LEVEL := 35
PRODUCT_ARTIFACT_PATH_REQUIREMENT_ALLOWED_LIST += root/init.zygote64.rc
PRODUCT_BRAND := Android
PRODUCT_NO_BIONIC_PAGE_SIZE_MACRO := true
# no compressed APEXes (.capex): the world is never updated APEX by APEX, and a package kept compressed and decompressed is there twice
PRODUCT_COMPRESSED_APEX := false
# /vendor is a partition of its own, which gsi_release.mk says no: without it Android 17 leaves the vendor's part out of the SELinux policy
PRODUCT_BUILD_VENDOR_IMAGE := true
# SafetyCenterResources has resources alone: dex2oat fails on its empty dex jar (build/soong dexpreopt-apps-of-an-apex compiles
# the apps of the APEXes)
$(call add-product-dex-preopt-module-config,SafetyCenterResources,disable)

# The device's VINTF metadata (/vendor/etc/vintf: manifest.xml, compatibility_matrix.xml), as a device's product sets it:
# without them VintfObject.verifyBuildAtBoot fails (no device manifest, no device matrix) and ActivityTaskManagerService shows
# the dialog of an inconsistent build at boot (Build.isBuildConsistent)
DEVICE_MANIFEST_FILE := vendor/ahl/product/common/manifest.xml
DEVICE_MATRIX_FILE := vendor/ahl/product/common/compatibility_matrix.xml

# Emoji as outlines (COLRv1, 3 MB), as AOSP's TV product has them: sharp at every size. The default, pictures of 3D emoji, is 215 MB
$(call soong_config_set,emoji_fonts,emoji_font_type,COLRv1)
$(call soong_config_set,emoji_fonts,emoji_font_flag_type,2d)

# A desktop device: the PC form factor and freeform window management, as AOSP's PC device
# (device/google/cuttlefish/shared/pc) declares them in /vendor/etc/permissions; WindowManagerService then gives the display
# freeform windowing (DisplayWindowSettings: freeform support and display_settings.xml), tasks are resizable windows side by side
PRODUCT_COPY_FILES += \
    vendor/ahl/product/common/display_settings.xml:$(TARGET_COPY_OUT_VENDOR)/etc/display_settings.xml \
    frameworks/native/data/etc/android.software.freeform_window_management.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.software.freeform_window_management.xml \
    vendor/ahl/product/common/ahl_desktop.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/ahl_desktop.xml

# Picture-in-picture (android.software.picture_in_picture), as AOSP's PC device declares it: an activity in it is a small
# window of the desktop above the others (ahl.DesktopTasks places the pinned task as WMShell's PiP does, the bridge shows it,
# WindowBar draws Android's controls of it)
PRODUCT_COPY_FILES += \
    frameworks/native/data/etc/android.software.picture_in_picture.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.software.picture_in_picture.xml

# WindowManager's display areas with one for the apps' overlays (vendor/ahl/overlayarea, config_deviceSpecificDisplayAreaPolicyProvider):
# the provider is a class beside services' own
PRODUCT_PACKAGES += ahl-overlayarea
PRODUCT_SYSTEM_SERVER_JARS += system_ext:ahl-overlayarea

# Touch screen (android.hardware.touchscreen with .multitouch, and faketouch, which AOSP's file has beside them), on every desktop:
# a deliberate deviation from a device, which reports none for a mouse alone. Every world has a touch screen the mouse drives
# (the EventHub source's gestures device: the left button as a finger, Ctrl + wheel as two), so WindowManagerService reports
# Configuration.TOUCHSCREEN_FINGER and apps show the interface they have for a tablet, not the one for a television. No
# .distinct or .jazzhand: the two fingers move together, and Wayland does not say how many points the desktop's own has
PRODUCT_COPY_FILES += \
    frameworks/native/data/etc/android.hardware.touchscreen.multitouch.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.touchscreen.multitouch.xml

# The alarm sound of a device that is new (Settings.System.ALARM_ALERT): AOSP's is in handheld_vendor.mk, which is for a vendor's
# image with HALs of its own and is not inherited here
PRODUCT_PRODUCT_PROPERTIES += ro.config.alarm_alert?=Alarm_Classic.ogg

# Wi-Fi (android.hardware.wifi), on every desktop: a deliberate deviation from a device.
# The desktop's NetworkManager runs the radio (no wificond, supplicant or Wi-Fi HAL in the world); WifiService reports its
# Wi-Fi as externally managed (packages/modules/Wifi wifi-run-by-another-system, ahl.HostWifi). A desktop without a Wi-Fi device is a device whose
# Wi-Fi is off: WifiManager there, disabled, no scan results, no saved networks, and Android cannot switch it on. Apps that
# take Wi-Fi for granted (Google Play implies the feature from ACCESS_WIFI_STATE and CHANGE_WIFI_STATE) are offered and run
# as on a device with Wi-Fi switched off (vendor/ahl/hal/README.md)
PRODUCT_COPY_FILES += \
    frameworks/native/data/etc/android.hardware.wifi.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.wifi.xml

# Bluetooth (android.hardware.bluetooth, bluetooth_le), on every desktop: a deliberate deviation from a device, as Wi-Fi.
# The desktop's BlueZ runs the adapter (AHL's stack app, vendor/ahl/bluetooth). A desktop without an adapter at the
# world's start is a device whose Bluetooth is off and cannot be switched on: BluetoothAdapter there, STATE_OFF, enable()
# false (vendor/ahl/hal/README.md). Apps that take Bluetooth for granted (Google Play implies the features from the
# Bluetooth permissions) are offered and run as on a device with Bluetooth switched off
PRODUCT_COPY_FILES += \
    frameworks/native/data/etc/android.hardware.bluetooth.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.bluetooth.xml \
    frameworks/native/data/etc/android.hardware.bluetooth_le.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.bluetooth_le.xml

# Cameras: the desktop's, which come and go as external cameras do (AOSP's external camera HAL). A device that
# takes external cameras declares it so, with or without one connected (android.hardware.camera.external.xml: the features
# camera.external and camera.any). camera and camera.front only with a camera of the desktop when the world starts
# (ahl world): a desktop without one is a device without a camera
PRODUCT_COPY_FILES += \
    frameworks/native/data/etc/android.hardware.camera.external.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.camera.external.xml

# AHL's security patch level (vendor/ahl/release), a release configuration map of the product's as the car products add theirs
# (car_system.mk)
PRODUCT_RELEASE_CONFIG_MAPS += vendor/ahl/release/release_config_map.textproto

# The desktop's values of the framework's resources (vendor/ahl/overlay: no wallpaper service), compiled into
# framework-res as a device's build-time overlay: excluded from the runtime overlays generic_system.mk enforces
# (PRODUCT_ENFORCE_RRO_TARGETS), which every process would need an idmap for
PRODUCT_PACKAGE_OVERLAYS += vendor/ahl/overlay
PRODUCT_ENFORCE_RRO_EXCLUDED_OVERLAYS += vendor/ahl/overlay

# A device set up from its first start: SettingsProvider's defaults device_provisioned and user_setup_complete (named
# deviation, see the overlay's file; it goes when Provision runs in the device world). A static overlay compiled into
# SettingsProvider: the device world has no OverlayManagerService and no idmap2d for a runtime resource overlay
PRODUCT_PACKAGE_OVERLAYS += vendor/ahl/product/overlay
PRODUCT_ENFORCE_RRO_EXCLUDED_OVERLAYS += vendor/ahl/product/overlay

# The software features of the desktop's services, as AOSP's PC device declares them (pc_core_hardware.xml) and a handheld
# (handheld_core_hardware.xml): SystemServer starts AppWidgetService, AutofillManagerService, CompanionDeviceManagerService
# and CredentialManagerService only with them; LockSettingsService takes a credential only with the secure lock screen
PRODUCT_COPY_FILES += \
    frameworks/native/data/etc/android.software.secure_lock_screen.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.software.secure_lock_screen.xml \
    frameworks/native/data/etc/android.software.app_widgets.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.software.app_widgets.xml \
    frameworks/native/data/etc/android.software.autofill.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.software.autofill.xml \
    frameworks/native/data/etc/android.software.companion_device_setup.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.software.companion_device_setup.xml \
    frameworks/native/data/etc/android.software.credentials.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.software.credentials.xml

# AHL's device: fixed values that init's property loading reads from build.prop (ahl world), as a device's
# product sets them. Vendor side: no kernel binder, no HIDL, ashmem over memfd, logd without kernel log and audit readers
# (no CAP_SYSLOG/AUDIT_CONTROL, logd main.cpp:91-106); graphics: buffers from minigbm (vendor/ahl/gralloc;
# Mesa finds them through its gralloc0 module), GLES over ANGLE, Vulkan from Mesa's Venus over vtest to the process's own
# render server at /dev/socket/venus (HWUI draws with Vulkan itself, TARGET_USES_VULKAN; Mesa reads VN_DEBUG and VTEST_SOCKET_NAME from debug.mesa.*, os_misc.c, in every process
# that draws: an app's domain reads debug_prop, not vendor_default_prop's vendor.mesa.*; ahl sandbox hal), composer3 (ranchu)
# with the Wayland bridge as its frame composer (every task a window of the desktop) on
# a display as large as the desktop's output (the bridge's display finder); the bridge's sockets to the broker in
# /dev/socket/desktop: the seat's input to the input reader on AHL's event source (vendor/ahl/input; a touch screen with
# axes of 0..32767, which the reader maps onto the display) and the desktop's actions on a task (ahl.DesktopTasks);
# Codec2 through AIDL, its linear blocks from gralloc as BLOB buffers (debug.stagefright.c2-poolmask: ION, BUFFERQUEUE and
# BLOB, C2PlatformSupport.h), not from a DMA-BUF heap, which the sandboxes do not have; an encoder's input surface from the
# graphic buffer source in the app's process (debug.stagefright.c2inputsurface=-1, as goldfish and cuttlefish: else CCodec asks
# the OMX service, which the device world does not have).
PRODUCT_VENDOR_PROPERTIES += \
    sys.use_memfd=true \
    hwservicemanager.disabled=true \
    ro.logd.kernel=false \
    ro.logd.auditd=false \
    ro.hardware.gralloc=minigbm \
    ro.hardware.egl=angle \
    ro.hardware.vulkan=virtio \
    debug.renderengine.backend=skiaglthreaded \
    debug.mesa.vn.debug=vtest \
    debug.mesa.vtest.socket.name=/dev/socket/venus \
    ro.vendor.hwcomposer.mode=wayland \
    ro.vendor.hwcomposer.wayland.tasks=/dev/socket/desktop/tasks \
    ro.vendor.ahl.vsync_fast_hz=240 \
    ro.input.event_hub_library=libahl_eventhub.so \
    ro.input.event_hub_socket=/dev/socket/desktop/input \
    ro.input.event_hub_width=32768 \
    ro.input.event_hub_height=32768 \
    media.c2.hal.selection=aidl \
    debug.stagefright.c2-poolmask=851968 \
    debug.stagefright.c2inputsurface=-1
# The privileged permission allowlist is enforced, as on a device (goldfish's generic.mk, cuttlefish's device.mk: the vendor's
# value overrides gsi_system_ext.prop's "disable" of the GSI board, BoardConfigGsiCommon.mk): a privileged app gets a
# privileged permission only if a privapp-permissions file of its partition names it, and the PackageManager stops the
# system at its start for one that is not named (AppIdPermissionPolicy.onSystemReady; CTS PrivappPermissionsTest)
PRODUCT_VENDOR_PROPERTIES += \
    ro.control_privapp_permissions=enforce
# SDR video (SMPTE 170M transfer) shown as sRGB, as Pixel devices set it (device/google/gs101 device.mk): the desktop shows a
# YCbCr layer it composes with its matrix and range alone, and SurfaceFlinger's RenderEngine converted the same video's
# transfer for its client target, which lifted the dark greys (16 -> 32, 32 -> 47; part media's bars)
PRODUCT_VENDOR_PROPERTIES += \
    debug.sf.treat_170m_as_sRGB=1
# A buffer is taken once its app's GPU work is done: the desktop gets finished buffers, so a frame would wait for its slowest
# app (AOSP's default leaves that wait to a display's hardware, which has it per layer)
PRODUCT_VENDOR_PROPERTIES += \
    debug.sf.auto_latch_unsignaled=false
# MediaCodec.setParameters reaches our codecs with the next input, as AOSP's own (CCodec::signalSetParameters): colours a client
# names for the next pictures are not those of the pictures before
PRODUCT_VENDOR_PROPERTIES += \
    debug.stagefright.ccodec_delayed_params=true
# the displays report no HDR types (HWComposer), so no codec lists an HDR10 profile (Codec2InfoBuilder takes an unset value for a
# display that has them; CTS CodecInfoTest#testHDRDisplayCapabilities)
PRODUCT_VENDOR_PROPERTIES += \
    ro.surface_flinger.has_HDR_display=false
# a game may use the display's whole rate, as on a desktop: without a value GameManagerService limits every game to 60 frames a second
PRODUCT_VENDOR_PROPERTIES += \
    ro.surface_flinger.game_default_frame_rate_override=0
# the device's heap sizes (as phone-xhdpi-*-dalvik-heap.mk set them on a device)
PRODUCT_VENDOR_PROPERTIES += \
    dalvik.vm.heapstartsize=8m \
    dalvik.vm.heapgrowthlimit=192m \
    dalvik.vm.heapsize=512m \
    dalvik.vm.heaptargetutilization=0.75 \
    dalvik.vm.heapminfree=512k \
    dalvik.vm.heapmaxfree=8m
# An app is compiled whole when it is installed or updated, whatever the installer asks for (AOSP waits for profiles and for a job
# that needs the device idle and charging for long, and the world ends before): the start is fast from the first one on
PRODUCT_PRODUCT_PROPERTIES += \
    pm.dexopt.install=speed \
    pm.dexopt.install-fast=speed \
    pm.dexopt.install-bulk=speed \
    pm.dexopt.install-bulk-secondary=speed \
    pm.dexopt.install-bulk-downgraded=speed \
    pm.dexopt.install-bulk-secondary-downgraded=speed
# After an update AOSP verifies every app's code again before the start goes on; here the broker has it compiled beside the
# running world (ahl.AppCode), and the apps of the read-only partitions have the build's code
PRODUCT_PRODUCT_PROPERTIES += \
    pm.dexopt.boot-after-ota=skip
# Product side (the desktop): the apps' zygotes (AOSP's, one in each app's sandbox, ahl sandbox appzygote): no GL preload (each app
# process has a render server of its own), no app data isolation by mounts (the sandbox shows the app only its own data);
# PinnerService keeps the WebView provider out of locked memory (the sandbox's RLIMIT_MEMLOCK is the desktop's: mlock of its
# 20 MB fails, SystemImpl.pinWebviewIfRequired then ends the provider's preparation)
PRODUCT_PRODUCT_PROPERTIES += \
    ro.zygote.disable_gl_preload=true \
    persist.zygote.app_data_isolation=false \
    persist.sys.vold_app_data_isolation_enabled=false \
    pinner.pin_webview_size=0
# Memory pressure (a deliberate deviation from a device: lmkd): lmkd and ActivityManagerService's LowMemDetector watch the machine's
# (/proc/pressure/memory) without CAP_SYS_RESOURCE, and the kernel takes a trigger from such a process only with a window
# that is a multiple of 2 s (kernel/sched/psi.c psi_trigger_create). lmkd's partial stall threshold is its default as the
# same share of that window (70 ms of 1 s): on such an event it ends a process only if the machine is short of memory by
# its watermarks, free swap or thrashing. No complete stall trigger (0: lmkd registers none): on its event lmkd ends a
# process whatever the state of the memory ("device is not responding"), and here that event is no such sign. The kernel
# reports the first events of an unprivileged process' trigger far below its threshold (Linux 7.3: at 4 ms and at 157 ms
# of stall for a threshold of 1990 ms), which ended a cached process at each start of the world with most of the
# machine's memory free; and on a desktop the complete stall is nearly the partial one (measured on a machine of 32
# threads with little to do: 312 of 321 ms).
# lmkd ends the world's cached processes first when the machine's free memory is below the watermarks (lmkd's default,
# oom adj above the previous app's), and after a kill the watermark still breached ends no more than that (701): on a
# desktop the memory is mostly taken by programs that are not the world's, and while the machine has swap left the
# kernel swaps (measured on a machine of 24 GB with a program taking all RAM and half the swap: the four cached processes
# ended, the others lived, nothing else ended). When the machine is about to run out of memory lmkd also ends the
# previous app and services, the highest oom adj first, but no app the user sees or hears (kill_min_score 201, above
# PERCEPTIBLE_APP_ADJ): on a desktop several windows are open, and other programs may have filled the
# memory. What is left is the kernel's to decide. AOSP's rules for that, with their defaults: free swap
# below 10 % (swap_free_low_percentage) with the watermarks breached;
# that swap counts as low only if the free pages and the file pages (not dirty) together do not reach the high watermark
# either (system/memory/lmkd full-swap-with-free-file-pages): a desktop's zram is full for days while its RAM is page cache, no shortage;
# thrashing above 3 times the limit (thrashing_limit_critical); and AOSP's switch for a stalled machine
# (stall_limit_critical): the full stall above 70 % (avg10), AOSP's complete stall share (700 ms of 1 s), below
# systemd-oomd's limit for a desktop's app.slice (Fedora: 80 % for 20 s). The free swap counted as it is
# (swap_compression_ratio 0): with lmkd's default (1) it counts at most the RAM that is easily available, as for
# compressed swap in RAM, and a desktop's zram (Fedora's default) then looks low as soon as the RAM is, which ended every
# process within a second at the first breach with 8 of 8 GB swap free (same machine). Measured with the swap filled
# (same machine, tests/hardware/lmkdpressure.sh, before kill_min_score): the previous app, the service, the perceptible
# and the foreground app ended in this order for low swap, the world lived on, neither the kernel nor systemd-oomd ended anything. The rest:
# lmkd's defaults of a device that is not low on RAM.
PRODUCT_PRODUCT_PROPERTIES += \
    ro.lmk.psi_window_size_ms=2000 \
    ro.lmk.psi_partial_stall_ms=140 \
    ro.lmk.psi_complete_stall_ms=0 \
    ro.lmk.swap_compression_ratio=0 \
    ro.lmk.pressure_after_kill_min_score=701 \
    ro.lmk.kill_min_score=201 \
    ro.lmk.stall_limit_critical=70
# What one app may take of the broker (vendor/ahl/rpc RpcLoader.cpp). RPC sessions: a process has one, a program it runs its own, an
# isolated uid is one process; an app of many processes has some dozens. The private copies of files handed to other apps that are
# still open (deleted files, those of a FUSE proxy): in memory, and in all.
PRODUCT_PRODUCT_PROPERTIES += \
    ro.ahl.rpc.sessions=128 \
    ro.ahl.rpc.sessions_isolated=8 \
    ro.ahl.copies.memory_mb=256 \
    ro.ahl.copies.total_mb=4096
# The sandbox kept ahead for the app used most (ahl.Reserve): from how much memory of the machine on, and after how many launches in 7 days
PRODUCT_PRODUCT_PROPERTIES += \
    ro.ahl.reserve.memory_mb=11000 \
    ro.ahl.reserve.launches=3
# Android's media volume starts at its full level (bus volume = AOSP's behaviour plus the
# desktop's mixer): an app's stream reaches its PipeWire node unchanged and the desktop's mixer sets how loud it is, as for
# every other program of the desktop. AOSP's default is a phone's, a third of the steps (AudioService: 5 of 15, the volume
# curve's -32.5 dB, default_volume_tables.xml); Android's steps stay AOSP's. A world set up before: ahl.SettingsUpgrade 2.
PRODUCT_PRODUCT_PROPERTIES += \
    ro.config.media_vol_default=15
# Bluetooth (a deliberate deviation from a device: Bluetooth): the world's stack has no hearing aid profile (ASHA; a hearing aid's audio
# is the desktop's), which a handheld is taken to have unless it says so (BluetoothManagerService.isHearingAidProfileSupported).
# The profiles the stack app has a service for (its state of the desktop's headsets: A2DP source, the audio gateway of
# Hands-Free and Headset), as a product names the profiles of its Bluetooth app.
PRODUCT_PRODUCT_PROPERTIES += \
    bluetooth.profile.asha.central.enabled=false \
    bluetooth.profile.a2dp.source.enabled=true \
    bluetooth.profile.hfp.ag.enabled=true
# Sharing the desktop's network is the desktop's: tethering is not supported (TetheringManager answers so)
PRODUCT_PRODUCT_PROPERTIES += \
    ro.tether.denied=true
# The shared storage's FUSE daemon (MediaProvider) hands a file it lets open over to the kernel's side as the lower file's
# descriptor (passthrough: with the reply over the session's socket, packages/providers/MediaProvider fuse-over-a-socket);
# the program behind the sandboxes' FUSE mounts offers it in its INIT as the kernel does (broker/jni/storage.c)
PRODUCT_PRODUCT_PROPERTIES += \
    persist.sys.fuse.passthrough.enable=true

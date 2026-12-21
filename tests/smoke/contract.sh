#!/bin/bash
# Smoke test "contract": what apps expect of the system beside their window, as on a device (draft 7.3 §7: no gaps), on the
# driver world.sh in a desktop session of its own (Settings' page is a window). The app io.github.jimbambuli.ahl.contract (public SDK calls only), installed through
# PackageManagerService and started through ActivityManagerService:
#  - SearchManager: getSystemService(SEARCH_SERVICE) gives one (SearchManagerService, started where SystemServer starts it);
#  - DropBoxManager: there and answering; the system's own entries reach DropBoxManagerService (dumpsys dropbox);
#  - ClipboardManager: a clip the app sets is there (ClipboardService; the desktop's clipboard: part clipboard);
#  - the system's page of the app (Settings.ACTION_APPLICATION_DETAILS_SETTINGS): AOSP's Settings handles it, the app starts
#    it, Settings' activity is shown (its first frame) and its process does not crash;
#  - KeyChainService (the KeyChain app): it resolves as DevicePolicyManagerService resolves it (no "could not resolve");
#  - the services of a device without the hardware: LocationManager with the providers passive and fused (AOSP's
#    FusedLocation, without a GNSS or network source), CameraManager with the placeholder's two cameras
#    and cameraserver there (no "Camera service is unavailable"), gpuservice there (no "Failed to get gpu service"),
#    BiometricManager: BIOMETRIC_ERROR_NO_HARDWARE (12, not 1: no service), TextServicesManager;
#  - AppWidgetManager: the feature android.software.app_widgets (as AOSP's PC device) and AppWidgetService, its providers
#    listed (the starter's widget picker: pendency R4a 3);
#  - the Vulkan hardware features (android.hardware.vulkan.level, .version, .compute) as the world asked Venus at its start
#    (device-world.sh: ahl_vulkan_features, as CTS's VulkanFeaturesTest derives them): the app sees the same versions;
#    without a Vulkan device of the desktop none;
#  - the OpenGL ES version (ro.opengles.version: the PackageManager's reqGlEsVersion) as the world asked its GLES at its start
#    (device-world.sh: ahl_gles_version, as CTS's OpenGlEsVersionTest finds it), android.hardware.opengles.aep where that
#    GLES has the extension pack; the orientations android.hardware.screen.portrait and .landscape (as AOSP's PC device);
#    android.hardware.wifi on every desktop (a named deviation of AHL 8.3 §8, F-R24: off without a Wi-Fi device);
#    android.hardware.bluetooth, bluetooth_le and microphone on every desktop (named deviations, round R27: Bluetooth off
#    without an adapter, silence without a microphone); camera and camera.front on every desktop (round R33);
#  - the flag storage: AconfigPackage.load of a package of the system and of a mainline module (conscrypt) in the app;
#  - PermissionController's page of the app's permissions (MANAGE_APP_PERMISSIONS, as Settings opens it; from the shell,
#    which holds GRANT_RUNTIME_PERMISSIONS) is shown and its process does not crash (LocationManager);
#  - the file picker for several files of any type, as the starter's Install opens it: AhlDesktopFiles' picker, the system's
#    document manager (the desktop's file dialog, R73; the part picker uses it), started, its process does not crash.
# usage: contract.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.contract
world_start
install_apks $B/contract.apk
sh package list features > $O/features.txt 2>&1
start main $P/.Main
waitfor 'CONTRACT details (started|failed)' 30
waitfor 'Displayed com.android.settings/' 30
sleep 2
spectacle -b -n -f -o $O/shot.png > /dev/null 2>&1   # Settings' page as the desktop shows it (for a look, not checked)
sh package query-services -a android.security.IKeyChainService > $O/keychain.txt 2>&1
sh activity start-activity -W -a android.intent.action.MANAGE_APP_PERMISSIONS --es android.intent.extra.PACKAGE_NAME $P > $O/start-permissions.txt 2>&1
waitfor 'Displayed com.android.permissioncontroller/' 30
sleep 3
sh overlay list > $O/overlays.txt 2>&1; echo "rc $?" >> $O/overlays.txt
# the system's file picker as the starter's "Install" opens it (OpenMultipleDocuments: more than one file, any type)
sh package resolve-activity --brief --user 0 -a android.intent.action.OPEN_DOCUMENT -c android.intent.category.OPENABLE -t '*/*' > $O/resolve-documents.txt 2>&1
sh role get-role-holders --user 0 android.app.role.SYSTEM_DOCUMENT_MANAGER > $O/role-documents.txt 2>&1
sh activity start-activity -W -a android.intent.action.OPEN_DOCUMENT -c android.intent.category.OPENABLE -t '*/*' --ez android.intent.extra.ALLOW_MULTIPLE true > $O/start-documents.txt 2>&1
sleep 3
dumpsys dropbox > $O/dropbox.txt 2>&1
dumpsys activity activities > $O/activities.txt 2>&1
world_stop
applog $P > $O/app.log; applog com.android.settings > $O/settings.log; applog com.android.permissioncontroller > $O/permissioncontroller.log
applog io.github.jimbambuli.ahl.desktopfiles > $O/desktopfiles.log
chk "SearchManager: getSystemService(SEARCH_SERVICE) gives one" "grep -q 'CONTRACT search true' $O/app.log"
chk "DropBoxManager: there and answering" "grep -q 'CONTRACT dropbox true tag ' $O/app.log"
chk "... the system's entries reach DropBoxManagerService" "grep -qE '^[0-9-]+ [0-9:.]+ system_server_' $O/dropbox.txt"
chk "ClipboardManager: a clip set is there (ClipboardService)" "grep -q 'CONTRACT clipboard true' $O/app.log"
chk "the app's details page: AOSP's Settings handles it" "grep -q 'CONTRACT details page com.android.settings/' $O/app.log"
chk "... the app starts it, Settings' activity is shown" "grep -q 'CONTRACT details started' $O/app.log && grep -q 'Displayed com.android.settings/' $L"
chk "... Settings' process does not crash" "[ -s $O/settings.log ] && ! grep -q 'FATAL EXCEPTION' $O/settings.log"
chk "KeyChainService resolves (the KeyChain app)" "grep -q 'name=com.android.keychain.KeyChainService' $O/keychain.txt && ! grep -q 'could not resolve KeyChainService' $L"
chk "LocationManager: there, providers passive and fused (FusedLocation, no source)" "grep -q 'CONTRACT location true providers \[passive, fused\]' $O/app.log"
chk "CameraManager: the placeholder's two cameras (no camera of the desktop), cameraserver there" "grep -q 'CONTRACT camera true ids 2' $O/app.log && ! grep -q 'Camera service is unavailable' $O/app.log"
chk "gpuservice there (GraphicsEnv)" "! grep -qE 'Failed to get gpu service|No GPU service' $O/app.log"
chk "BiometricManager: no hardware (BiometricService, AuthService)" "grep -q 'CONTRACT biometric true canAuthenticate 12' $O/app.log"
chk "TextServicesManager there" "grep -q 'CONTRACT textservices true' $O/app.log"
chk "AppWidgetManager: the feature app_widgets, AppWidgetService there, its providers listed" "grep -qE 'CONTRACT appwidget feature true manager true providers [0-9]+' $O/app.log"
# what the world asked at its start: "device-world: vulkan: devices N;device ...;level L;version V;compute C;"
VK=$(grep -m1 'device-world: vulkan: ' $O/broker.log); vk() { echo "$VK" | grep -oE ";$1 [0-9]+" | awk '{print $2}'; }
VE="level $(vk level) version $(vk version) compute $(vk compute)"; VE=$(echo "$VE" | sed -E 's/(level|version|compute) ( |$)/\1 none\2/g')
chk "the Vulkan hardware features from Venus in the world at its start ($(echo "$VK" | sed 's/.*vulkan: //' | cut -c1-160)): the app sees $VE" "echo '$VK' | grep -q 'vulkan: devices [1-9]' && grep -q 'CONTRACT vulkan $VE' $O/app.log && ! echo '$VE' | grep -q 'version none'"
# what the world asked at its start: "device-world: gles: version N;aep A;renderer ...; ro.opengles.version N"
GL=$(grep -m1 'device-world: gles: ' $O/broker.log); GV=$(echo "$GL" | sed -n 's/.*gles: version \([0-9]*\);.*/\1/p')
GH=$(printf '0x%x' ${GV:-0}); AEP=$(echo "$GL" | grep -q ';aep 1;' && echo true || echo false)
chk "OpenGL ES from the world's GLES at its start ($(echo "$GL" | sed 's/.*gles: //' | cut -c1-160)): the PackageManager's reqGlEsVersion $GH, not 0" \
  "[ -n '$GV' ] && [ '$GV' -ge 131072 ] && grep -qx 'feature:reqGlEsVersion=$GH' $O/features.txt && echo '$GL' | grep -q 'ro.opengles.version $GV\$'"
chk "... android.hardware.opengles.aep as that GLES has the extension pack ($AEP)" "[ \$(grep -cx 'feature:android.hardware.opengles.aep' $O/features.txt) = \$([ $AEP = true ] && echo 1 || echo 0) ]"
chk "the orientations android.hardware.screen.portrait and .landscape (as AOSP's PC device)" "grep -qx 'feature:android.hardware.screen.portrait' $O/features.txt && grep -qx 'feature:android.hardware.screen.landscape' $O/features.txt"
chk "android.hardware.wifi on every desktop (named deviation, F-R24)" "grep -qx 'feature:android.hardware.wifi' $O/features.txt"
chk "android.hardware.bluetooth, .bluetooth_le and .microphone on every desktop (named deviations, round R27)" "grep -qx 'feature:android.hardware.bluetooth' $O/features.txt && grep -qx 'feature:android.hardware.bluetooth_le' $O/features.txt && grep -qx 'feature:android.hardware.microphone' $O/features.txt"
chk "android.hardware.camera, .camera.front and .camera.any on every desktop, not .camera.autofocus (named deviation, round R33)" "grep -qx 'feature:android.hardware.camera' $O/features.txt && grep -qx 'feature:android.hardware.camera.front' $O/features.txt && grep -qx 'feature:android.hardware.camera.any' $O/features.txt && ! grep -qx 'feature:android.hardware.camera.autofocus' $O/features.txt"
chk "flag storage: a package of the system" "grep -q 'CONTRACT aconfig android.permission.flags true' $O/app.log"
chk "... and of a mainline module" "grep -q 'CONTRACT aconfig com.android.org.conscrypt.net.flags true' $O/app.log"
chk "PermissionController's page of the app's permissions is shown" "grep -q 'Displayed com.android.permissioncontroller/' $L"
chk "... its process does not crash" "[ -s $O/permissioncontroller.log ] && ! grep -q 'FATAL EXCEPTION' $O/permissioncontroller.log"
chk "OverlayManagerService there (cmd overlay)" "grep -qx 'rc 0' $O/overlays.txt"
chk "the file picker (OPEN_DOCUMENT of several files) is AhlDesktopFiles' picker, the system's document manager, started" "tail -1 $O/resolve-documents.txt | grep -qx 'io.github.jimbambuli.ahl.desktopfiles/.DesktopPicker' && grep -qx io.github.jimbambuli.ahl.desktopfiles $O/role-documents.txt && grep -q '^Status: ok' $O/start-documents.txt && grep -q 'picker: android.intent.action.OPEN_DOCUMENT for' $L"
chk "... its process does not crash" "! grep -q 'FATAL EXCEPTION' $O/desktopfiles.log"
world_end

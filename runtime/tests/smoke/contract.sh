#!/bin/bash
# Smoke test "contract": what apps expect of the system beside their window, as on a device, on world.sh in a desktop session; the contract app (public SDK only) is installed and started through PMS and AMS.
# Covers SearchManager, DropBox, clipboard, app details and permission pages, KeyChain, hardware-less services (location, camera, biometric), widgets, Vulkan/GLES features as the world asked at start, aconfig and the file picker.
# Named deviations: wifi, bluetooth, bluetooth_le and microphone are on every desktop; camera and camera.front only with a desktop camera.
# usage: contract.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.contract
world_start
install_apks $B/contract.apk
sh package list features > $O/features.txt 2>&1
FS=$(stat -f -c %T $H)   # the world's data
# an APK with its v4 signature beside it (.idsig), and the same with one byte changed
v4() { local id=$(sh package install-create | sed -n 's/.*\[\([0-9]*\)\].*/\1/p')   # NAME APK
  sh package install-write -S $(stat -c %s $2) $id hello4.apk < $2; sh package install-write -S $(stat -c %s $B/hello4.apk.idsig) $id hello4.apk.idsig < $B/hello4.apk.idsig
  sh package install-commit $id; sh package path io.github.jimbambuli.ahl.hello; echo "rc $?"; }
python3 -I -c 'import sys, zipfile
b = bytearray(open(sys.argv[1], "rb").read()); i = zipfile.ZipFile(sys.argv[1]).getinfo("classes.dex"); b[i.header_offset + 1000] ^= 1; open(sys.argv[2], "wb").write(b)' $B/hello4.apk $O/changed.apk
v4 changed $O/changed.apk > $O/v4-changed.txt 2>&1; v4 whole $B/hello4.apk > $O/v4.txt 2>&1; rm -f $O/changed.apk
# a new world has its default sounds once MediaProvider's first scan of the system's is done (RingtoneManager.ensureDefaultRingtones), as a device after its first boot
sound() { case "$(sh settings get system notification_sound 2> /dev/null)" in content:*) ;; *) return 1;; esac; }
await 30 sound
# received bytes of the computer's hardware interfaces (a bridge over one, containers, VPNs and loopback apart)
hw_rx() { local n=0 l; while read -r l; do l=${l/:/ }; set -- $l; [ -e /sys/class/net/$1/device ] && n=$((n + $2)); done < <(tail -n +3 /proc/net/dev); echo $n; }
RX0=$(hw_rx)
start main $P/.Main
waitfor 'CONTRACT details (started|failed)' 30; RX1=$(hw_rx)
waitfor 'Displayed com.android.settings/' 30
sleep 2
spectacle -b -n -f -o $O/shot.png > /dev/null 2>&1   # Settings' page as the desktop shows it (for a look, not checked)
for p in $(pgrep -s $BW); do grep -qsx hals /proc/$p/task/*/comm && tr '\0' '\n' < /proc/$p/environ | sed -n 's/^AHL_PATHS=//p' | tr ':' '\n'; done > $O/paths.txt
sh package query-services -a android.security.IKeyChainService > $O/keychain.txt 2>&1
sh activity start-activity -W -a android.intent.action.MANAGE_APP_PERMISSIONS --es android.intent.extra.PACKAGE_NAME $P > $O/start-permissions.txt 2>&1
waitfor 'Displayed com.android.permissioncontroller/' 30
sleep 3
sh overlay list > $O/overlays.txt 2>&1; echo "rc $?" >> $O/overlays.txt
sh activity start-activity -W -a android.intent.action.OPEN_DOCUMENT -c android.intent.category.OPENABLE -t '*/*' --ez android.intent.extra.ALLOW_MULTIPLE true > $O/start-documents.txt 2>&1
waitfor 'Displayed com.android.documentsui/' 30
sleep 3
sh activity start-activity -W -a android.intent.action.RINGTONE_PICKER --ei android.intent.extra.ringtone.TYPE 2 > $O/start-tones.txt 2>&1
for i in $(seq 50); do views soundpicker > $O/views-tones.txt; [ $(grep -c CheckedTextView $O/views-tones.txt) -ge 5 ] && break; sleep 0.2; done
spectacle -b -n -f -o $O/shot-tones.png > /dev/null 2>&1; key 4
dumpsys dropbox > $O/dropbox.txt 2>&1
dumpsys platform_compat > $O/compat.txt 2>&1
dumpsys activity activities > $O/activities.txt 2>&1
world_stop
applog $P > $O/app.log; applog com.android.settings > $O/settings.log; applog com.android.permissioncontroller > $O/permissioncontroller.log
applog com.android.documentsui > $O/documentsui.log
chk "SearchManager: getSystemService(SEARCH_SERVICE) gives one" "grep -q 'CONTRACT search true' $O/app.log"
chk "localhost is 127.0.0.1 first (AOSP's /system/etc/hosts)" "grep -q 'CONTRACT localhost \[localhost/127.0.0.1' $O/app.log"
chk "the root certificates as files, as native TLS stacks read them (/system/etc/security/cacerts)" "[ \$(sed -n 's/.*CONTRACT certificates //p' $O/app.log | head -1) -gt 100 ]"
chk "the font families of fonts.xml: cursive, casual, serif-monospace, sans-serif-smallcaps, source-sans-pro" "grep -q 'CONTRACT fonts cursive true casual true serif-monospace true sans-serif-smallcaps true source-sans-pro true no-such-family false' $O/app.log"
chk "words are hyphenated (de, en-US)" "grep -qE 'CONTRACT hyphens de Donau[a-z]*-\$' $O/app.log && grep -qE 'CONTRACT hyphens en-US inter[a-z]*-\$' $O/app.log"
chk "the system's sounds are in MediaStore: notification sounds to choose from, the default one plays (RingtoneManager)" "grep -qE 'CONTRACT tones [1-9][0-9]* default content://media/internal/audio/media/[0-9]+.* true\$' $O/app.log"
chk "... the system's sounds are below /product, as on a device; the default ones are cached (SettingsProvider)" "grep -qE 'Scanned internal .*, found [1-9]' $L && ! grep -q 'Failed to cache ringtone' $L && ! grep -q 'appear under' $L"
chk "an app lets the user choose a sound (RINGTONE_PICKER): AOSP's SoundPicker shows the notification sounds" "grep -q 'CONTRACT tone picker .*com.android.soundpicker' $O/app.log && [ \$(grep -c CheckedTextView $O/views-tones.txt) -ge 5 ]"
chk "canonical paths of the partitions' files are below their mount points, as on a device" "[ \$(sed -n 's/.*CONTRACT canonical //p' $O/app.log | head -1 | tr ' ' '\n' | head -7 | awk -F= '\$1 == \$2' | wc -l) = 7 ]"
chk "... of what the system makes for the apps' Conscrypt too: its link to the list of certificate logs leads there in an app's sandbox" "grep -q '^/data/misc/keychain=/' $O/paths.txt"
chk "StorageStatsManager counts an app's files: 1 MB files, 2 cache, 4 external files, 8 external cache, 16 obb" "grep -q 'CONTRACT sizes app 16 data 15 cache 10 external cache 8\$' $O/app.log"
chk "TetheringManager answers: no kind of tethering is supported, startTethering is refused (14: an app may not), no process of its own" \
  "grep -q 'CONTRACT tethering onTetheringSupported \[false\]' $O/app.log && grep -qE 'CONTRACT tethering onTetheringFailed \[14\]' $O/app.log && ! grep -q 'Start proc .*com.android.networkstack' $L"
chk "TrafficStats: mobile counters 0 (no mobile data), the app's own -1 (not counted); a usage callback registers and unregisters" \
  "grep -q 'CONTRACT traffic mobile 0 0 0 0\$' $O/app.log && grep -q 'CONTRACT traffic total [0-9]* uid -1\$' $O/app.log && grep -q 'CONTRACT traffic callback true' $O/app.log"
RX=$(sed -n 's/.*CONTRACT traffic total \([0-9]*\) .*/\1/p' $O/app.log | head -1)
if [ "$RX0" = 0 ]; then echo "note TrafficStats' total: no hardware interface here" >> $O/summary.txt
else chk "... the total is what the computer's hardware interfaces received since its start ($RX0 to $RX1 bytes: $RX)" "[ -n '$RX' ] && [ '$RX' -ge $RX0 ] && [ '$RX' -le $RX1 ]"; fi
chk "... no stand-in refuses a call of an app" "! grep -qE 'stand-in: .* from uid [1-9][0-9]{4,}: refused' $O/broker.log"
chk "an APK with a v4 signature (.idsig) installs; changed by one byte it does not" "grep -q '^package:/data/app/' $O/v4.txt && grep -q '^Failure' $O/v4-changed.txt && ! grep -q '^package:' $O/v4-changed.txt"
FV=$(sed -n "s/.*broker: fs-verity of the apps' file system: //p" $O/broker.log | head -1)
chk "... FileIntegrityManager says whether the apps' file system has fs-verity ($FS: $FV)" "[ -n '$FV' ] && grep -q 'CONTRACT verity $FV\$' $O/app.log"
chk "ECDH with a key of the keystore: both sides have the same secret" "grep -q 'CONTRACT agreement true' $O/app.log"
KL=$(sed -n 's/.*CONTRACT key level //p' $O/app.log | head -1)
chk "a key says what keeps it: software (level 0), no secure hardware ($KL)" "[ '$KL' = '0 secure hardware false' ]"
AT=$(sed -n 's/.*CONTRACT attestation //p' $O/app.log | head -1)
chk "a key with an attestation challenge: a chain that verifies, from the software root; it says software (level 0) of itself and of KeyMint, and nothing of hardware ($(echo "$AT" | cut -c1-200))" \
  "echo '$AT' | grep -q '^chain [23] levels 0 0 challenge true software true hardware false root .*Software Attestation Root'"
chk "UserDictionary's provider is there; KeyChain's install intent has its activity (CertInstaller)" "grep -q 'CONTRACT words true' $O/app.log && grep -q 'CONTRACT install certificate .*com.android.certinstaller' $O/app.log"
chk "an app that takes over the end of Android's splash screen (setOnExitAnimationListener; the desktop has none) shows its window" "grep -q 'Displayed $P/' $L"
chk "no camera: nothing answers \"take a photo\", \"record a video\"" "grep -q 'CONTRACT capture false false false false' $O/app.log"
chk "DocumentsUI's compatibility changes are known (an unknown one is on for every app)" "grep -q 'ChangeId(141600225; name=RESTRICT_STORAGE_ACCESS_FRAMEWORK' $O/compat.txt"
chk "DropBoxManager: there and answering" "grep -q 'CONTRACT dropbox true tag ' $O/app.log"
chk "... the system's entries reach DropBoxManagerService (BootReceiver's)" "grep -qE '^[0-9-]+ [0-9:.]+ SYSTEM_BOOT ' $O/dropbox.txt"
chk "ClipboardManager: a clip set is there (ClipboardService)" "grep -q 'CONTRACT clipboard true' $O/app.log"
chk "the app's details page: AOSP's Settings handles it" "grep -q 'CONTRACT details page com.android.settings/' $O/app.log"
chk "... the app starts it, Settings' activity is shown" "grep -q 'CONTRACT details started' $O/app.log && grep -q 'Displayed com.android.settings/' $L"
chk "... Settings' process does not crash" "[ -s $O/settings.log ] && ! grep -q 'FATAL EXCEPTION' $O/settings.log"
chk "KeyChainService resolves (the KeyChain app)" "grep -q 'name=com.android.keychain.KeyChainService' $O/keychain.txt && ! grep -q 'could not resolve KeyChainService' $L"
chk "LocationManager: there, providers passive and fused (FusedLocation, no source)" "grep -q 'CONTRACT location true providers \[passive, fused\]' $O/app.log"
chk "CameraManager: no camera (no camera of the desktop), cameraserver there" "grep -q 'CONTRACT camera true ids 0' $O/app.log && ! grep -q 'Camera service is unavailable' $O/app.log"
chk "gpuservice there (GraphicsEnv)" "! grep -qE 'Failed to get gpu service|No GPU service' $O/app.log"
chk "BiometricManager: no hardware (BiometricService, AuthService)" "grep -q 'CONTRACT biometric true canAuthenticate 12' $O/app.log"
chk "TextServicesManager there" "grep -q 'CONTRACT textservices true' $O/app.log"
chk "AppWidgetManager: the feature app_widgets, AppWidgetService there, its providers listed, none to be pinned (the desktop shows no widgets)" "grep -qE 'CONTRACT appwidget feature true manager true providers [0-9]+ pin false' $O/app.log"
# the world's start line: "device-world: vulkan: devices N;device ...;level L;version V;compute C;"
VK=$(grep -m1 'device-world: vulkan: ' $O/broker.log); vk() { echo "$VK" | grep -oE ";$1 [0-9]+" | awk '{print $2}'; }
VE="level $(vk level) version $(vk version) compute $(vk compute)"; VE=$(echo "$VE" | sed -E 's/(level|version|compute) ( |$)/\1 none\2/g')
chk "the Vulkan hardware features from Venus in the world at its start ($(echo "$VK" | sed 's/.*vulkan: //' | cut -c1-160)): the app sees $VE" "echo '$VK' | grep -q 'vulkan: devices [1-9]' && grep -q 'CONTRACT vulkan $VE' $O/app.log && ! echo '$VE' | grep -q 'version none'"
# the world's start line: "device-world: gles: version N;aep A;renderer ...; ro.opengles.version N"
GL=$(grep -m1 'device-world: gles: ' $O/broker.log); GV=$(echo "$GL" | sed -n 's/.*gles: version \([0-9]*\);.*/\1/p')
GH=$(printf '0x%x' ${GV:-0}); AEP=$(echo "$GL" | grep -q ';aep 1;' && echo true || echo false)
chk "OpenGL ES from the world's GLES at its start ($(echo "$GL" | sed 's/.*gles: //' | cut -c1-160)): the PackageManager's reqGlEsVersion $GH, not 0" \
  "[ -n '$GV' ] && [ '$GV' -ge 131072 ] && grep -qx 'feature:reqGlEsVersion=$GH' $O/features.txt && echo '$GL' | grep -q 'ro.opengles.version $GV\$'"
chk "... android.hardware.opengles.aep as that GLES has the extension pack ($AEP)" "[ \$(grep -cx 'feature:android.hardware.opengles.aep' $O/features.txt) = \$([ $AEP = true ] && echo 1 || echo 0) ]"
chk "the orientations android.hardware.screen.portrait and .landscape (as AOSP's PC device)" "grep -qx 'feature:android.hardware.screen.portrait' $O/features.txt && grep -qx 'feature:android.hardware.screen.landscape' $O/features.txt"
chk "android.hardware.wifi on every desktop (named deviation)" "grep -qx 'feature:android.hardware.wifi' $O/features.txt"
chk "android.hardware.bluetooth, .bluetooth_le and .microphone on every desktop (named deviations)" "grep -qx 'feature:android.hardware.bluetooth' $O/features.txt && grep -qx 'feature:android.hardware.bluetooth_le' $O/features.txt && grep -qx 'feature:android.hardware.microphone' $O/features.txt"
chk "sound output, cantSaveState and attestation keys of an app, as AOSP's products declare them" "grep -qx 'feature:android.hardware.audio.output' $O/features.txt && grep -qx 'feature:android.software.cant_save_state' $O/features.txt && grep -qx 'feature:android.hardware.keystore.app_attest_key' $O/features.txt"
chk "no IPsec tunnels (no CAP_NET_ADMIN), nothing said of CTS" "[ -s $O/features.txt ] && ! grep -qE '^feature:android.software.(ipsec|cts)' $O/features.txt"
chk "android.hardware.camera.any, not .camera, .camera.front and .camera.autofocus (no camera of the desktop: a device without one)" "grep -qx 'feature:android.hardware.camera.any' $O/features.txt && ! grep -qx 'feature:android.hardware.camera' $O/features.txt && ! grep -qx 'feature:android.hardware.camera.front' $O/features.txt && ! grep -qx 'feature:android.hardware.camera.autofocus' $O/features.txt"
chk "flag storage: a package of the system" "grep -q 'CONTRACT aconfig android.permission.flags true' $O/app.log"
chk "... and of a mainline module" "grep -q 'CONTRACT aconfig com.android.org.conscrypt.net.flags true' $O/app.log"
chk "PermissionController's page of the app's permissions is shown" "grep -q 'Displayed com.android.permissioncontroller/' $L"
chk "... its process does not crash" "[ -s $O/permissioncontroller.log ] && ! grep -q 'FATAL EXCEPTION' $O/permissioncontroller.log"
chk "OverlayManagerService there (cmd overlay)" "grep -qx 'rc 0' $O/overlays.txt"
chk "the file picker (DocumentsUI, OPEN_DOCUMENT of several files) is shown" "grep -q '^Status: ok' $O/start-documents.txt && grep -q 'Displayed com.android.documentsui/' $L"
chk "... its process does not crash (its theme overlays: OverlayManager)" "[ -s $O/documentsui.log ] && ! grep -q 'FATAL EXCEPTION' $O/documentsui.log"
world_end

#!/bin/bash
# devcase.sh OUTDIR CASE: a case in the installed Flatpak (FP_REF, default io.github.Jimbambuli.AHL//test099),
#   with the manifest's permissions, on the caller's (private) session bus with its own flatpak-portal: the broker as ahl
#   starts it (broker/device-world.sh, AHL_HOME the Flatpak's sandbox directory, ~/.var/app/<id>/sandbox, under a home of the
#   case's own, short for the sockets' paths: /var/tmp/ahlh.X), then devcase-in.sh's steps of CASE:
#   zyg    hello installed through PackageManagerService, started through ActivityManagerService: AOSP's zygote in the app's portal
#          sub-sandbox (box.sh appzygote) forks it, onResume, its window has a buffer in SurfaceFlinger (Venus render servers)
#   events the desktop's battery (UPower) and time zone (timedated) through the manifest's rights, from fakes on a test system
#          bus (tests/smoke/evfake.py): BatteryService's sticky BATTERY_CHANGED from the health HAL, TIMEZONE_CHANGED with the
#          desktop's new zone (natively the part events)
#   net    systest's step net on a fake NetworkManager (tests/smoke/nmfake.py) as the system bus: DnsResolver in ahl_resolv, https
#   download systest's step download on the fake NetworkManager: AOSP's DownloadProvider in the system's packages' portal
#          sub-sandbox fetches a file of a local HTTP server (outside the Flatpak, the shared network's loopback) into Download/
#          (tests/smoke/download.sh, natively the part download)
#   idleend what the world was told (a permission, an app op's mode, a setting, an app op noted, an app's use) is there at the next start
#          after the world ended by itself with nothing to do, as a device shuts down (tests/smoke/idleend.sh, natively the part idleend)
#   keep   systest's step keep: a media file in the app's own storage and in its directory of the shared storage, found and
#          opened by MediaPlayer again in a second run of the Flatpak on the same data (tests/smoke/keep.sh, natively the part keep)
#   mpris  an app's media session as a player of the desktop (ahl.DesktopMedia, MPRIS 2 on the session bus): its name under
#          the Flatpak's own, its state, PlayPause and Stop (natively the part mpris)
#   media  MediaCodec's first H.264 encoder and decoder are the GPU's: the Codec2 HAL's VA-API helper with the runtime's
#          FFmpeg and libva, its control socket at fd 9 into the HAL's portal sub-sandbox (systest's step codec; natively the
#          part sys)
#   web    the WebView test app: the WebView provider, its renderer an isolated process of the app
#   dex    hello's install dexopt by artd (dex2oat), its odex/vdex
#   audio  audioserver, AudioService and the audio HAL on a private PipeWire (through the manifest right xdg-run/pipewire-0, named to the
#          broker as AHL_PIPEWIRE), an app's bus, its AudioTrack plays (systest's step audio) through its own node of the
#          PipeWire graph; the session's Realtime portal never answers (tests/smoke/portalhung.py) and the HAL does not wait for it
#   pulse  the sound of audio on a desktop with PulseAudio and no PipeWire (a private pulseaudio, AHL_PULSEAUDIO; the manifest right pulseaudio): the app's
#          AudioTrack is a sink input of its own at the default sink (natively the part devaudiopulse)
#   starter the real starter app as the world's privileged app of /product (the Flatpak's, or FP_STARTER_APK): the
#          PackageManagerService comes up beside AOSP's PackageInstaller, the starter holds the role HOME, the widget picker
#          its «Add widget» opens (Settings' AppWidgetPickActivity: AppWidgetService's providers) is shown
#   update an update of the Flatpak (to the commit FP_UPDATE_COMMIT of its branch: a build with another starter app, signed
#          with another key; a test artifact: the same APK signed with AOSP's test key, build/make/target/product/security/testkey)
#          as a system update of the world: its fingerprints change and the PackageManager takes its upgrade path once
#          (package cache, the starter app's new certificate with its data kept, the boot dexopt boot-after-ota), AOSP's
#          notification of the system update after it as at the first start; at the next start without a change the same
#          fingerprints, no upgrade, no boot dexopt and no notification (each world runs until the user's state is written)
#   dnd    an APK dragged onto the starter app's window (SA5): the real starter app's window on a test session's desktop (KWin
#          or, with FP_COMPOSITOR=mutter, Mutter, on the caller's private runtime directory, as win), a program of the desktop
#          outside the Flatpak (testdnd --ft, flatpak/devdnd.sh: a file manager) drags a file the Flatpak does not see onto it as
#          a FileTransfer of the session's document portal; the broker retrieves it in the Flatpak's sandbox (no right of the
#          manifest), the starter takes the drop and installs the APK without a question (natively the parts dnd, dndmutter);
#          then the app win's file dragged out of its window onto that program: a document and FileTransfer of the session's
#          document portal from the Flatpak, which the program takes
#   win    hello's window on a desktop: a test session of KWin (kwin_wayland --virtual) or, with FP_COMPOSITOR=mutter, of
#          Mutter (mutter --headless, its screenshot a frame of its screen cast: tests/smoke/mutterseat.py over a PipeWire of
#          the session) on the caller's runtime directory, which must be a private one (never the user's session); the
#          Flatpak's composer3 with the Wayland bridge is the world's display, ActivityManagerService starts hello (am start
#          -W: Status ok), its task is an xdg_toplevel named as the app and shown, decorated by itself (the window bar back, the user's
#          choice for it: the bridge's shadow and resize band, the world's caption with Back and its insets; gamepad has the
#          default system: KWin decorates it, Mutter, which has no xdg-decoration, leaves it to the world's caption), the screenshot shows hello's pixels, the
#          pointer over hello's text field has the desktop's shapes (devpointer.sh: the default at the enter, then text)
#   zygend hello's zygote and portal sub-sandbox end after its process ended (am force-stop) and the grace period, its next
#          start starts a new one; the WebView app's zygote ends as well (ahl.SystemZygote AppZygote.idle); an
#          overlay of hello installed: idmap2d in its portal sub-sandbox makes its idmap in /data/resource-cache; no provider of
#          the world reported as crashing (ContentProviderHelper, frameworks/base uid-of-a-pid-as-started)
#   pidns  the process view of two apps of independent uids (isoapp, isoapp2): pid and mount namespaces, procfs, private markers;
#          a pidfd of another app, a shared user id (isoshare, isoshare2)
#          both ways, the broker's side with an app killed, its pid held by a process of no app, stopped and started again (tests/smoke/pidns.sh, natively the part pidns)
#   links  an app's symbolic links where the system works in its directories (tests/smoke/links.sh, natively the part links)
#   datapath an app's own data by the device's paths (/data/data/PKG with /data/user/0 a link to it, /storage/emulated/0/Android/...), which are symbolic
#          links in a portal sub-sandbox: as the app resolves them and as the framework does in its process (the volume of a
#          path, the space to allocate), for an app of its own uid, a shared user id and the system's packages; no path of
#          an app of another uid (tests/smoke/datapath.sh, natively the part datapath)
#   anr    an app that hangs: its report in /data/anr, which it reads as its exit's trace (tests/smoke/anr.sh, natively the part anr)
#   nativecrash native crashes of an app: am_crash, the exit's reason and tombstone (tests/smoke/nativecrash.sh, natively the part nativecrash); nativecrasharm64: of arm64 code
#   lazyend a lazy native service lives as long as it has clients: artd (its portal sub-sandbox) started by the boot dexopt and
#          by an install ends each time after its last use and starts again when asked for, is not ended while in use; an app
#          may not use the service manager's calls of a lazy service (tests/smoke/lazyend.sh, natively the part lazyend)
#   lmkd   AOSP's lmkd in its portal sub-sandbox with the broker's pid namespace (flatpak-spawn --share-pids): its triggers on the
#          machine's memory pressure and LowMemDetector's, ActivityManagerService's processes registered with it (its
#          pidfds), no kill without pressure, an app without a path to its socket, its restart (tests/smoke/lmkd.sh, natively
#          the part lmkd)
#   rpcrace a client that goes away while it sets up its RPC session (a connection that takes no data, a process killed) ends
#          its session, the broker serves on (tests/smoke/rpcrace.sh, natively the part rpcrace)
#   iso    isotest's isolated processes (android:isolatedProcess, an app zygote's, two instances): each in its own isolated uid
#          under seccomp and Landlock, every known way to the app's files, sockets, processes and the broker as the app tried
#          with direct system calls, and the app's way to them; the checks of tests/smoke/iso.sh's run with the kernel's Landlock
#   arm64  arm64 code of apps through the Flatpak's native bridge (Berberis with Digitalis' arm64 guest, in the device world
#          as on an x86_64 device with one): nbtest as x86_64 and as arm64 code gives the same lines (JNI, thread-local
#          storage, signals, direct system calls, code written at run time), a system call the seccomp filter of apps does
#          not allow ends the process from both alike, a program it runs (execve, Runtime.exec; arm64 through the bridge's
#          program runner) has the app's uid and reaches no more than the app, hello installed with --abi arm64-v8a loads its arm64 library; and
#          isotest installed with that ABI: its isolated processes under seccomp and Landlock, every known way tried by
#          arm64 code (tests/smoke/arm64check.sh, isocheck.sh; natively the parts arm64 and iso)
#   nblibs the libraries of an app kept in its APK (extractNativeLibs=false): an x86_64 one stays there, an arm64 one (code
#          through the native bridge) is extracted into the app's native library directory at its install as an ABI split
#          added to its base and at its update, and loads from there in the app's portal sub-sandbox (natively the part nblibs);
#          a library loaded by its absolute path in the APK or the native library directory through a class loader of the app's
#          own (the linker permits /data there by the file's real path: the registry and the app's data are below /data's
#          real directory) from the APK, the native library directory and the app's files directory; its data directories
#          are directories by the device's paths; another package's code (createPackageContext with it): its APK in the
#          resources, its library through its class loader, /data/app and its ~~ directory not listed
#   arm64win windows of arm64 code on a desktop (a test session of KWin or, with FP_COMPOSITOR=mutter, of Mutter, on the
#          caller's private runtime directory, as win): a native app (nattest installed with --abi arm64-v8a: NativeActivity
#          with the NDK's glue) draws 120 frames in an EGL window on its task's toplevel and gets a key from its input
#          queue; hello installed with that ABI renders with Vulkan from arm64 code on a SurfaceView (the bridge's proxy of
#          libvulkan, Venus); KWin's screenshot of the native app's window is kept (natively the part arm64)
#   shell  a test's shell commands (io.github.jimbambuli.ahl.shell's instrumentation, `am instrument`): UiAutomation's
#          executeShellCommand and executeShellCommandRwe run in the shell's portal sub-sandbox as the shell (uid 2000), the
#          connection handed to another app (io.github.jimbambuli.ahl.shell2) is refused, that app's own commands run as itself
#          (tests/smoke/shellcheck.sh, natively the part shell)
#   docfile a file of the desktop the Flatpak does not see, opened with an app as its desktop entry does (Exec of the
#          DynamicLauncher portal: flatpak run --file-forwarding --command=ahl ... --uri @@u %u @@ PACKAGE): a second
#          instance of the Flatpak gets it through the session's document portal (/run/flatpak/doc), the world that runs
#          (ahl boot in the first) hands it to the app as a content Uri of AhlDesktopFiles' provider, read only; the
#          data directory ahl's, under a short home as for devall
#   open   files of the desktop the Flatpak does not see opened with an app: the test app open installed in the world as
#          the user starts it (ahl boot) offers its desktop entry to the session's DynamicLauncher portal (a fake one,
#          tests/smoke/portalfake.py) with the file types it views and edits; the portal's command for it (flatpak run
#          --file-forwarding --command=ahl ... --uri @@u %u @@ PACKAGE) with the files' paths, as a file manager gives them: a
#          second instance gets each through the session's document portal (read and write, as flatpak run forwards it); a PDF
#          is viewed (VIEW, read only), a text edited (EDIT) and written back into the desktop's file; uninstalled, its entry
#          goes (Uninstall) (natively the part open)
#   jdwp   the debug way (ahl.Jdwp): ahl --debug of a debuggable app names its JDWP socket, where ART answers the
#          JDWP handshake and VirtualMachine.Version; an app that is not debuggable is refused, its sandbox has no control
#          socket (the world as the user starts it, its data directory under a short home as for devall)
#   splash ahl's splash screen (native/splash.c) at the start of the starter, as the desktop entry starts it: shown at
#          once, its steps, gone with the starter's window, the command after it; not while the world runs; a screenshot (KWin
#          of the session); the data directory ahl's, under a short home as for devall (natively the part splash)
#   quit   the desktop's «Quit» as Plasma's background apps call it: ActivateAction("quit") of org.freedesktop.Application at
#          the app ID, which the broker owns without a further right; the world shuts down, every process ends; the instances
#          xdg-desktop-portal's background monitor lists (KDE's backend, KWin of the session) (natively the part quit)
#   tray   a system tray on the session bus (tests/smoke/trayhost.py) gets AHL's icon through the manifest's right, reads the menu;
#          its «Quit AHL» ends the world (natively the parts tray and quit)
#   crash  the broker killed, as a crash ends it (ahl in the Flatpak with its own data directory, the broker an instance
#          of its own): the next command, at once, reaches no broker, waits for the crashed one's instance to end, starts the
#          next broker itself and is answered; no `ahl stop` in between (natively the part starter)
#   sfend  SurfaceFlinger killed, as if it crashed: the world ends and the next one comes by itself, without a command (natively the part sfend)
#   home   AHL_HOME naming a data directory outside the sandbox directory, or one below it: ahl refuses it at once
#          with the reason (any other directory than the sandbox directory itself would be given to sub-sandboxes by descriptors,
#          more than a portal call takes), nothing is made there; the sandbox directory named through a link is its own
#   devall an override with devices=all (the host's /dev in the sandbox, made in this installation and undone after the case):
#          ahl's start fails at once with the reason, nothing hangs or is left
#   fds    the sandboxes of every kind (box.sh: the shell's, native services' (idmap2d's too), the system's packages', an app's
#          with an isolated process, a shared user id's two packages) start on dbus-daemon's standard session bus, which takes
#          16 descriptors per message (a portal call passes one per path and forwarded descriptor, and stdin, stdout, stderr;
#          none for a view of the data directory given by its name, layout.sh): no portal call fails, an app's passes at most
#          7 (a shared user id's too: its packages' data in one directory), every other at most 7 (AHL_BOX_TRACE: the calls in the roles' logs); every socket path in the data directory
#          the broker serves by its path has at most 107 bytes
#   The session bus of every case is dbus-daemon's standard one (dbus-run-session without a configuration of its own).
#   entries desktop entries through the session's DynamicLauncher portal (a fake one, tests/smoke/portalfake.py): an installation
#          offers its entry (PrepareInstall, Install), an app without a launcher activity costs the portal no call, a portal that
#          hangs on PrepareInstall (as xdg-desktop-portal 1.22.1) is not called again until it answers; at the
#          next start (a second run of the Flatpak) only the offer that did not reach the portal (one without DynamicLauncher)
#          is made (once per installation)
#   notify notifications through the session's Notification portal (a fake one, tests/smoke/portalfake.py; the manifest has no
#          right on org.freedesktop.Notifications): hello's two reach the portal (AddNotification); its button there sends the
#          action's PendingIntent, a click (ActionInvoked of the portal) opens the activity the notification names and NMS's
#          auto-cancel removes it at the portal (RemoveNotification); an action of an id the world did not add is refused
#   midi   the desktop's MIDI devices (tests/smoke/midi.sh) through the manifest right xdg-run/pipewire-0, as audio: listed, notes and
#          system exclusive messages both ways, the NDK
#   print  printtest prints on the session's Print portal (a fake one, tests/smoke/printfake.py): the dialog with the app's window as
#          its parent, the document through the sandbox to the portal, a job the user cancels
#   calls  a messenger's calls through Telecom (tests/smoke/calls.sh) with the portal and the sound server: an incoming call reaches the
#          portal as urgent with Decline and Answer, rings and opens the app's window; answered there: voice and microphone; hung up there
#   clock  an alarm clock's timer an app asks for (tests/smoke/clock.sh): it keeps the world past 30 s without other work, rings although
#          the desktop's notification sounds are muted, and ends with the button of its notification at the portal
#   session the session ends as KDE ends it (its services stop, flatpak-portal.service among them) while hello runs: the
#          broker writes its services' pending state and ends (ahl.SessionEnd: its sandboxes are gone), starts no sandbox after it;
#          what was changed a moment before is there at the next start (natively the part persist)
#   microg microG installed by the user (FP_MICROG: the directory with its two APKs of microg.org/fdroid/repo) on a test
#          session's KWin, as arm64win: signature spoofing for microG's signer alone (a package named as GmsCore of another
#          signer and the test app, which ask for it, get nothing, by pm grant and an app op neither; GmsCore and its companion
#          are reported with Google's certificate), what an app with Play Services gets (account authenticator, push
#          registration, licensing, location service) and microG's self-check page (tests/smoke/microgcheck.sh, natively the
#          part microg)
#   gamepad game controllers: AOSP's EventHub reads /dev/input, which the Flatpak has with the manifest's right
#          --device=input. Started without it for this run alone (flatpak run --nodevice=input, as a user's override
#          would, and as a Flatpak before 1.15.6 starts it, which does not know the device) the world is a device without
#          game controllers (no /dev/input, the app lists the seat's devices alone, nothing fails). Then the same
#          installation started with the manifest's rights: the test pad (tests/smoke/uinput.py, outside the Flatpak) is
#          listed, its button reaches the app in the test session's KWin, a pad made meanwhile comes and goes, the
#          desktop's test keyboard is closed unread, the app's own sub-sandbox has no /dev/input (natively the part input)
#   sensors the desktop's sensors: a fake iio-sensor-proxy (tests/smoke/sensorfake.py) with a light, a proximity
#          and an orientation sensor on a test bus, which Flatpak proxies as the system bus. The manifest has the right to
#          talk to it; started without it for this run alone (flatpak run --system-no-talk-name=net.hadess.SensorProxy, as
#          a user's override would) the world is a device without sensors (none listed but the dynamic sensors' meta sensor,
#          no feature, nothing fails). Then the same installation started with the manifest's rights: the app senstest
#          lists the sensors and gets their readings and changes (natively the part sensors)
#   magnet the desktop's magnetometer where SensorFW runs it (sensors): a fake SensorFW (tests/smoke/sensorfwfake.py)
#          with a magnetometer on a test bus, which Flatpak proxies as the system bus, its data socket in OUTDIR (the world's
#          SENSORFW_SOCKET_PATH; the manifest's /run/sensord.sock is the machine's, which a test does not make). The manifest has
#          the right to talk to com.nokia.SensorService and the socket; started without the right to talk for this run alone
#          (flatpak run --system-no-talk-name=com.nokia.SensorService, as a user's override would) the world is a device without
#          a magnetometer (no magnetic field sensor, no feature compass, SensorFW not called, nothing fails). Then the same
#          installation started with the manifest's rights: the app senstest lists the magnetic field sensors and gets the field
#          (natively the part magnet)
#   phone  the desktop's modem (ModemManager): a fake ModemManager (tests/smoke/devfake.py mm: a modem with a SIM)
#          on a test bus, which Flatpak proxies as the system bus. The manifest has the right to talk to
#          org.freedesktop.ModemManager1; started without it for this run alone (flatpak run --system-no-talk-name, as a
#          user's override would) the world is a device without telephony (no feature, nothing fails). Then the same
#          installation started with the manifest's rights: the app dev sees the feature, the SIM, the network and the own
#          number (natively the part phone), and sends and receives an SMS (natively the part sms). Without the right the
#          packages of the uid radio are hidden at the world's start, with it shown again, and the phone process sets
#          telephony's properties
#   fprint the desktop's fingerprint reader (fprintd): a fake fprintd (tests/smoke/devfake.py fprint: one device,
#          the user's fingers right index and left thumb) on a test bus, which Flatpak proxies as the system bus. The manifest
#          has the right to talk to net.reactivated.Fprint; started without it for this run alone
#          (flatpak run --system-no-talk-name, as a user's override would) the world is a device without a reader (no
#          feature, fprintd not called, nothing fails). Then the same installation started with the manifest's rights: the
#          fingers enrolled at the desktop are Android's, FingerprintManager authenticates with a match, the device claimed
#          while Android verifies and released after it; BiometricPrompt: its dialog (AhlDesktopFiles), the sensor started
#          when it shows, a match (natively the part fprint); without the right BiometricPrompt ends at once with 12
#   nfc    the desktop's contactless reader (NFC/pcscd): a pcscd of the test's own with virtual readers (tests/smoke/pcscfake.py,
#          AHL_TEST_PCSC: tools/test-pcscd.sh), which Flatpak shows as the host's. Started without the manifest's right
#          --socket=pcsc (flatpak run --nosocket=pcsc) the world is a device without NFC; then with it: the feature, a tag in
#          reader mode, NDEF written, no app's sandbox reaches pcscd, the reader left alone without a window (natively the part nfc)
#   deskkey the screen lock as the desktop's key: the session's Secret portal a fake (tests/smoke/secretfake.py,
#          a test keyring's secret), the system bus a fake fprintd without a reader and a fake polkit (devfake.py fprint polkit)
#          through the manifest's right to talk to org.freedesktop.PolicyKit1: the lock set as the desktop's key with its recovery
#          code; BiometricPrompt's device credential confirmed by the desktop's password (polkit's CheckAuthorization of AHL's
#          action, the agent's yes), the key of each use works. Then the same data with another keyring's secret: the recovery
#          code's window at an app's start, the code unlocks, the lock a new desktop's key with the same code
#   location the desktop's location (GeoClue), AHL Settings' network provider in its mode desktop
#          (the default): the session's location portal is the machine's xdg-desktop-portal
#          (unchanged; its permission store activated on the session bus) with a fake GeoClue (tests/smoke/geocluefake.py)
#          on a test bus as its system bus and the fake's access dialog as its backend. No right of the manifest: the
#          portal asks the user at the first use: no, and the app gets no location; asked no more while the desktop keeps
#          the no; the answer taken back (flatpak permission-reset) and yes: the app gets GeoClue's locations through the
#          broker's session (ahl.HostLocation); its requests removed: GeoClue's client stops; a place set by hand with the mode
#          "place set by hand": the network provider reports it. No GPS (natively the part location: every mode)
#   usb    the desktop's USB devices (USB portal): the session's USB portal is the machine's xdg-desktop-portal
#          (unchanged) with the fake's dialog as its backend (tests/smoke/usbfake.py impl), which says no; its devices are the
#          machine's (udev), only enumerated: no device is opened. The manifest lets the portal enumerate every device
#          (--usb=all): the feature usb.host, the app usbtest lists the machine's devices without root hubs; its request is
#          the desktop's dialog for the Flatpak's id, no: not granted, openDevice refused (natively the part usb: a fake
#          portal, and the machine's, which lets a program of the host enumerate every device)
#   bt     the desktop's Bluetooth (a deliberate deviation from a device: Bluetooth): a fake BlueZ (tests/smoke/btfake.py) with an
#          adapter that is on and its devices on a test bus, which Flatpak proxies as the system bus. The manifest has the
#          right to talk to org.bluez and no Bluetooth sockets (--allow=bluetooth); started without the right for this run alone
#          (flatpak run --system-no-talk-name=org.bluez, as a user's override would) the world is a device whose Bluetooth
#          is off and cannot be switched on (the features, the service and the adapter there; nothing fails,
#          the stack is not bound). Then the same installation started with the manifest's rights: the app has the adapter (on, the desktop's name, its bonded device), an LE scan finds the
#          device with the filter's service, the app reaches no system bus and opens no Bluetooth socket; BlueZ pairs for
#          it (the world's own pairing, kept in its data) and it is a GATT client of a device; BlueZ's calls reach the
#          world through the bus proxy: RFCOMM connections handed over, an advertisement, a GATT service a central uses ; a
#          headset the desktop connects is an audio device of Android's and in the profile A2DP, and goes with it
#          (natively the part bt)
#   camera the desktop's cameras: a private PipeWire (through the manifest right xdg-run/pipewire-0, as audio) and a
#          fake camera portal on the session bus (camportal.py) that refuses the first two requests and allows the third. First
#          no camera (no features camera and camera.front); then a test camera comes: camtest
#          lists the camera and reads its characteristics without a call of the portal; its first stream asks
#          the portal (AccessCamera), is refused and does not start, the user is told once by a desktop notification (the
#          Notification portal, the fake's), not again for the second refusal; its next is allowed and runs on the PipeWire connection
#          the portal hands out (OpenPipeWireRemote): preview and JPEG with the test picture, a recorder's clip; the portal
#          is asked once for the streams after its yes (natively the part camera, without a portal)
#   cast   an app's screen capture (Android's permission plus the desktop's consent): the session's ScreenCast portal is the machine's xdg-desktop-portal (unchanged) with tests/smoke/portalimpl.py
#          as its backend (it answers as the user would), a private PipeWire with a compositor's stream (magenta). casttest's
#          request: Android's dialog (AhlDesktopFiles; its button pressed by the shell's input), then the desktop's through the
#          broker's bus of the Flatpak (no right of the manifest: a portal): yes, the projection mirrors Android's display
#          (casttest's green, no magenta), its end closes the portal's session; then no in the desktop's: RESULT_CANCELED
#          (natively the part cast, there with the desktop's pointer and the desktop's end of the sharing)
#   camdialog (a probe: it needs the machine's xdg-desktop-portal with KDE's or GTK's backend and AT-SPI) the case camera with the
#          desktop's own camera portal instead of the fake: xdg-desktop-portal and its permission store on the test session's
#          bus, the backend of the session's desktop (KDE's under KWin, GTK's under Mutter: FP_COMPOSITOR), whose dialog an
#          assistive technology answers by its buttons (camdialog.py). The first stream asks (the dialog): denied, it does
#          not start, and the next one is refused without a dialog (the desktop keeps a no as it keeps a yes); after the
#          user's reset of that answer (flatpak permission-reset) the next stream asks again: allowed, it runs, with no
#          further dialog, also at the next start of the Flatpak
#   setup  (needs the internet; a probe, tests/probes/setup) the world as the user starts it (ahl in the Flatpak, the
#          broker an instance of its own) with the Flatpak's starter app on a test session's desktop with a fake
#          NetworkManager whose network is the machine's: «Get apps (Aurora Store)» (Aurora Store installed, an anonymous
#          session, an app searched and installed), «Set up microG…», `ahl --setup-microg` for what is missing,
#          signature spoofing, microG's services and self-check page, an app built with Google Play Services (FP_GAPP its
#          APK, FP_GPKG its package) reaches GmsCore (setupcheck.sh, natively tests/probes/setup/setup.sh); with FP_AURORA_UI=1 also Aurora
#          Store's own pages and an install through it (taps at the places of one version of it, Google Play's answer: off by default;
#          the case takes up to 25 minutes)
#   setupneg the same with FP_STARTER_APK, a variant of the starter app built with other signers expected: every setup
#          ends without an installation
#   Results OUTDIR/summary.txt; exit 0 if all checks hold. Every process of the Flatpak must have ended afterwards.
#   env FP_APKS: the test apps (the broker directory of the build tree the Flatpak was built from; the product has none of them)
O=$(mkdir -p $1 && readlink -f $1); C=$2; F=$(cd $(dirname $0) && pwd -P); S=$F/../tests/smoke
REF=${FP_REF:-io.github.Jimbambuli.AHL//test099}; ID=${REF%//*} BR=${REF#*//}
mkdir -p $O/apk; for a in open hello gamepad senstest loctest usbtest bt systest files files2 web camtest camtest2 casttest ststarter st isoapp isoapp2 isoshare isoshare2 isotest prov work hellooverlay evtest shell shell2 win nbtest nattest libdirx libdirxe libdir_base libdir_arm64 libdir2_base libdir2_arm64 gmstest fakegms mod st_dbg dev contract audtest musictest call printtest clocktest crash; do cp ${FP_APKS:?the test apps}/$a.apk $O/apk/ || exit 2; done
[ -n "$FP_STARTER_APK" ] && cp $FP_STARTER_APK $O/apk/starter.apk
[ $C = update ] && [ -z "$FP_UPDATE_COMMIT" ] && { echo "devcase.sh update: FP_UPDATE_COMMIT, the commit to update to" >&2; exit 2; }
{ [ $C = win ] || [ $C = dnd ] || [ $C = camdialog ] || [ $C = arm64win ] || [ $C = microg ] || [ $C = gamepad ] || [ $C = setup ] || [ $C = setupneg ] || [ $C = splash ] || [ $C = quit ] || [ $C = tray ]; } && [ "$XDG_RUNTIME_DIR" = /run/user/$(id -u) ] && { echo "devcase.sh $C: a private XDG_RUNTIME_DIR, not the session's" >&2; exit 2; }
COMP=${FP_COMPOSITOR:-kwin}; case $COMP in kwin|mutter) ;; *) echo "devcase.sh: FP_COMPOSITOR kwin or mutter" >&2; exit 2;; esac
cp $F/devcase-in.sh $O/in.sh; cp $S/serving.sh $S/persistlib.sh $S/pidns.sh $S/links.sh $S/datapath.sh $S/anr.sh $S/nativecrash.sh $S/tombuid.py $S/lazyend.sh $S/lmkd.sh $S/rpcrace.sh $S/rpcrace.py $S/campid.sh $S/nspid.py $S/arm64check.sh $S/microgcheck.sh $S/viewdump.py $O/
# every case under a home of its own, short enough for the sockets' paths (the data directory at most 78 bytes): the data
# directory is the Flatpak's sandbox directory there, HT (ahl's default; layout.sh), where the portal finds the
# directories it gives sub-sandboxes by name; nothing of it is a --filesystem of the run. On a disk's file system as a user's
# home (FP_HOMES, default /var/tmp), not tmpfs: the linker checks no namespace for a library on tmpfs (memfd)
RH=$(mktemp -d ${FP_HOMES:-/var/tmp}/ahlh.XXXXXX); export HOME=$RH; HT=$RH/.var/app/$ID/sandbox; mkdir -p $HT
case $C in setup*) cp $F/../tests/probes/setup/setupcheck.sh $O/; rm -f $O/apk/gapp.apk $O/shot-want; [ -z "$FP_GAPP" ] || cp $FP_GAPP $O/apk/gapp.apk; echo "$FP_GPKG" > $O/gpkg; echo "$FP_AURORA_UI" > $O/auroraui
  [ $C = setup ] || [ -n "$FP_STARTER_APK" ] || { echo "devcase.sh setupneg: FP_STARTER_APK, the variant of the starter app" >&2; exit 2; };; esac
[ $C = microg ] && { mkdir -p $O/microg; cp ${FP_MICROG:?the directory with the APKs of microG}/*.apk $O/microg/ || exit 2; }   # into the Flatpak with OUTDIR
DD=; { [ $C = pidns ] || [ $C = docfile ] || [ $C = dnd ] || [ $C = open ]; } && DD=$(mktemp -d /tmp/ahl-doc.XXXXXX)
[ $C = open ] && python3 -I $S/openfiles.py $DD   # open: a PDF and a text, where the Flatpak does not see them
[ $C = dnd ] && cp $O/apk/hello.apk $DD/   # dnd: the APK a file manager offers, where the Flatpak does not see it
rm -f $O/reset-want $O/reset-done $O/shot-now $O/shot-done $O/shot.png $O/areas.txt $O/portal-end-now $O/world-ended $O/reuse-want $O/reuse.txt $O/in-done   # an earlier run's in the same directory
hw_rx() { local n=0 l; while read -r l; do l=${l/:/ }; set -- $l; [ -e /sys/class/net/$1/device ] && n=$((n + $2)); done < <(tail -n +3 /proc/net/dev); echo $n; }   # as contract.sh
RX0=$(hw_rx)
[ $C = pidns ] && { bash $O/pidns.sh host $O & }   # outside the Flatpak: the pid the probe names, held in the world's pid namespace
# folders: the case's own folders Download, Documents, Pictures, Music and Videos in its home, named by user-dirs.dirs of its
# configuration (the desktop's XDG_CONFIG_HOME, where Flatpak reads them for --filesystem=xdg-download, xdg-documents, ...), a
# picture of the desktop in Documents, a song in Music
if [ $C = folders ]; then export XDG_CONFIG_HOME=$RH/.config; mkdir -p $XDG_CONFIG_HOME $RH/Dl $RH/Docs $RH/Pic $RH/Mus $RH/Vid
  printf 'XDG_DOWNLOAD_DIR="$HOME/Dl"\nXDG_DOCUMENTS_DIR="$HOME/Docs"\nXDG_PICTURES_DIR="$HOME/Pic"\nXDG_MUSIC_DIR="$HOME/Mus"\nXDG_VIDEOS_DIR="$HOME/Vid"\n' > $XDG_CONFIG_HOME/user-dirs.dirs
  python3 -I -c 'import struct, sys
sys.stdout.buffer.write(b"RIFF" + struct.pack("<I", 36 + 1600) + b"WAVEfmt " + struct.pack("<IHHIIHH", 16, 1, 1, 8000, 16000, 2, 16) + b"data" + struct.pack("<I", 1600) + bytes(1600))' > $RH/Mus/desk-song.wav
  python3 -I -c 'import struct, sys, zlib
c = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
sys.stdout.buffer.write(b"\x89PNG\r\n\x1a\n" + c(b"IHDR", struct.pack(">IIBBBBB", 2, 2, 8, 2, 0, 0, 0)) + c(b"IDAT", zlib.compress(b"\0" + b"\xff\0\0" * 2 + b"\0" + b"\0\xff\0" * 2)) + c(b"IEND", b""))' > $RH/Docs/desk-before.png; fi
HS=; if [ $C = download ] || [ $C = folders ]; then   # outside the Flatpak: the local HTTP server (the network the manifest shares), its port in OUTDIR/port
  mkdir -p $O/www; echo "AHL download $$-$RANDOM" > $O/www/file.txt
  python3 -I -u -m http.server 0 --bind 127.0.0.1 --directory $O/www > $O/http.log 2>&1 & HS=$!
  for i in $(seq 50); do sed -n 's/.* port \([0-9]*\).*/\1/p' $O/http.log | head -1 > $O/port; [ -s $O/port ] && break; sleep 0.1; done; fi
# crash: outside the Flatpak, the broker of this run (its data directory is below RH) killed when in.sh asks (OUTDIR/kill-want)
[ $C = crash ] && { rm -f $O/kill-want $O/kill-done; ( for i in $(seq 3000); do [ -e $O/kill-want ] && break; sleep 0.1; done; [ -e $O/kill-want ] || exit 0
  p=$(pgrep -f "ahl.D broker $RH/" | head -1); [ -n "$p" ] && kill -KILL $p; echo "killed ${p:-none}" > $O/kill-done ) & }
# sfend: SurfaceFlinger of this run (a process above it has a path below RH in its environment)
[ $C = sfend ] && { rm -f $O/kill-want $O/kill-done; ( for i in $(seq 3000); do [ -e $O/kill-want ] && break; sleep 0.1; done; [ -e $O/kill-want ] || exit 0
  k=; for p in $(pgrep -x surfaceflinger); do q=$p; while [ "${q:-0}" -gt 1 ]; do tr '\0' '\n' < /proc/$q/environ 2> /dev/null | grep -qF "$RH/" && { k=$p; break 2; }
    q=$(sed -n 's/^PPid:[[:space:]]*//p' /proc/$q/status 2> /dev/null); done; done
  [ -n "$k" ] && kill -KILL $k; echo "killed ${k:-none}" > $O/kill-done ) & }
[ $C = devall ] && flatpak override --user --device=all $ID
export PULSE_SERVER=unix:$XDG_RUNTIME_DIR/pulse/native   # the manifest shares the sound server: never the machine's
t0=$(date +%s)
timeout -k 5 ${FMAX:-400} dbus-run-session -- bash -c '
  if [ '$C' = net ] || [ '$C' = download ] || [ '$C' = folders ] || [ '$C' = setup ] || [ '$C' = setupneg ]; then   # a fake NetworkManager on a test system bus (sysnet.sh), which Flatpak proxies as the system bus
    python3 -I '$S'/nmfake.py '$O'/nm.ctl host > '$O'/nmfake.log 2>&1 &
    for i in $(seq 50); do grep -q "^bus " '$O'/nmfake.log && break; sleep 0.1; done
    export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n "s/^bus //p" '$O'/nmfake.log); fi
  if [ '$C' = events ]; then   # UPower, timedated and logind of evfake.py as the system bus (events.sh); in.sh writes its commands to OUTDIR/ev.ctl
    mkfifo '$O'/ev.ctl; python3 -I '$S'/evfake.py '$O'/bus < '$O'/ev.ctl > '$O'/evfake.log 2>&1 & exec 7<> '$O'/ev.ctl
    for i in $(seq 50); do grep -q "^system " '$O'/evfake.log && break; sleep 0.1; done
    export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n "s/^system //p" '$O'/evfake.log); fi
  if [ '$C' = audio ] || [ '$C' = notify ] || [ '$C' = midi ] || [ '$C' = calls ] || [ '$C' = clock ]; then   # a private PipeWire (devaudio.sh) in the private runtime dir, which the manifest shares (xdg-run/pipewire-0)
    export PIPEWIRE_RUNTIME_DIR=$XDG_RUNTIME_DIR XDG_CONFIG_HOME='$O'/cfg PULSE_RUNTIME_PATH=$XDG_RUNTIME_DIR/pulse; mkdir -p '$O'/cfg
    # no device of the machine: the test plays to a null sink
    . '$S'/pwprivate.sh; pw_private '$O' pulse; pw_null_sink out rate=48000 channels=2
    export AHL_PIPEWIRE=$XDG_RUNTIME_DIR/pipewire-0   # where the manifest right xdg-run/pipewire-0 shares it (a runtime dir other than /run/user/UID: at its own path)
    if [ '$C' = notify ] || [ '$C' = clock ]; then export XDG_CURRENT_DESKTOP=KDE   # what mutes the notifications'"'"' streams; the null sink is recorded
      parec -d out.monitor --format=s16le --rate=48000 --channels=1 --raw > '$O'/out.raw & date +%s%3N > '$O'/rec-start.txt
      ( for i in $(seq 1200); do [ -e '$O'/mute-now ] && break; sleep 0.25; done
        pw-metadata -n route-settings 0 restore.stream.Output/Audio.media.role:Notification "{\"mute\":true,\"volumes\":[1.0],\"channels\":[\"MONO\"]}" Spa:String:JSON > '$O'/mute.txt 2>&1 ) & fi
    if [ '$C' = midi ]; then mkfifo '$O'/keys.ctl; PIPEWIRE_REMOTE=$AHL_PIPEWIRE '${FP_APKS%/broker}'/own/bin/testmidi "Test Keys" 1 2 0<> '$O'/keys.ctl > '$O'/keys.txt 2>&1 &
      ( for i in $(seq 1200); do [ -e '$O'/audio-now ] && break; sleep 0.25; done; sleep 1; pw-dump > '$O'/pwdump.json 2>/dev/null ) & fi
    if [ '$C' = calls ]; then export XDG_CURRENT_DESKTOP=KDE   # a microphone with a tone; the null sink is recorded
      mkfifo '$O'/mic.fifo; pactl load-module module-pipe-source source_name=mic file='$O'/mic.fifo format=s16le rate=48000 channels=1 > /dev/null; pactl set-default-source mic
      python3 -I -c "import math, struct, sys, time
f = open(sys.argv[1], \"wb\"); b = b\"\".join(struct.pack(\"<h\", int(12000 * math.sin(2 * math.pi * 330 * i / 48000))) for i in range(4800))
while True: f.write(b); f.flush(); time.sleep(0.1)" '$O'/mic.fifo 2> /dev/null &
      parec -d out.monitor --format=s16le --rate=48000 --channels=1 --raw > '$O'/out.raw & date +%s%3N > '$O'/rec-start.txt; fi
    if [ '$C' = audio ]; then
    python3 -I '$S'/portalhung.py > '$O'/portalhung.log 2>&1 &   # a Realtime portal that never answers (a hung xdg-desktop-portal)
    for i in $(seq 50); do grep -q "^owned" '$O'/portalhung.log && break; sleep 0.1; done
    ( for i in $(seq 1200); do [ -e '$O'/audio-now ] && break; sleep 0.25; done; pw-dump > '$O'/pwdump.json 2>/dev/null ) & fi; fi   # while the app runs (in.sh)
  if [ '$C' = pulse ]; then export PULSE_RUNTIME_PATH=$XDG_RUNTIME_DIR/pulse AHL_PIPEWIRE=; AHL_TEST_SOUND=pulse
    . '$S'/pwprivate.sh; sound_private '$O'; pw_null_sink out rate=48000 channels=2
    ( for i in $(seq 1200); do [ -e '$O'/audio-now ] && break; sleep 0.25; done; for k in sinks sink-inputs clients; do pactl -f json list $k > '$O'/pulse-$k.json 2>/dev/null; done ) & fi
  if [ '$C' = camera ] || [ '$C' = camdialog ]; then   # a private PipeWire as for audio, a test camera on it (tests/smoke/cam.sh) and the session'"'"'s camera portal: a fake one (camdialog: the desktop'"'"'s, below)
    export PIPEWIRE_RUNTIME_DIR=$XDG_RUNTIME_DIR XDG_CONFIG_HOME='$O'/cfg PULSE_RUNTIME_PATH=$XDG_RUNTIME_DIR/pulse; mkdir -p '$O'/cfg
    . '$S'/pwprivate.sh; pw_private '$O'
    testcam() { gst-launch-1.0 -q videotestsrc is-live=true pattern=smpte ! video/x-raw,format=YUY2,width=640,height=480,framerate=30/1 ! pipewiresink mode=provide max-lateness=100000000 stream-properties=props,media.class=Video/Source,media.role=Camera,node.name=ahl-raw,node.description=AHL-raw client-name=ahl-raw > '$O'/gst.log 2>&1 &
      for i in $(seq 100); do pw-cli ls Node 2>/dev/null | grep -q ahl-raw && break; sleep 0.1; done; }
    export AHL_PIPEWIRE=$XDG_RUNTIME_DIR/pipewire-0
    if [ '$C' = camera ]; then python3 -I '$F'/camportal.py $XDG_RUNTIME_DIR/pipewire-0 1,1,0 '$O'/notifications.log > '$O'/camportal.log 2>&1 &
      # the test camera only when in.sh asks: first none
      ( for i in $(seq 2400); do [ -e '$O'/cam-want ] && break; sleep 0.25; done; testcam; : > '$O'/cam-done ) &
    else   # the desktop: the compositor of this session, AT-SPI'"'"'s bus, the permission store, the desktop'"'"'s portal backend, xdg-desktop-portal
      testcam
      if [ '$COMP' = kwin ]; then kwin_wayland --virtual --no-lockscreen --socket ahlwin --width 1600 --height 1400 > '$O'/compositor.log 2>&1 &
      else GSETTINGS_BACKEND=memory mutter --headless --wayland --no-x11 --wayland-display ahlwin --virtual-monitor 1600x1400@60 > '$O'/compositor.log 2>&1 & fi
      for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/ahlwin ] && break; sleep 0.2; done; export WAYLAND_DISPLAY=ahlwin
      bash '$S'/atspibus.sh /usr/libexec/at-spi-bus-launcher > '$O'/atspi-bus.log 2>&1 &
      for i in $(seq 100); do grep -q "^atspi bus" '$O'/atspi-bus.log && break; sleep 0.1; done
      # xdg-desktop-portal, its permission store and the backend start as in a desktop session: activated by the bus, with the session'"'"'s environment
      mkdir -p '$O'/cfg/xdg-desktop-portal; printf "[preferred]\ndefault=%s\n" $([ '$COMP' = kwin ] && echo kde || echo gtk) > '$O'/cfg/xdg-desktop-portal/portals.conf
      dbus-update-activation-environment WAYLAND_DISPLAY XDG_CONFIG_HOME LANG=en_US.UTF-8 GSETTINGS_BACKEND=memory XDG_CURRENT_DESKTOP=$([ '$COMP' = kwin ] && echo KDE || echo GNOME) \
        $([ '$COMP' = kwin ] && echo QT_QPA_PLATFORM=wayland QT_LINUX_ACCESSIBILITY_ALWAYS_ON=1 || echo GDK_BACKEND=wayland)
      dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.StartServiceByName string:org.freedesktop.portal.Desktop uint32:0 > '$O'/xdp-start.txt 2>&1
      flatpak permission-reset '$ID' > '$O'/permissions-start.txt 2>&1   # a user who was never asked (the test'"'"'s home keeps the store of an earlier run)
      python3 -I '$F'/camdialog.py deny allow > '$O'/camdialog.log 2>&1 &
      ( for i in $(seq 1200); do [ -e '$O'/reset-want ] && break; sleep 0.25; done   # the user takes the answer back
        flatpak permissions devices > '$O'/permissions-denied.txt 2>&1; flatpak permission-reset '$ID' > '$O'/permissions-reset.txt 2>&1; flatpak permissions devices >> '$O'/permissions-reset.txt 2>&1; : > '$O'/reset-done ) & fi
    for i in $(seq 100); do dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner string:org.freedesktop.portal.Desktop 2>/dev/null | grep -q "boolean true" && break; sleep 0.1; done; fi
  if [ '$C' = setup ] || [ '$C' = setupneg ]; then   # the desktop: KWin of this session; its screenshots as in.sh asks (OUTDIR/shot-want: the name)
    KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1 kwin_wayland --virtual --no-lockscreen --socket ahlwin --width 1600 --height 1400 > '$O'/compositor.log 2>&1 &
    for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/ahlwin ] && break; sleep 0.2; done; export WAYLAND_DISPLAY=ahlwin
    ( while :; do if [ -s '$O'/shot-want ]; then QT_QPA_PLATFORM=wayland spectacle -b -n -f -o '$O'/shot-$(cat '$O'/shot-want).png > /dev/null 2>&1; rm -f '$O'/shot-want; fi; sleep 0.2; done ) & fi
  if [ '$C' = splash ] || [ '$C' = quit ] || [ '$C' = tray ] || [ '$C' = print ]; then   # the desktop: KWin of this session
    KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1 kwin_wayland --virtual --no-lockscreen --socket ahlwin --width 1600 --height 1400 > '$O'/compositor.log 2>&1 &
    for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/ahlwin ] && break; sleep 0.2; done; export WAYLAND_DISPLAY=ahlwin; fi
  if [ '$C' = splash ]; then   # the splash screens as the desktop has them (until in.sh ends): first seen and gone (ms, pid), their status, a screenshot
    ( F='$HT'/run/splash; seen=; ms() { date +%s%3N; }
      QT_QPA_PLATFORM=wayland spectacle -b -n -f -o '$O'/shot-empty.png > /dev/null 2>&1
      while [ ! -e '$O'/splash-stop ]; do
        for p in $(pgrep -f "ahl_splash $F "); do case " $seen " in *" $p "*) ;; *) seen="$seen $p"; echo "$(ms) $p $(cat '$O'/phase 2> /dev/null)" >> '$O'/splash-seen.txt;; esac; done
        for p in $seen; do kill -0 $p 2> /dev/null || grep -q " $p\$" '$O'/splash-gone.txt 2> /dev/null || echo "$(ms) $p" >> '$O'/splash-gone.txt; done
        [ ! -e '$O'/shot-splash.png ] && grep -q "^services" $F 2> /dev/null && QT_QPA_PLATFORM=wayland spectacle -b -n -f -o '$O'/shot-splash.png > /dev/null 2>&1
        [ -e '$O'/start-done ] && [ ! -e '$O'/splash-lines.txt ] && cp $F.last '$O'/splash-lines.txt   # the first start'"'"'s steps (ahl keeps them)
        sleep 0.05; done ) &
    ( for i in $(seq 1200); do [ -e '$O'/start-want ] && break; sleep 0.25; done   # the desktop entry'"'"'s command, the time of the click before it
      echo phase1 > '$O'/phase; date +%s%3N > '$O'/t0
      timeout 150 flatpak run --user --branch='$BR' --env=AHL_LOGS=verbose --command=ahl '$ID' --uri io.github.jimbambuli.ahl.settings > '$O'/start1.txt 2>&1; echo "rc $?" >> '$O'/start1.txt
      date +%s%3N > '$O'/t1; touch '$O'/start-done ) & fi
  if [ '$C' = quit ]; then   # xdg-desktop-portal with KDE'"'"'s backend (its background monitor); the desktop'"'"'s «Quit» once in.sh asks (OUTDIR/quit-want)
    mkdir -p '$O'/cfg/xdg-desktop-portal; printf "[preferred]\ndefault=kde\n" > '$O'/cfg/xdg-desktop-portal/portals.conf
    dbus-update-activation-environment WAYLAND_DISPLAY XDG_CONFIG_HOME='$O'/cfg LANG=en_US.UTF-8 XDG_CURRENT_DESKTOP=KDE QT_QPA_PLATFORM=wayland
    dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.StartServiceByName string:org.freedesktop.portal.Desktop uint32:0 > '$O'/xdp-start.txt 2>&1
    ( for i in $(seq 1200); do [ -e '$O'/quit-want ] && break; sleep 0.25; done
      owner() { gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus --method org.freedesktop.DBus.NameHasOwner '$ID' 2>&1; }
      owner > '$O'/quit-owner.txt
      for i in $(seq 40); do gdbus call --session --dest org.freedesktop.background.Monitor --object-path /org/freedesktop/background/monitor --method org.freedesktop.DBus.Properties.Get org.freedesktop.background.Monitor BackgroundApps > '$O'/background.txt 2>&1
        grep -q "'$ID'" '$O'/background.txt && break; sleep 0.5; done
      flatpak ps --columns=instance,application,pid > '$O'/instances.txt 2>&1
      timeout 30 gdbus call --session --dest '$ID' --object-path /io/github/Jimbambuli/AHL --method org.freedesktop.Application.ActivateAction quit "[]" "{}" > '$O'/quit.txt 2>&1; echo "rc $?" >> '$O'/quit.txt
      for i in $(seq 300); do owner | grep -q false && break; sleep 0.1; done; owner > '$O'/quit-owner2.txt; : > '$O'/quit-done ) & fi
  if [ '$C' = tray ]; then   # the desktop'"'"'s tray once the world runs, its click on «Quit AHL» (OUTDIR/quit-want)
    ( for i in $(seq 1200); do [ -e '$O'/quit-want ] && break; sleep 0.25; done
      mkfifo '$O'/tray.in; python3 -I '$S'/trayhost.py < '$O'/tray.in > '$O'/tray.txt 2>&1 & exec 5> '$O'/tray.in
      line() { for i in $(seq 200); do grep -q "$1" '$O'/tray.txt && break; sleep 0.1; done; }
      line "^icon"; echo menu >&5; line "^end"; echo "click Quit AHL" >&5; line "^gone"; exec 5>&-; : > '$O'/quit-done ) & fi
  if [ '$C' = arm64win ] || [ '$C' = microg ] || [ '$C' = gamepad ]; then   # the desktop: the compositor of this session; KWin'"'"'s screenshot when in.sh asks (the native app, microG'"'"'s self-check page shown)
    if [ '$COMP' = kwin ]; then
      KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1 kwin_wayland --virtual --no-lockscreen --socket ahlwin --width 1600 --height 1400 > '$O'/compositor.log 2>&1 &
    else GSETTINGS_BACKEND=memory mutter --headless --wayland --no-x11 --wayland-display ahlwin --virtual-monitor 1600x1400@60 > '$O'/compositor.log 2>&1 & fi
    for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/ahlwin ] && break; sleep 0.2; done; export WAYLAND_DISPLAY=ahlwin
    ( for i in $(seq 1200); do [ -e '$O'/shot-now ] && break; sleep 0.25; done
      [ '$COMP' = kwin ] && QT_QPA_PLATFORM=wayland spectacle -b -n -f -o '$O'/shot.png > /dev/null 2>&1; : > '$O'/shot-done ) & fi
  if [ '$C' = win ] || [ '$C' = dnd ]; then   # the desktop: the compositor of this session; win: its screenshot when in.sh asks (hello shown); dnd: devdnd.sh
    if [ '$COMP' = kwin ]; then
      KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1 kwin_wayland --virtual --no-lockscreen --socket ahlwin --width 1600 --height 1400 > '$O'/compositor.log 2>&1 &
    else   # a PipeWire of the session for the screen cast; WirePlumber leaves the computer'"'"'s devices alone (as window.sh)
      . '$S'/pwprivate.sh; pw_private '$O'
      GSETTINGS_BACKEND=memory mutter --headless --wayland --no-x11 --wayland-display ahlwin --virtual-monitor 1600x1400@60 > '$O'/compositor.log 2>&1 & fi
    for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/ahlwin ] && break; sleep 0.2; done; export WAYLAND_DISPLAY=ahlwin
    [ '$C' = dnd ] && { bash '$F'/devdnd.sh '$O' '$COMP' '${FP_APKS%/broker}'/own/bin '$DD'/hello.apk > '$O'/devdnd.txt 2>&1 & }
    [ '$C' = win ] && ( for i in $(seq 1200); do [ -e '$O'/shot-now ] && break; sleep 0.25; done
      if [ '$COMP' = kwin ]; then QT_QPA_PLATFORM=wayland spectacle -b -n -f -o '$O'/shot.png > /dev/null 2>&1
        python3 -I '$S'/windowshot.py '$O'/shot.png 2a7f62 > '$O'/areas.txt 2>&1
        bash '$F'/devpointer.sh '$O' kwin '${FP_APKS%/broker}'/own/bin/fakein
      else { echo "shot '$O'/shot.png"; for i in $(seq 150); do grep -qs "^done shot" '$O'/seat.txt && break; sleep 0.1; done
          python3 -I '$S'/windowshot.py '$O'/shot.png 2a7f62 > '$O'/areas.txt 2>&1
          bash '$F'/devpointer.sh '$O' mutter > '$O'/pointer-steps.txt; cat '$O'/pointer-steps.txt; n=$(wc -l < '$O'/pointer-steps.txt)
          for i in $(seq 50); do [ $(grep -c "^done" '$O'/seat.txt) -gt $n ] && break; sleep 0.1; done; } \
        | AHL_SEAT_SCREEN=1 python3 -I '$S'/mutterseat.py > '$O'/seat.txt 2>&1; fi
      : > '$O'/shot-done ) & fi
  if [ '$C' = win ]; then   # the session'"'"'s Settings portal: a fake one with the desktop'"'"'s look (KDE under KWin, GNOME under Mutter)
    if [ '$COMP' = kwin ]; then printf "%s\n" "org.kde.kdeglobals.Colors:Header BackgroundNormal s 222,224,226" "org.kde.kdeglobals.Colors:Header ForegroundNormal s 35,38,41"
    else printf "%s\n" "org.freedesktop.appearance color-scheme u 0" "org.gnome.desktop.interface font-name s Adwaita Sans 11"; fi > '$O'/look.txt
    AHL_FAKE_LOOK='$O'/look.txt python3 -I '$S'/portalfake.py '$O'/pf > '$O'/settings-portal.log 2>&1 &
    for i in $(seq 50); do dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner string:org.freedesktop.portal.Desktop 2>/dev/null | grep -q "boolean true" && break; sleep 0.1; done; fi
  if [ '$C' = notify ] || [ '$C' = calls ] || [ '$C' = clock ]; then   # the session'"'"'s Notification portal: a fake one (clicks: in.sh writes OUTDIR/pf.click)
    python3 -I '$S'/portalfake.py '$O'/pf > '$O'/notify-portal.log 2>&1 &
    for i in $(seq 50); do dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner string:org.freedesktop.portal.Desktop 2>/dev/null | grep -q "boolean true" && break; sleep 0.1; done; fi
  if [ '$C' = print ]; then   # the session'"'"'s Print portal: a fake one, the documents it gets in OUTDIR/pdf
    mkdir -p '$O'/pdf; rm -f '$O'/pdf/*; python3 -I '$S'/printfake.py '$O'/pdf > '$O'/print-portal.log 2>&1 &
    for i in $(seq 100); do grep -qs ready '$O'/print-portal.log && break; sleep 0.1; done; fi
  if [ '$C' = entries ] || [ '$C' = open ]; then   # the session'"'"'s DynamicLauncher portal: a fake one (it writes nothing; ARG.menu-hang: it hangs 15 s)
    python3 -I '$S'/portalfake.py '$O'/pf > '$O'/launcher.log 2>&1 &
    for i in $(seq 50); do dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner string:org.freedesktop.portal.Desktop 2>/dev/null | grep -q "boolean true" && break; sleep 0.1; done; fi
  if [ '$C' = sensors ]; then   # the fake iio-sensor-proxy as the system bus; in.sh writes its commands to OUTDIR/sensors.ctl
    rm -f '$O'/sensors.ctl '$O'/sysbus; mkfifo '$O'/sensors.ctl; exec 7<> '$O'/sensors.ctl
    python3 -I '$S'/sensorfake.py '$O'/sysbus own HasAmbientLight=true LightLevel=120.0 HasProximity=true HasAccelerometer=true "AccelerometerOrientation=\"normal\"" < '$O'/sensors.ctl > '$O'/sensorfake.log 2>&1 &
    for i in $(seq 50); do grep -q "^bus " '$O'/sensorfake.log && break; sleep 0.1; done
    export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n "s/^bus //p" '$O'/sensorfake.log)
    flatpak info --user --show-permissions '$ID'//'$BR' > '$O'/permissions.txt 2>&1; fi
  if [ '$C' = magnet ]; then   # the fake SensorFW as the system bus, its data socket in OUTDIR; in.sh writes its commands to OUTDIR/magnet.ctl
    rm -f '$O'/magnet.ctl '$O'/sysbus; mkfifo '$O'/magnet.ctl; exec 7<> '$O'/magnet.ctl
    python3 -I '$S'/sensorfwfake.py '$O'/sysbus '$O'/sensord.sock own < '$O'/magnet.ctl > '$O'/sensorfwfake.log 2>&1 &
    for i in $(seq 50); do grep -q "^bus " '$O'/sensorfwfake.log && break; sleep 0.1; done
    export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n "s/^bus //p" '$O'/sensorfwfake.log)
    flatpak info --user --show-permissions '$ID'//'$BR' > '$O'/permissions.txt 2>&1; fi
  if [ '$C' = phone ]; then   # the fake ModemManager (a modem with a SIM) as the system bus
    rm -f '$O'/phone.ctl '$O'/sysbus; mkfifo '$O'/phone.ctl; exec 7<> '$O'/phone.ctl
    python3 -I '$S'/devfake.py '$O'/sysbus mm < '$O'/phone.ctl > '$O'/mmfake.log 2>&1 &
    for i in $(seq 50); do grep -q "^bus " '$O'/mmfake.log && break; sleep 0.1; done
    export DBUS_SYSTEM_BUS_ADDRESS=unix:path='$O'/sysbus
    flatpak info --user --show-permissions '$ID'//'$BR' > '$O'/permissions.txt 2>&1; fi
  if [ '$C' = fprint ]; then   # the fake fprintd (one device, two fingers) as the system bus; in.sh writes its commands to OUTDIR/fprint.ctl
    rm -f '$O'/fprint.ctl '$O'/sysbus; mkfifo '$O'/fprint.ctl; exec 7<> '$O'/fprint.ctl
    python3 -I '$S'/devfake.py '$O'/sysbus fprint < '$O'/fprint.ctl > '$O'/fprintfake.log 2>&1 &
    for i in $(seq 50); do grep -q "^bus " '$O'/fprintfake.log && break; sleep 0.1; done
    export DBUS_SYSTEM_BUS_ADDRESS=unix:path='$O'/sysbus
    flatpak info --user --show-permissions '$ID'//'$BR' > '$O'/permissions.txt 2>&1; fi
  export PCSCLITE_CSOCK_NAME=/nonexistent/pcscd.comm   # never the pcscd of the machine
  if [ '$C' = nfc ]; then   # the pcscd of the test with a contactless reader; in.sh writes its commands to OUTDIR/nfc.ctl
    rm -f '$O'/nfc.ctl; mkfifo '$O'/nfc.ctl; exec 7<> '$O'/nfc.ctl
    mkdir -p $XDG_RUNTIME_DIR/pcsc   # not in OUTDIR, which the sandbox sees
    python3 -I '$S'/pcscfake.py $XDG_RUNTIME_DIR/pcsc '$AHL_TEST_PCSC' < '$O'/nfc.ctl > '$O'/pcscfake.log 2>&1 &
    for i in $(seq 50); do grep -q "^ready" '$O'/pcscfake.log && break; sleep 0.1; done; sleep 1; export PCSCLITE_CSOCK_NAME=$XDG_RUNTIME_DIR/pcsc/pcscd.comm
    flatpak info --user --show-permissions '$ID'//'$BR' > '$O'/permissions.txt 2>&1; fi
  if [ '$C' = deskkey ]; then   # the fake fprintd (no reader) and polkit as the system bus (OUTDIR/key.ctl), the Secret portal on the session bus (OUTDIR/secret.ctl)
    rm -f '$O'/key.ctl '$O'/secret.ctl '$O'/sysbus; mkfifo '$O'/key.ctl '$O'/secret.ctl; exec 7<> '$O'/key.ctl 6<> '$O'/secret.ctl
    python3 -I '$S'/devfake.py '$O'/sysbus fprint polkit < '$O'/key.ctl > '$O'/keyfake.log 2>&1 &
    for i in $(seq 50); do grep -q "^bus " '$O'/keyfake.log && break; sleep 0.1; done
    echo "reader 0" >&7; echo "pkanswer wait" >&7
    export DBUS_SYSTEM_BUS_ADDRESS=unix:path='$O'/sysbus
    python3 -I '$S'/secretfake.py "test keyring secret" < '$O'/secret.ctl > '$O'/secretfake.log 2>&1 &
    for i in $(seq 50); do grep -q "^own" '$O'/secretfake.log && break; sleep 0.1; done
    flatpak info --user --show-permissions '$ID'//'$BR' > '$O'/permissions.txt 2>&1; fi
  if [ '$C' = location ]; then   # the machine'"'"'s location portal on a fake GeoClue (its system bus) with the fake'"'"'s access dialog; in.sh writes the fake'"'"'s commands to OUTDIR/loc.ctl
    rm -f '$O'/loc.ctl '$O'/sysbus; mkfifo '$O'/loc.ctl; exec 7<> '$O'/loc.ctl
    python3 -I '$S'/geocluefake.py '$O'/sysbus session < '$O'/loc.ctl > '$O'/geocluefake.log 2>&1 &
    for i in $(seq 100); do grep -q "^system " '$O'/geocluefake.log && break; sleep 0.1; done
    mkdir -p '$O'/portals; printf "[portal]\nDBusName=org.freedesktop.impl.portal.desktop.ahltest\nInterfaces=org.freedesktop.impl.portal.Access\n" > '$O'/portals/ahltest.portal
    printf "[preferred]\ndefault=ahltest\n" > '$O'/portals/portals.conf
    DBUS_SYSTEM_BUS_ADDRESS=$(sed -n "s/^system //p" '$O'/geocluefake.log) XDG_DESKTOP_PORTAL_DIR='$O'/portals /usr/libexec/xdg-desktop-portal -v > '$O'/xdp.log 2>&1 &
    for i in $(seq 100); do dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner string:org.freedesktop.portal.Desktop 2>/dev/null | grep -q "boolean true" && break; sleep 0.1; done
    flatpak permission-reset '$ID' > '$O'/permissions-start.txt 2>&1; echo "answer no" >&7
    ( for i in $(seq 1200); do [ -e '$O'/reset-want ] && break; sleep 0.25; done   # the user takes the answer back
      flatpak permissions location > '$O'/permissions-denied.txt 2>&1; flatpak permission-reset '$ID' > '$O'/permissions-reset.txt 2>&1; echo "answer yes" >&7; : > '$O'/reset-done ) &
    flatpak info --user --show-permissions '$ID'//'$BR' > '$O'/permissions.txt 2>&1; fi
  if [ '$C' = cast ]; then   # the machine'"'"'s ScreenCast portal with portalimpl.py (it answers as the user would; no while OUTDIR/deny exists), a private PipeWire with a compositor'"'"'s stream
    export PIPEWIRE_RUNTIME_DIR=$XDG_RUNTIME_DIR XDG_CONFIG_HOME='$O'/cfg; mkdir -p '$O'/cfg
    . '$S'/pwprivate.sh; pw_private '$O'
    gst-launch-1.0 -q videotestsrc is-live=true pattern=solid-color foreground-color=0xffff00ff ! video/x-raw,format=BGRx,width=1280,height=720,framerate=30/1 ! pipewiresink mode=provide client-name=ahl-testscreen stream-properties=props,media.class=Video/Source,node.name=ahl-testscreen > '$O'/gst.log 2>&1 &
    for i in $(seq 100); do pw-cli ls Node 2>/dev/null | grep -q ahl-testscreen && break; sleep 0.1; done
    AHL_IMPL_SCREEN=ahl-testscreen AHL_IMPL_SCREEN_DENY='$O'/deny python3 -I '$S'/portalimpl.py > '$O'/impl.log 2>&1 &
    for i in $(seq 100); do dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner string:org.freedesktop.impl.portal.desktop.ahl 2>/dev/null | grep -q "boolean true" && break; sleep 0.1; done
    mkdir -p '$O'/portals; printf "[portal]\nDBusName=org.freedesktop.impl.portal.desktop.ahl\nInterfaces=org.freedesktop.impl.portal.ScreenCast\n" > '$O'/portals/ahl.portal
    printf "[preferred]\ndefault=ahl\n" > '$O'/portals/portals.conf
    XDG_DESKTOP_PORTAL_DIR='$O'/portals /usr/libexec/xdg-desktop-portal -v > '$O'/xdp.log 2>&1 &
    for i in $(seq 100); do dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner string:org.freedesktop.portal.Desktop 2>/dev/null | grep -q "boolean true" && break; sleep 0.1; done; fi
  if [ '$C' = usb ]; then   # the machine'"'"'s USB portal with the fake'"'"'s dialog, which says no: the machine'"'"'s devices are enumerated, none is opened
    rm -f '$O'/usb.ctl; mkfifo '$O'/usb.ctl; exec 7<> '$O'/usb.ctl; mkdir -p '$O'/usbdev
    python3 -I '$S'/usbfake.py impl '$O'/usbdev < '$O'/usb.ctl > '$O'/usbfake.log 2>&1 &
    for i in $(seq 100); do grep -q "^own " '$O'/usbfake.log && break; sleep 0.1; done
    mkdir -p '$O'/portals; printf "[portal]\nDBusName=org.freedesktop.impl.portal.desktop.ahltest\nInterfaces=org.freedesktop.impl.portal.Usb\n" > '$O'/portals/ahltest.portal
    printf "[preferred]\ndefault=ahltest\n" > '$O'/portals/portals.conf
    XDG_DESKTOP_PORTAL_DIR='$O'/portals /usr/libexec/xdg-desktop-portal -v > '$O'/xdp.log 2>&1 &
    for i in $(seq 100); do dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner string:org.freedesktop.portal.Desktop 2>/dev/null | grep -q "boolean true" && break; sleep 0.1; done
    echo "answer no no no" >&7
    for d in /sys/bus/usb/devices/*; do [ -f $d/idVendor ] && echo "$(cat $d/idVendor):$(cat $d/idProduct) $(cat $d/bDeviceClass)"; done > '$O'/sysfs-usb.txt
    flatpak info --user --show-permissions '$ID'//'$BR' > '$O'/permissions.txt 2>&1; fi
  if [ '$C' = bt ]; then   # the fake BlueZ as the system bus
    rm -f '$O'/bt.ctl '$O'/sysbus; mkfifo '$O'/bt.ctl; exec 7<> '$O'/bt.ctl
    python3 -I '$S'/btfake.py '$O'/sysbus < '$O'/bt.ctl > '$O'/btfake.log 2>&1 &
    for i in $(seq 50); do grep -q "^bus " '$O'/btfake.log && break; sleep 0.1; done
    export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n "s/^bus //p" '$O'/btfake.log)
    flatpak info --user --show-permissions '$ID'//'$BR' > '$O'/permissions.txt 2>&1; fi
  if [ '$C' = gamepad ]; then   # the test pad and a keyboard that is the desktop'"'"'s (uinput.py: nothing is written to that one); in.sh writes its lines to OUTDIR/pad.ctl
    rm -f '$O'/pad.ctl; mkfifo '$O'/pad.ctl; exec 7<> '$O'/pad.ctl
    python3 -I '$S'/uinput.py '$O'/nodes "ahl test gamepad fp$$:045e:028e" "ahl test keyboard fp$$:1209:7a7a" < '$O'/pad.ctl > '$O'/uinput.log 2>&1 &
    for i in $(seq 100); do [ $(wc -l < '$O'/nodes 2>/dev/null || echo 0) -ge 2 ] && break; sleep 0.1; done
    flatpak info --user --show-permissions '$ID'//'$BR' > '$O'/permissions.txt 2>&1; fi
  /usr/libexec/flatpak-portal > '$O'/portal.log 2>&1 & PP=$!
  [ '$C' = session ] && ( for i in $(seq 1200); do [ -e '$O'/portal-end-now ] && break; sleep 0.25; done; kill $PP ) &
  for i in $(seq 50); do dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner string:org.freedesktop.portal.Flatpak 2>/dev/null | grep -q "boolean true" && break; sleep 0.1; done
  if [ '$C' = pidns ]; then   # a file of the desktop the Flatpak does not see, for it through the session'"'"'s document portal (OUTDIR/doc-path: its place in the portal'"'"'s mount)
    echo "hello document" > '$DD'/reopen-doc.txt; timeout 30 flatpak document-export -r -a '$ID' '$DD'/reopen-doc.txt > '$O'/doc.txt 2>&1
    sed -n "s|.*/doc/\\([^/]*/reopen-doc.txt\\)$|\\1|p" '$O'/doc.txt > '$O'/doc-path; fi
  if [ '$C' = docfile ]; then   # once the first instance asks (OUTDIR/docfile-want): the desktop entry'"'"'s command, a second instance
    echo "hello file" > '$DD'/note.txt
    ( for i in $(seq 1200); do [ -e '$O'/docfile-want ] && break; sleep 0.25; done
      timeout 120 flatpak run --user --branch='$BR' --file-forwarding --command=ahl '$ID' --uri @@u file://'$DD'/note.txt @@ io.github.jimbambuli.ahl.st > '$O'/docfile.txt 2>&1
      echo "rc $?" >> '$O'/docfile.txt; touch '$O'/docfile-done ) & fi
  if [ '$C' = open ]; then   # once the first instance asks (OUTDIR/open-want): the portal'"'"'s command of the app'"'"'s entry for a PDF, then a text
    ( for i in $(seq 1200); do [ -e '$O'/open-want ] && break; sleep 0.25; done
      for f in test.pdf note.txt; do timeout 120 flatpak run --user --branch='$BR' --file-forwarding --command=ahl '$ID' --uri @@u '$DD'/$f @@ io.github.jimbambuli.ahl.open > '$O'/open-$f.txt 2>&1
        echo "rc $?" >> '$O'/open-$f.txt; done; touch '$O'/open-done ) & fi
  flatpak run --user --die-with-parent --branch='$BR' $([ '$C' = sensors ] && echo --system-no-talk-name=net.hadess.SensorProxy) $([ '$C' = magnet ] && echo --system-no-talk-name=com.nokia.SensorService) $([ '$C' = bt ] && echo --system-no-talk-name=org.bluez) $([ '$C' = phone ] && echo --system-no-talk-name=org.freedesktop.ModemManager1) $([ '$C' = fprint ] && echo --system-no-talk-name=net.reactivated.Fprint) $([ '$C' = nfc ] && echo --nosocket=pcsc) $([ '$C' = gamepad ] && echo --nodevice=input) --filesystem='$O' --command=bash '$ID' '$O'/in.sh '$O' '$HT' '$C'
  if [ '$C' = update ]; then   # the update between two starts (no world runs), then a start without a change
    flatpak update --user -y --noninteractive --commit='"$FP_UPDATE_COMMIT"' '$ID'//'$BR' > '$O'/update.txt 2>&1; echo "update rc $?" >> '$O'/update.txt
    for n in 2 3; do flatpak run --user --die-with-parent --branch='$BR' --filesystem='$O' --command=bash '$ID' '$O'/in.sh '$O' '$HT' update$n; done; fi
  [ '$C' = entries ] && flatpak run --user --die-with-parent --branch='$BR' --filesystem='$O' --command=bash '$ID' '$O'/in.sh '$O' '$HT' entries2   # the next start
  [ '$C' = camdialog ] && { flatpak permissions devices > '$O'/permissions-allowed.txt 2>&1; flatpak run --user --die-with-parent --branch='$BR' --filesystem='$O' --command=bash '$ID' '$O'/in.sh '$O' '$HT' camdialog2; }   # the next start: the desktop kept the yes
  [ '$C' = idleend ] && flatpak run --user --die-with-parent --branch='$BR' --filesystem='$O' --command=bash '$ID' '$O'/in.sh '$O' '$HT' idleend2   # the next start on the same data
  if [ '$C' = session ]; then   # the next session: its portal, the next start on the same data
    /usr/libexec/flatpak-portal >> '$O'/portal.log 2>&1 & for i in $(seq 50); do dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner string:org.freedesktop.portal.Flatpak 2>/dev/null | grep -q "boolean true" && break; sleep 0.1; done
    flatpak run --user --die-with-parent --branch='$BR' --filesystem='$O' --command=bash '$ID' '$O'/in.sh '$O' '$HT' session2; fi
  [ '$C' = keep ] && flatpak run --user --die-with-parent --branch='$BR' --filesystem='$O' --command=bash '$ID' '$O'/in.sh '$O' '$HT' keep2   # the next start on the same data
  [ '$C' = gamepad ] && flatpak run --user --die-with-parent --branch='$BR' --filesystem='$O' --command=bash '$ID' '$O'/in.sh '$O' '$HT' gamepad2   # the next start, with the rights of the manifest
  [ '$C' = sensors ] && flatpak run --user --die-with-parent --branch='$BR' --filesystem='$O' --command=bash '$ID' '$O'/in.sh '$O' '$HT' sensors2   # the next start, with the rights of the manifest
  [ '$C' = bt ] && flatpak run --user --die-with-parent --branch='$BR' --filesystem='$O' --command=bash '$ID' '$O'/in.sh '$O' '$HT' bt2   # the next start, with the rights of the manifest
  [ '$C' = magnet ] && flatpak run --user --die-with-parent --branch='$BR' --filesystem='$O' --command=bash '$ID' '$O'/in.sh '$O' '$HT' magnet2   # the next start, with the rights of the manifest
  [ '$C' = phone ] && flatpak run --user --die-with-parent --branch='$BR' --filesystem='$O' --command=bash '$ID' '$O'/in.sh '$O' '$HT' phone2   # the next start, with the rights of the manifest
  [ '$C' = fprint ] && flatpak run --user --die-with-parent --branch='$BR' --filesystem='$O' --command=bash '$ID' '$O'/in.sh '$O' '$HT' fprint2   # the next start, with the rights of the manifest
  [ '$C' = nfc ] && flatpak run --user --die-with-parent --branch='$BR' --filesystem='$O' --command=bash '$ID' '$O'/in.sh '$O' '$HT' nfc2   # the next start, with the rights of the manifest
  [ '$C' = deskkey ] && { echo "secret another keyring secret" >&6; sleep 0.5; flatpak run --user --die-with-parent --branch='$BR' --filesystem='$O' --command=bash '$ID' '$O'/in.sh '$O' '$HT' deskkey2; }   # the next start, another keyring
  kill $(jobs -p) 2>/dev/null; true' > $O/run.txt 2>&1
echo "flatpak run rc=$? $(( $(date +%s)-t0 )) s" >> $O/run.txt; [ -n "$HS" ] && { kill $HS; wait $HS; } 2>/dev/null; sleep 6   # sub-sandboxes end with their spawn (box.sh, render-server.sh)
[ $C = devall ] && flatpak override --user --reset $ID
# the Flatpak's processes of this branch, and every process naming the case's data dir (portal sub-sandboxes)
L=$(for p in $(pgrep -u $(id -u)); do { grep -qs "name=$ID" /proc/$p/root/.flatpak-info && grep -qs "branch=$BR" /proc/$p/root/.flatpak-info; } \
  || tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null | grep -q "$HT" && echo "$p $(tr '\0' ' ' < /proc/$p/cmdline | cut -c1-120)"; done)
echo "$L" | grep . > $O/left.txt; cp -r $HT/log $O/home-log 2>/dev/null
[ $C = folders ] && ls $RH/Dl $RH/Docs $RH/Mus > $O/desk-files.txt 2>&1   # before the case's home goes
[ $C = open ] && cp $DD/note.txt $O/note-after.txt   # the desktop's file the app edited
findmnt -rn -o TARGET | grep -q "^$RH" || rm -rf $RH
[ -n "$DD" ] && rm -rf $DD
echo "leftover processes $(grep -c . $O/left.txt)" >> $O/run.txt
ok=0; : > $O/summary.txt
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
[ $C = devall ] || chk "the broker serves in the device ART (Flatpak main sandbox)" "grep -q 'broker: serving /' $O/broker.log"
case $C in
  entries)
    PI() { grep -c "^PrepareInstall $1" $O/launcher.log; }
    chk "an installation offers its entry through the session's portal (PrepareInstall, Install of $ID.PACKAGE)" "[ \$(PI Hello) = 1 ] && grep '^Install ' $O/launcher.log | grep -qF \"'$ID.io.github.jimbambuli.ahl.hello.desktop'\""
    chk "an app without a launcher activity: no call of the portal for it" "! grep -q 'ahl.prov' $O/launcher.log"
    chk "the portal hangs on Gamepad's PrepareInstall: not called again until it answers, then systest's waiting offer" "grep -q '^PrepareInstall Gamepad' $O/prepare1.txt && [ \$(sed -n '/^PrepareInstall Gamepad/,\$p' $O/prepare1.txt | grep -c '^PrepareInstall Systest') = 1 ] && grep -q 'desktop portal does not answer (PrepareInstall' $O/broker.log && grep -q 'desktop portal answers again' $O/broker.log"
    chk "the next start offers web's entry (it did not reach the portal), nothing else again" "! grep -q '^PrepareInstall Web' $O/prepare1.txt && [ \$(PI Web) = 1 ] && [ \$(PI Systest) = 1 ] && [ \$(PI Hello) = 1 ] && [ \$(PI Gamepad) = 1 ] && grep -q 'io.github.jimbambuli.ahl.web has no desktop entry: offered' $O/broker2.log"
    chk "the portal's calls come over one connection per start (xdg-desktop-portal 1.22.1 deadlocks on a peer's disconnect during PrepareInstall)" "[ \$(grep -v '^\(Add\|Remove\)Notification ' $O/launcher.log | grep -o 'from :[0-9.]*' | sort -u | wc -l) -le 2 ]";;
  zyg)
    chk "the shell installs hello through PackageManagerService" "grep -q '^Success' $O/install.txt"
    chk "AMS starts its process through AHL's zygote socket, AOSP's zygote in a portal sub-sandbox forks it" "grep -q 'system zygote: io.github.jimbambuli.ahl.hello uid [0-9]* seq [0-9]* forked by AOSP.s zygote' $O/broker.log"
    chk "the activity reaches onResume" "grep -q 'HELLO onResume' $O/hello.txt"
    chk "the app's window has a buffer in SurfaceFlinger" "grep -A1 -E 'Layer \\[[0-9]+\\] .*io.github.jimbambuli.ahl.hello/io.github.jimbambuli.ahl.hello.Main#' $O/sf.txt | grep -qE '^ *visible reason=.*buffer=[0-9]+ frame=[1-9]'";;
  events)
    chk "the health HAL reads UPower through the manifest's right: the battery at 80 %, charging" "grep -q 'broker: health: battery present=true level=80 status=2 ac=true' $O/broker.log"
    chk "the app's sticky BATTERY_CHANGED, then the level UPower changed (15 %)" "grep -q 'registered android.intent.action.BATTERY_CHANGED level 80 status 2 plugged 1 present true low false sticky' $O/app.txt && grep -q 'registered android.intent.action.BATTERY_CHANGED level 15 ' $O/app.txt"
    chk "timedated's new zone through the manifest's right: TIMEZONE_CHANGED, the app's default zone the new one" "grep -q 'registered android.intent.action.TIMEZONE_CHANGED extra Asia/Tokyo default Asia/Tokyo' $O/app.txt";;
  net)
    chk "the shell installs the app through PackageManagerService, ActivityManagerService starts it (AOSP's zygote)" "grep -q '^Success' $O/install.txt && grep -q 'system zygote: io.github.jimbambuli.ahl.systest uid [0-9]* seq [0-9]* forked' $O/broker.log"
    chk "NetworkManager's network is an agent, validated by its result" "grep -q 'broker: net: agent up: [0-9]* ethernet fake-eth0 default' $O/broker.log"
    chk "DnsResolver runs unchanged in ahl_resolv: no stand-in dnsresolver" "grep -q 'hals: started dnsresolver (/system_ext/bin/ahl_resolv ' $O/broker.log && ! grep -q 'stand-in: dnsresolver ' $O/broker.log"
    chk "the app's active network: ethernet, internet, validated" "grep -q 'SYS net active [0-9]* wifi=false ethernet=true internet=true validated=true' $O/app.txt"
    chk "the app resolves names (InetAddress, the network's, DnsResolver)" "grep -q 'SYS net dns example.org -> [1-9][0-9]* addresses' $O/app.txt && grep -q 'SYS net dns via network [1-9][0-9]* addresses' $O/app.txt"
    chk "the app fetches https://example.org/ with 200" "grep -q 'SYS net https https://example.org/ -> 200 ' $O/app.txt"
    # WifiService (step wifi) with FEATURE_WIFI, which the world declares on every desktop; the fake NetworkManager's
    # Wi-Fi device wlan0 (tests/smoke/sysnet.sh; a desktop without one: part wifi)
    chk "WifiService runs unchanged (step wifi): the app's WifiManager is there with FEATURE_WIFI" "grep -q 'system services: step wifi ok' $O/broker.log && grep -q 'SYS wifi manager true feature true' $O/app.txt"
    chk "a multicast lock of the app is held and released (WifiMulticastLockManager)" "grep -q 'SYS wifi multicast lock held true released true' $O/app.txt"
    chk "Wi-Fi on as the fake NetworkManager's radio and device (externally managed Wi-Fi, ahl.HostWifi; state 3, its sticky broadcast)" \
      "grep -q 'SYS wifi state 3 enabled true' $O/app.txt && grep -q 'SYS wifi broadcast state 3 previous 1 enabled true' $O/app.txt"
    chk "without location permission no scan results and no scan; changes refused by the user restrictions (suggestion: 8)" \
      "grep -q 'SYS wifi nolocation results:\$' $O/app.txt && grep -q 'SYS wifi nolocation startScan false' $O/app.txt \
       && grep -q 'SYS wifi restrictions change true config true add true setWifiEnabled false' $O/app.txt && grep -q 'SYS wifi suggestion add 8 state 3' $O/app.txt"
    chk "an app cannot report Wi-Fi state or scan results (IWifiManager's calls of the externally managed Wi-Fi: SecurityException)" \
      "grep -q 'SYS wifi forged state SecurityException scans SecurityException after: state 3' $O/app.txt";;
  keep)
    for w in internal external; do
      chk "$w: the app writes the media file and MediaPlayer opens it" "grep -q 'SYS keep $w wrote ' $O/app.txt && grep -q 'SYS keep $w opened .* duration [1-9][0-9]* ms' $O/app.txt"
      chk "$w: after a restart of the world the app finds the file (not written again) and MediaPlayer opens it" "! grep -q 'SYS keep $w wrote ' $O/app2.txt && grep -q 'SYS keep $w opened .* duration [1-9][0-9]* ms' $O/app2.txt"
    done
    chk "the shared storage is StorageManagerService's emulated volume, mounted at /storage/emulated/0 (both runs)" "grep -q 'SYS keep external storage mounted /storage/emulated/0\$' $O/app.txt && grep -q 'SYS keep external storage mounted /storage/emulated/0\$' $O/app2.txt"
    grep -h 'SYS keep' $O/app.txt $O/app2.txt >> $O/summary.txt;;
  idleend)
    chk "the world was told: hello's CAMERA granted, RUN_ANY_IN_BACKGROUND ignore, a setting, VIBRATE noted, hello used ($(tr '\n' ' ' < $O/state.txt | cut -c1-200))" \
      "grep -q 'CAMERA: granted=true' $O/state.txt && grep -q 'RUN_ANY_IN_BACKGROUND: ignore' $O/state.txt && grep -q '^setting 7\$' $O/state.txt && grep -q 'VIBRATE: .*time=' $O/state.txt && grep -q '^usage [1-9]' $O/state.txt"
    chk "it ended by itself with nothing to do" "grep -q 'broker: nothing to do for [0-9]* s, ends' $O/broker.log"
    chk "... as a device shuts down: AOSP's ShutdownThread wrote the app ops before its low-level shutdown, then sys.powerctl ended the broker" \
      "sed -n '/broker: nothing to do for/,\$p' $O/broker.log | grep -q 'sys.powerctl: the broker ends\|the broker ended' && grep -q 'AppOps *: Writing app ops before shutdown' $O/logcat.txt && grep -q 'ShutdownThread: Performing low-level shutdown' $O/logcat.txt"
    chk "... its sockets for commands gone ($(tr '\n' ' ' < $O/sockets.txt))" "[ -s $O/sockets.txt ] && ! grep -qx 'broker.sock\|shell.sock' $O/sockets.txt"
    chk "the next start has them: the permission, the mode, the setting" "grep -q 'CAMERA: granted=true' $O/state2.txt && grep -q 'RUN_ANY_IN_BACKGROUND: ignore' $O/state2.txt && grep -q '^setting 7\$' $O/state2.txt"
    chk "... and the access of VIBRATE: $(grep VIBRATE $O/state2.txt | head -1)" "grep -q 'VIBRATE: .*time=' $O/state2.txt"
    chk "... and hello's use (UsageStatsService writes it 20 min later, or at its shutdown): $(grep '^usage' $O/state2.txt)" "grep -q '^usage [1-9]' $O/state2.txt";;
  camera)
    HL=$(ls $O/log/vendor.camera.provider-ext.log $O/home-log/vendor.camera.provider-ext.log 2>/dev/null | head -1)
    chk "cameraserver's cameras are those of AOSP's external camera HAL, started through the camera helper (the Flatpak's, built against its runtime)" "grep -q 'hals: started vendor.camera.provider-ext ' $O/broker.log && grep -aq 'ahl_camera: camera 0: AHL-raw' ${HL:-/dev/null}"
    chk "the app lists the camera (back and front) and reads its characteristics without a call of the camera portal" "grep -q 'CAM id 0 facing 1 sizes \[640x480\]' $O/app-list.txt && grep -q 'CAM id 1 facing 0 sizes \[640x480\]' $O/app-list.txt && [ ! -s $O/camportal-list.log ]"
    chk "the world started without a camera of the desktop: a device without one: no features camera and camera.front, camera.any and camera.external stay, no camera listed" "grep -q 'CAM feature camera false' $O/app-ph-list.txt && grep -q 'CAM feature camera.front false' $O/app-ph-list.txt && grep -q 'CAM feature camera.any true' $O/app-ph-list.txt && grep -q 'CAM feature camera.external true' $O/app-ph-list.txt && ! grep -q 'CAM id ' $O/app-ph-list.txt"
    chk "the test camera comes (hotplug): cameras 0 and 1 of its size" "grep -aq 'ahl_camera: camera 0: AHL-raw' ${HL:-/dev/null} && [ \$(grep -c 'CAM id ' $O/app-list.txt) = 2 ]"
    chk "its first stream asks the portal (AccessCamera); refused: the stream does not start (the session is not configured), no PipeWire connection of the portal" "grep -q 'CAM opened 0' $O/app-refused.txt && grep -q 'CAM FAIL configure' $O/app-refused.txt && ! grep -q 'CAM preview results' $O/app-refused.txt && [ \"\$(cat $O/camportal-refused.log)\" = 'AccessCamera not allowed' ] && grep -aq 'the camera portal: access refused' ${HL:-/dev/null}"
    case "${LC_ALL:-${LC_MESSAGES:-$LANG}}" in de*) NT='Kamera nicht erlaubt';; ""|C|C.*|POSIX|en*) NT='Camera not allowed';; *) NT=;; esac
    chk "... the user is told once by a desktop notification (Notification portal) in the desktop's language${NT:+ ($NT)}" "[ \$(grep -c '^camera-refused ' $O/notifications-refused.log 2>/dev/null) = 1 ] && grep -q '^camera-refused ${NT:-.}' $O/notifications-refused.log && grep -aq 'the refusal told on the desktop' ${HL:-/dev/null}"
    chk "its second stream is refused as well (the kept no): not told again" "grep -q 'CAM FAIL configure' $O/app-refused2.txt && [ \"\$(sed -n 2p $O/camportal.log)\" = 'AccessCamera not allowed' ] && [ \$(grep -c '^camera-refused ' $O/notifications-refused2.log) = 1 ]"
    chk "its next stream asks again; allowed: it runs on the portal's PipeWire connection (OpenPipeWireRemote), preview and JPEG have the test picture" "grep -qE 'CAM preview results [0-9]+ .* pattern ok' $O/app-allowed.txt && grep -qE 'CAM jpeg [0-9]+ bytes image 640x480 .* pattern ok' $O/app-allowed.txt && [ \"\$(sed -n 3,4p $O/camportal.log | tr '\\n' ' ')\" = 'AccessCamera allowed OpenPipeWireRemote allowed ' ] && [ \$(grep -c '^camera-refused ' $O/notifications.log) = 1 ]"
    chk "... a recorder's clip of the camera" "grep -qE 'CAM recorded [0-9]+ ms frames [1-9][0-9]* .* bytes [1-9][0-9]*' $O/app-allowed.txt && ! grep -q 'CAM FAIL' $O/app-allowed.txt"
    chk "the portal is asked no more after its yes (four calls in all: refused twice, allowed, the connection)" "[ \$(grep -c . $O/camportal.log) = 4 ]"
    . $S/campid.sh; campid_checks $O;;
  camdialog)
    D=$O/camdialog.log; HL=$(ls $O/log/vendor.camera.provider-ext.log $O/home-log/vendor.camera.provider-ext.log 2>/dev/null | head -1)
    chk "the desktop's portal runs with its backend ($COMP: $([ $COMP = kwin ] && echo KDE || echo GTK)), the app lists the camera without a dialog" "grep -q 'CAM id 0 facing 1 sizes \[640x480\]' $O/app-list.txt && ! grep -q '^dialog' $O/camdialog-list.log"
    chk "the first stream asks: the desktop's dialog, answered by its button to deny; the stream does not start" "grep -qE '^dialog 1 of .*: presses ' $D && grep -q 'CAM FAIL configure' $O/app-denied.txt && ! grep -q 'CAM preview results' $O/app-denied.txt && grep -aq 'the camera portal: access refused' ${HL:-/dev/null}"
    chk "the desktop keeps the no: the next stream is refused without a dialog" "grep -q 'CAM FAIL configure' $O/app-again.txt && [ \$(grep -c '^dialog' $O/camdialog-again.log) = 1 ] && grep -q \"$ID.*no\" $O/permissions-denied.txt"
    chk "after the user's reset the next stream asks again: allowed by the dialog's button, preview and JPEG have the test picture" "grep -qE '^dialog 2 of .*: presses ' $D && grep -qE 'CAM preview results [0-9]+ .* pattern ok' $O/app-allowed.txt && grep -qE 'CAM jpeg [0-9]+ bytes image 640x480 .* pattern ok' $O/app-allowed.txt"
    chk "no further dialog: the next stream, and the first one of the Flatpak's next start (the desktop kept the yes)" "grep -qE 'CAM preview results [0-9]+ .* pattern ok' $O/app-on.txt && grep -qE 'CAM preview results [0-9]+ .* pattern ok' $O/app-next.txt && [ \$(grep -c '^dialog' $D) = 2 ] && grep -q \"$ID.*yes\" $O/permissions-allowed.txt"
    chk "another app asks for a photo (ACTION_IMAGE_CAPTURE): AOSP's Camera2 answers with the test picture, small and into the app's file, without a further dialog" "grep -qE 'CAM photo small result -1 .* pattern ok' $O/app-photo.txt && grep -qE 'CAM photo file result -1 .* pattern ok' $O/app-photo.txt"
    grep '^dialog' $D | cut -c1-400 | sed 's/^/info   /' >> $O/summary.txt;;
  audio)
    U=$(grep -o 'system zygote: io.github.jimbambuli.ahl.systest uid [0-9]*' $O/broker.log | head -1 | awk '{print $NF}')
    chk "audioserver starts as a native service of the list (uid audioserver)" "grep -q 'hals: started audioserver (/system/bin/audioserver) as uid 1041' $O/broker.log"
    chk "AudioService runs as the list's step audio, no stand-in audio" "grep -q 'system services: step audio ok' $O/broker.log && ! grep -q 'stand-in: audio ' $O/broker.log"
    chk "audioserver reaches the audio HAL on the private PipeWire (its modules)" "grep -q 'hals: started vendor.audio-hal-aidl' $O/broker.log && grep -q 'IModule/default added by uid 1041' $O/broker.log"
    chk "the audio HAL's pid is one the broker sees (its portal sub-sandbox with --expose-pids): its uid by its start (getUidForPid)" "grep -qE 'IModule/default added by uid 1041 pid [1-9][0-9]* \(getUidForPid 1041\)' $O/broker.log"
    chk "SchedulingPolicyService runs (the list's step schedulingpolicy)" "grep -q 'system services: step schedulingpolicy ok' $O/broker.log"
    chk "with a Realtime portal that never answers, AudioService's step is done within 30 s" "grep -q '^owned' $O/portalhung.log && grep -qE 'system services: step audio ok [0-9]{1,4} ms|system services: step audio ok [12][0-9]{4} ms' $O/broker.log"
    chk "the audio HAL has one client of its own at the sound server (the graph's clock), each app another" "[ \"\$(python3 -I -c 'import json,sys; p=[o[\"info\"][\"props\"] for o in json.load(open(sys.argv[1])) if o.get(\"type\") == \"PipeWire:Interface:Client\"]; h=[c for c in p if c.get(\"application.process.binary\") == \"ahl_audio_pipewire\"]; print(sum(1 for c in h if not c.get(\"android.uid\")), sum(1 for c in h if c.get(\"android.uid\")))' $O/pwdump.json)\" = '1 1' ]"
    chk "the app's uid gets a bus of the HAL (AOSP's dynamic audio policy, ahl.AppAudio)" "[ -n '$U' ] && grep -q 'app audio: uid $U on bus[0-9]*' $O/broker.log && grep -aq 'AHAL_StreamDesktop: open: output of app $U:io.github.jimbambuli.ahl.systest' $O/logcat.txt"
    chk "the app's AudioTrack plays (1.5 s written, its head moved)" "grep -qE 'SYS audio track wrote 72000 head [1-9]' $O/app.txt"
    chk "while it plays, the app's own PipeWire node android.app.UID" "[ -n '$U' ] && grep -q '\"node.name\": \"android.app.$U\"' $O/pwdump.json"
    chk "... of a client of its own named as the app on the desktop (its name, its package, its entry's icon), still the Flatpak's (portal app id)" "python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); q=\"io.github.jimbambuli.ahl.systest\"; p=[o[\"info\"][\"props\"] for o in d if o.get(\"type\")==\"PipeWire:Interface:Node\" and o[\"info\"][\"props\"].get(\"node.name\")==\"android.app.$U\"][0]; c=[o[\"info\"][\"props\"] for o in d if o.get(\"id\")==p[\"client.id\"]][0]; sys.exit(not (all(x.get(\"application.id\")==q and x.get(\"application.icon_name\")==\"$ID.\"+q for x in (p, c)) and c.get(\"application.name\")==\"Systest\" and str(c.get(\"android.uid\"))==\"$U\" and c.get(\"pipewire.access.portal.app_id\")==\"$ID\"))' $O/pwdump.json"
    chk "... played to the test's null sink, no device of the machine in the graph" "grep -q '\"node.name\": \"out\"' $O/pwdump.json && ! grep -q '\"node.name\": \"alsa_' $O/pwdump.json"
    chk "an alarm with the default sound (RingtoneManager) plays to its end" "grep -q 'AUD case alarm none .* ok ' $O/logcat.txt"
    chk "canonical paths of the partitions' files are below their mount points in an app's sub-sandbox" "[ \$(sed -n 's/.*CONTRACT canonical //p' $O/logcat.txt | head -1 | tr ' ' '\n' | head -7 | awk -F= '\$1 == \$2' | wc -l) = 7 ]"
    chk "StorageStatsManager counts an app's files (natively the part contract)" "grep -q 'CONTRACT sizes app 16 data 15 cache 10 external cache 8\$' $O/logcat.txt";;
  pulse)
    chk "the Flatpak has the sound server's socket by its right pulseaudio" "grep -q '^socket yes' $O/pulse-in.txt"
    chk "the app's AudioTrack plays (1.5 s written, its head moved)" "grep -qE 'SYS audio track wrote 72000 head [1-9]' $O/app.txt"
    python3 -I - $O > $O/pulse-app.txt 2>&1 <<'PY'
import json, sys
l = lambda k: json.load(open(sys.argv[1] + '/pulse-' + k + '.json')); q = 'io.github.jimbambuli.ahl.systest'; s = {i['index']: i['name'] for i in l('sinks')}
p = [i for i in l('sink-inputs') if i['properties'].get('android.package') == q]; c = {str(i['index']): i['properties'] for i in l('clients')}
for i in p: print('input', s.get(i['sink']), '|'.join(str(c.get(str(i['client']), {}).get(k)) for k in ('application.name', 'application.id', 'android.package')))
print('sinks', *sorted(s.values()))
PY
    chk "... as one sink input at the default sink, of a client named as the app ($(head -1 $O/pulse-app.txt)); no device of the machine" "[ \$(grep -c '^input ' $O/pulse-app.txt) = 1 ] && grep -qE '^input out [^|]+\|io.github.jimbambuli.ahl.systest\|io.github.jimbambuli.ahl.systest\$' $O/pulse-app.txt && grep -qx 'sinks out' $O/pulse-app.txt"
    chk "an alarm with the default sound (RingtoneManager) plays to its end" "grep -q 'AUD case alarm none .* ok ' $O/logcat.txt"
    sed 's/^/info   /' $O/pulse-in.txt >> $O/summary.txt;;
  mpris)   # the app's media session as a player of the desktop: its name under the Flatpak's own (org.mpris.MediaPlayer2.APPID.*,
           # which a Flatpak may own without a further right), its state, the desktop's PlayPause and Stop
    N=org.mpris.MediaPlayer2.$ID.io.github.jimbambuli.ahl.systest
    chk "the app with an active media session is a player of the desktop ($N)" "grep -q \"'$N'\" $O/names.txt"
    chk "... the session's state and metadata" "grep -q \"'PlaybackStatus': <'Paused'>\" $O/player.txt && grep -q \"'xesam:title': <'Title ä'>\" $O/player.txt"
    chk "... the desktop's PlayPause plays, its Stop ends the session and the player" "grep -q 'SYS mediasession onPlay' $O/app.txt && grep -q 'SYS mediasession released' $O/app.txt && ! grep -q \"'$N'\" $O/names-after.txt";;
  media)   # MediaCodec's first H.264 encoder and decoder are the GPU's (the Codec2 HAL's VA-API helper with the runtime's FFmpeg
           # and libva, its socket at fd 9 into the HAL's portal sub-sandbox): 10 flat pictures through both, luma as written
    chk "MediaCodec's first H.264 encoder and decoder are c2.ahl.avc.encoder and c2.ahl.avc.decoder" "grep -q 'SYS codec avc encoder c2.ahl.avc.encoder decoder c2.ahl.avc.decoder' $O/app.txt"
    chk "... 10 pictures from buffers through both, their luma as written" "grep 'SYS codec packets' $O/app.txt | awk '{ for (k = 1; k <= NF; k++) { if (\$k == \"frames\") f = \$(k + 1); if (\$k == \"luma\") l = k }; if (f != 10) exit 1; for (i = 0; i < 10; i++) { v = \$(l + 1 + i); if (v < 16 * (i + 1) - 4 || v > 16 * (i + 1) + 4) exit 1 } }'"
    chk "... the encoder's bit rate raised while it runs, 200 to 1000 kbit/s (within 40 %)" "awk '/SYS codec rates/ { n = 1; for (i = 1; i <= NF; i++) if (\$i == \"rates\") { a = \$(i + 1); b = \$(i + 2) } } END { exit !(n && a > 120 && a < 280 && b > 600 && b < 1400) }' $O/app.txt"
    chk "MediaDrm: AOSP's ClearKey plugin, started for the app, opens a session" "grep -qE 'SYS clearkey supported true session [1-9][0-9]*$' $O/app.txt"
    chk "a P010 picture (BT.2020 HLG) on the screen, read back by the app: its darker and its lighter half, grey; SurfaceFlinger goes on" "grep -oE 'SYS tenbit copy 0 left ff[0-9a-f]{6} right ff[0-9a-f]{6}' $O/app.txt | python3 -I -c 'import sys; w = sys.stdin.read().split(); l, r = (list(bytes.fromhex(w[i][2:])) for i in (5, 7)); sys.exit(not (max(l) - min(l) < 12 and max(r) - min(r) < 12 and l[1] + 40 < r[1]))' && ! grep -q 'hals: surfaceflinger exited' $O/broker.log";;
  web)
    chk "the provider is the WebView of /product" "grep -qx 'package:/product/app/webview/webview.apk=com.android.webview' $O/provider.txt"
    chk "the shell installs the app through PackageManagerService" "grep -q '^Success' $O/install.txt"
    chk "the app's WebView uses the provider" "grep -q 'WEB new WebView .* provider com.android.webview' $O/web.txt"
    chk "the local page loads (onPageFinished, its title)" "grep -q 'WEB page_finished file:///android_asset/test.html title=WebView test page' $O/web.txt"
    chk "the page is drawn (its background colour)" "grep -q 'WEB pixels .* background #e0f2f1' $O/web.txt"
    chk "the renderer is an isolated process of the app, forked by its zygote for the WebView zygote" "grep -q 'system zygote: com.android.webview:sandboxed_process[0-9]*:[^ ]* isolated uid 99[0-9]* of io.github' $O/broker.log"
    chk "the WebView zygote's socket is a filesystem socket of the world (/dev/socket/zygote_child), no abstract one" "grep -qE '^[0-9a-f-]{36}\$' $O/zygote-child.txt && [ ! -s $O/abstract.txt ]"
    chk "the provider's service that fetches the list of field trials does not start" "! grep -q 'system zygote: com.android.webview:webview_service' $O/broker.log";;
  update)   # starts 1 (before the update), 2 (after it), 3 (no change): their properties, the package's dump, the cache's dirs
    P=io.github.jimbambuli.ahl.settings
    pr() { sed -n "s/^$1=//p" $O/props$2.txt; }   # PROPERTY [START: 2, 3]
    sig() { grep -m1 -o ', signatures:\[[^]]*\]' $O/pkg$1.txt; }   # the package's certificates (not the hash of the object before them)
    lut() { grep -m1 -o 'lastUpdateTime=.*' $O/pkg$1.txt; }
    changed() { [ -n "$($1)" ] && [ "$($1)" != "$($1 2)" ] && [ "$($1 2)" = "$($1 3)" ]; }   # FUNCTION: other after the update, the same at the next start
    fp() { pr ro.build.fingerprint $1; }; pfp() { pr ro.product.build.fingerprint $1; }
    chk "the Flatpak is updated to the other build (FP_UPDATE_COMMIT) between the starts" "grep -qx 'update rc 0' $O/update.txt"
    chk "the world's build number derives from its content (not the device build's eng.USER)" "[ -n \"\$(pr ro.build.version.incremental)\" ] && ! pr ro.build.version.incremental | grep -q '^eng[.]'"
    chk "other fingerprints after the update (ro.build.fingerprint, ro.product.build.fingerprint), the same at the next start" "changed fp && changed pfp"
    chk "the PackageManager takes its upgrade path after the update (Upgrading from), not at the next start" "grep -aq 'PackageManager: Upgrading from ' $O/logcat2.txt && ! grep -aq 'PackageManager: Upgrading from ' $O/logcat3.txt"
    chk "... its package cache under the new fingerprint (the packages parsed anew)" "[ -s $O/cache.txt ] && ! cmp -s $O/cache.txt $O/cache2.txt && cmp -s $O/cache2.txt $O/cache3.txt"
    chk "the starter app's new certificate: a system app's signature changed, its data retained (ReconcilePackageUtils)" "grep -aq 'System package $P signature changed; retaining data' $O/logcat2.txt && changed sig"
    chk "... the file of its data is kept after the update and at the next start" "grep -qx kept $O/marker2.txt && grep -qx kept $O/marker3.txt"
    # the data an app and a shared user id's two packages wrote before the update: in their sandbox' root after it (real
    # directories there, the broker's ce a link; a shared user id's in the uid's), their markers as they wrote them
    chk "an app's, a shared user id's and AHL Settings' data written before the update: theirs after it and at the next start, in their sandbox' root: $(cat $O/moved2.txt | tr '\n' ';')" \
      "[ \$(cat $O/moved2.txt $O/moved3.txt | grep -cE '^(iso[a-z0-9]+) link (io\.github\.jimbambuli\.ahl\.isoapp|uid-[0-9]+)/root/data/io\.github\.jimbambuli\.ahl\.\1 marker-io\.github\.jimbambuli\.ahl\.\1\$') = 6 ] && [ \$(cat $O/moved2.txt $O/moved3.txt | grep -c '^settings link sys/root/data/io.github.jimbambuli.ahl.settings kept\$') = 2 ]"
    # SystemServer's boot dexopt (UpdatePackagesIfNeeded) as on a device after an OTA: at the first start (first-boot: the starter
    # app compiled into the global dalvik-cache) and after the update (boot-after-ota: every app checked again, the starter app's
    # new APK too; its code stays valid where its dex files are the same, as between the two builds here, which differ in their
    # key only), without a failure; none at the next start
    bd() { grep -ac "Starting boot dexopt for reason $1" $O/logcat$2.txt; }
    nofail() { ! grep -aqE 'ArtService: (Unexpected package-level exception|Failed to dexopt|Dexopt result: .*status=FAILED)' $O/logcat$1.txt; }
    chk "the boot dexopt at the first start (first-boot, the starter app compiled) and after the update (boot-after-ota, its new APK checked), without a failure; none at the next start" "[ \$(bd first-boot) = 1 ] && [ \$(bd boot-after-ota 2) = 1 ] && [ \$(grep -ac 'Starting boot dexopt' $O/logcat3.txt) = 0 ] && nofail && nofail 2 && grep -aq 'Dexopt result: \[packageName = $P\].*status=PERFORMED' $O/logcat.txt && grep -aqE 'Dexopt result: \[packageName = $P\].*status=(PERFORMED|SKIPPED)' $O/logcat2.txt"
    # AOSP's "Finishing system update…" (PreBootBroadcaster, channel UPDATES): the first start (a new world: AOSP's first boot,
    # the user's lastLoggedInFingerprint not yet set) and after the update, not at the next start without a change (each
    # world ran until the user's state was written: devcase-in.sh)
    pb() { grep -aq 'PreBootBroadcaster.*Notification(channel=UPDATES' $O/logcat$1.txt; }
    chk "each start ran until the user's state was written (its fingerprint in users/0.xml)" "grep -q 'written [1-9]' $O/user.txt && grep -q 'written [1-9]' $O/user2.txt && grep -q 'written [1-9]' $O/user3.txt"
    chk "the system update's notification at the first start and after the update (PRE_BOOT_COMPLETED), none at the next start" "pb && pb 2 && ! pb 3"
    chk "its lastUpdateTime stays its first scan's, as AOSP's for a system app (InstallPackageHelper: the boot scan's time, no SCAN_UPDATE_TIME)" "[ -n \"\$(lut)\" ] && [ \"\$(lut)\" = \"\$(lut 2)\" ] && [ \"\$(lut 2)\" = \"\$(lut 3)\" ]"
    for n in '' 2 3; do echo "start ${n:-1}: $(fp $n) $(lut $n) $(sig $n)"; done >> $O/summary.txt;;
  zygend)
    chk "hello installed and started (AOSP's zygote in its portal sub-sandbox)" "grep -q '^Success' $O/install.txt && grep -q '^Status: ok' $O/start.txt"
    chk "hello stopped: its zygote and portal sub-sandbox end after the grace period" "grep -q 'AOSP.s zygote of uid [0-9]* ended: no process of its app left' $O/broker.log && [ \$(cat $O/zc2.txt) = \$(( \$(cat $O/zc1.txt) - 1 )) ]"
    chk "... the next start: a new zygote forks hello" "grep -q '^Status: ok' $O/start2.txt && [ \$(grep -c 'system zygote: AOSP.s zygote of io.github.jimbambuli.ahl.hello uid' $O/broker.log) -ge 2 ]"   # (a third: the overlay's start below)
    chk "the WebView app: its renderer forked by its zygote; stopped, its zygote ends as well" "grep -q 'isolated uid 99[0-9]* of io.github.jimbambuli.ahl.web' $O/broker.log && [ \$(grep -c 'ended: no process of its app left' $O/broker.log) -ge 2 ]"
    chk "an overlay of hello installed: idmap2d (its portal sub-sandbox) made its idmap, it never failed" "grep -q '^\[.\] io.github.jimbambuli.ahl.hello.overlay' $O/overlays.txt && ! grep -q 'Executable: /system/bin/idmap2d' $O/logcat.txt && ! grep -q 'idmap2d.*will not write' $O/logcat.txt"
    chk "the overlay enabled: hello's resource is the overlay's at its next start, its own before" "grep -q '^\[x\] io.github.jimbambuli.ahl.hello.overlay' $O/overlays.txt && grep -qx 'HELLO resource overlaid=hello overlaid' $O/overlaid.txt && grep -qx 'HELLO resource overlaid=hello' $O/overlaid.txt"
    chk "no provider of the world reported as crashing (ContentProviderHelper: its process' uid the recorded one)" "! grep -q 'is crashing' $O/logcat.txt";;
  download)
    chk "DownloadProvider: the app's download successful (status 8), ACTION_DOWNLOAD_COMPLETE, the server's content read through the provider" "grep -q 'SYS download status 8 reason 0 bytes [1-9][0-9]* uri [^ ]*/Download/ahl-download.txt broadcast true' $O/app.txt && grep -q 'SYS download complete id ' $O/app.txt && grep -q \"SYS download content \$(cat $O/www/file.txt)\$\" $O/app.txt"
    chk "... the file in the world's shared storage, Download/; fetched from the local server" "[ \"\$(cat $O/dl-file.txt)\" = \"\$(cat $O/www/file.txt)\" ] && grep -q 'GET /file.txt HTTP/1.1\" 200' $O/http.log"
    chk "no provider of the world reported as crashing" "! grep -q 'is crashing' $O/logcat.txt";;
  folders)
    awk '/^\++ .*flatpak-spawn .*--sandbox/ && /box\.sh appzygote-in sys/ { n = gsub(/--sandbox-expose-path|--forward-fd/, ""); print n + 3 }' $O/home-log/*.log > $O/fds.txt 2>/dev/null
    chk "the case's folders (user-dirs.dirs) are the world's Download, Documents, Pictures, Music and Movies" "[ \"\$(cat $O/links.txt)\" = \"$RH/Dl
$RH/Docs
$RH/Pic
$RH/Mus
$RH/Vid\" ] && grep -q \"device-world: folders: Movies is the desktop's\" $O/broker.log && grep -q \"device-world: folders: Documents is the desktop's\" $O/broker.log"
    chk "an app's download (DownloadManager) is in the desktop's Download, owned by the desktop's user" "grep -q 'SYS download status 8 reason 0 bytes [1-9][0-9]* uri [^ ]*/Download/ahl-download.txt' $O/app.txt && [ \"\$(cat $O/dl-file.txt)\" = \"\$(cat $O/www/file.txt)\" ] && [ \"\$(cat $O/dl-owner.txt)\" = $(id -u) ]"
    chk "... DownloadProvider's descriptor of it stays read only in the app (RoFd)" "grep -q 'SYS RO download result PASS' $O/app.txt"
    chk "the desktop's pictures from before the start and from while the world runs: an app with READ_MEDIA_IMAGES sees and reads them" "grep -q 'FILES seek desk-before.png visible 1 in Documents/ type 1 read ok [1-9]' $O/app.txt && grep -q 'FILES seek desk-live.png visible 1 in Documents/ type 1 read ok [1-9]' $O/app.txt"
    chk "... an app without it sees neither the picture nor the other app's download" "grep -q 'FILES seek desk-before.png visible 0' $O/app.txt && grep -q 'FILES seek ahl-download.txt visible 0' $O/app.txt"
    chk "the desktop's song (Music): an app with READ_MEDIA_AUDIO reads it, one without sees none" "grep -q 'FILES seek desk-song.wav visible 1 in Music/ type 2 read ok [1-9]' $O/app.txt && grep -q 'FILES seek desk-song.wav visible 0' $O/app.txt"
    chk "the system's packages' portal calls with all five folders: at most 16 descriptors ($(sort -n $O/fds.txt | tail -1)), none failed" "[ -s $O/fds.txt ] && [ \$(sort -n $O/fds.txt | tail -1) -le 16 ] && ! grep -rq 'Portal call failed' $O/broker.log $O/home-log"
    chk "a script an app runs: its redirections into the storage, descriptor 3 its own; the shell ends as on a device" "grep -q 'FILES ex sh /storage/emulated/0/Download/ahl-script.txt rc 0 out one two three$' $O/app.txt"
    chk "the desktop's files are where they were" "grep -qx desk-before.png $O/desk-files.txt && grep -qx ahl-download.txt $O/desk-files.txt && grep -qx desk-song.wav $O/desk-files.txt"
    chk "MediaProvider's FUSE daemon in the portal sub-sandbox on the volume's session (a socket, vold stand-in), its lower file system seen" "grep -aq 'FuseDaemon: FUSE session over a socket' $O/logcat.txt && grep -aq 'FuseDaemon: Starting fuse' $O/logcat.txt && ! grep -aqE 'failed to stat source|source is not a directory|Failed to mount volume' $O/logcat.txt"
    chk "... the broker's FUSE client on it (INIT answered); an app with READ_MEDIA_IMAGES lists the desktop's Documents by path through ahl.storage and opens its picture read only" "grep -q 'FUSE session, MediaProvider.s daemon' $O/broker.log && grep -q 'FILES st list /storage/emulated/0/Documents ok \\[.*desk-before.png' $O/app.txt && grep -q 'FILES st open /storage/emulated/0/Documents/desk-before.png ok size [1-9][0-9]* sha [0-9a-f]* readonly true' $O/app.txt"
    chk "no provider of the world reported as crashing" "! grep -q 'is crashing' $O/logcat.txt"
    chk "MANAGE_EXTERNAL_STORAGE: Android and its data, media and obb not moved, replaced or removed (EBUSY, as a mount); another directory there moves and goes" "[ \$(grep -cE 'FILES st (rename|rmdir) .* err 16\$' $O/app.txt) = 6 ] && grep -q 'FILES pa rename /storage/emulated/0/Android ok false' $O/app.txt && grep -q 'FILES st rename /storage/emulated/0/Android/other ok' $O/app.txt && [ \$(grep -cE 'FILES st rmdir .*/Download/(other|new) ok' $O/app.txt) = 2 ]"
    chk "an app that installs packages (its app op) writes another app's Android/obb, which has the file; without it neither, and never the other's Android/data" \
      "grep -qE 'FILES pa write [^ ]*/obb/[^ ]*/allow.obb ok' $O/app.txt && grep -qE 'FILES pa list [^ ]*/obb/io.github.jimbambuli.ahl.files ok .allow.obb.$' $O/app.txt && grep -qE 'FILES pa write [^ ]*/obb/[^ ]*/deny.obb refused' $O/app.txt && [ \$(grep -cE 'FILES pa write [^ ]*/data/[^ ]* refused' $O/app.txt) = 2 ]";;
  starter)
    chk "the PackageManagerService comes up with the starter app (one uninstaller: AOSP's PackageInstaller)" "grep -q 'system services: step pms ok' $O/broker.log"
    chk "every step of the system services ok" "grep -q 'system services: step' $O/broker.log && ! grep -q 'system services: step .* FAILED' $O/broker.log"
    chk "the starter app holds the role HOME" "grep -aq 'role holder, package: io.github.jimbambuli.ahl.settings, role: android.app.role.HOME' $O/logcat.txt"
    chk "no device lock: neither its service nor its controller app (no FEATURE_DEVICE_LOCK)" "! grep -qE 'step devicelock|: com.android.devicelockcontroller uid' $O/broker.log"
    chk "the widget picker of the starter's «Add widget»: Settings' AppWidgetPickActivity is shown, the starter and Settings do not crash: AppWidgetService runs (FEATURE_APP_WIDGETS)" "grep -q '^Status: ok' $O/widgets.txt && grep -q 'com.android.settings/.AppWidgetPickActivity' $O/widgets-act.txt && ! grep -qs 'FATAL EXCEPTION' $O/log/io.github.jimbambuli.ahl.settings.log $O/log/com.android.settings.log"
    V=$(sed -n 's/^tree //p' $O/versions.txt)
    chk "AHL's version from one source: the tree's ($V) is ahl --version's, the metainfo's and AHL Settings' (that up to its build's +COMMIT)" "echo '$V' | grep -qE '^[0-9]+\\.[0-9]+\\.[0-9]+(-(beta|rc)\\.[0-9]+)?(-dev\\+[0-9a-z]+)?\$' && grep -qF 'ahl ahl $V (' $O/versions.txt && grep -qxF 'metainfo $V' $O/versions.txt && [ \"\$(sed -n 's/^settings //p' $O/versions.txt | cut -d+ -f1)\" = '${V%%+*}' ]";;
  win)
    T1=$(grep -oE 'hwc3-wayland: task [0-9]+: app io.github.jimbambuli.ahl.hello ' $O/logcat.txt | head -1 | awk '{print $3}' | tr -d :)
    chk "composer3 with the Wayland bridge is the display: connected to the test session's $COMP" "grep -q 'hwc3-wayland: connected' $O/logcat.txt"
    chk "the shell installs hello, ActivityManagerService starts it and waits for its window (am start -W: Status ok)" "grep -q '^Success' $O/install.txt && grep -q '^Status: ok' $O/start.txt"
    chk "hello's task is an xdg_toplevel of the desktop named as the app (app id = the package)" "[ -n '$T1' ] && grep -q 'hwc3-wayland: task $T1: xdg_toplevel \"Hello\" app id io.github.jimbambuli.ahl.hello ' $O/logcat.txt"
    chk "... and shown" "grep -qE 'hwc3-wayland: -> broker: shown $T1( |\$)' $O/logcat.txt"
    chk "gamepad's window bar is the default, the desktop's (system): KWin decorates it (server side), Mutter has no xdg-decoration (client side)" "grep -qE 'desktop tasks: task [0-9]+ \\(io.github.jimbambuli.ahl.gamepad\\) window bar system: decoration server' $O/broker.log && { [ $COMP = mutter ] || grep -qE 'hwc3-wayland: task [0-9]+: decoration server side \\(the compositor.s\\) \\(asked for server side\\)' $O/logcat.txt; }"
    chk "... hello's window bar (the user's choice: back) is the world's: the window decorates itself (KWin grants client side, Mutter has no xdg-decoration), with the bridge's shadow and resize band" "grep -q 'desktop tasks: task $T1 (io.github.jimbambuli.ahl.hello) window bar back: decoration client' $O/broker.log && grep -q 'desktop tasks: decoration $T1 client' $O/broker.log && grep -q 'hwc3-wayland: task $T1: decorates itself' $O/logcat.txt"
    chk "the pointer from the desktop onto hello's text field: the desktop's default arrow at the enter, then Android's text icon (cursor-shape-v1)" "grep -q 'hwc3-wayland: pointer default on task $T1' $O/logcat.txt && sed -n '/hwc3-wayland: pointer default on task $T1/,\$p' $O/logcat.txt | grep -q 'hwc3-wayland: pointer text on task $T1'"
    chk "... the world's caption with Back over it (ahl.WindowBar, an overlay of the task), hello's insets: captionBar at the top" "grep -qE 'window bar: task $T1 \\(bar back, decoration client\\): caption [0-9]+ px with Back' $O/broker.log && grep -q 'HELLO insets captionBar Insets{left=0, top=[1-9][0-9]*, right=0, bottom=0}' $O/logcat.txt"
    chk "... the app's icon at its start, Back right of it" "grep -qE \"window bar: task $T1: caption: the app's icon [0-9]+ px at [0-9]+, Back [0-9]+ px at [0-9]+\" $O/broker.log"
    chk "... in the desktop's style from the Settings portal, which the Flatpak reaches without a right of its manifest (org.freedesktop.portal.*): $COMP's look" "grep -q '^ReadAll ' $O/settings-portal.log && grep -qE 'desktop look \\(read\\): (kde|gnome) light' $O/broker.log && grep -qE 'window bar: task $T1 \\(bar back, decoration client\\): caption [0-9]+ px with Back in the desktop.s style (kde|gnome)' $O/broker.log"
    FF=$(sed -n 's/.*desktop look: font .* is .* \(\/run\/host\/[^ ]*\) (index [0-9]*)$/\1/p' $O/broker.log | head -1)
    chk "... its title in the desktop's font: the runtime's fontconfig matches the family among the host's fonts Flatpak gives the sandbox read only (/run/host), the broker, which draws the bars, has that file mapped ($FF)" "[ -n '$FF' ] && grep -qxF '$FF' $O/broker-fonts.txt && grep -qE 'desktop look \\(read\\): (kde|gnome) light, .* \\(/run/host/' $O/broker.log"
    T2=$(grep -oE 'hwc3-wayland: task [0-9]+: app io.github.jimbambuli.ahl.gamepad ' $O/logcat.txt | head -1 | awk '{print $3}' | tr -d :)
    chk "$COMP's screenshot shows hello's pixels (#2a7f62)" "awk '\$1 == \"area\" && \$4 >= 64 && \$5 >= 64 {f = 1} END {exit !f}' $O/areas.txt"
    read -r X1 W1 < <(grep -oE "hwc3-wayland: task $T1 at [0-9]+,[0-9]+ [0-9]+x[0-9]+" $O/logcat.txt | tail -1 | awk '{split($5, p, ","); split($6, s, "x"); print p[1], s[1]}')
    chk "a second app (gamepad) is a second toplevel; its task, resized to 600x700 at 0,0, lies over hello's on the display (at $X1, $W1 wide)" "[ -n '$T2' ] && grep -q 'hwc3-wayland: task $T2 at 0,0 600x700' $O/logcat.txt && [ '${X1:-999}' -lt 600 ]"
    # hello's window is the desktop's top one: its pixels span its width; pixels of hello in gamepad's window would reach beyond
    chk "... each window shows the layers of its task only: hello's pixels span hello's window ($W1 wide) and no more" "awk -v w='$W1' '\$1 == \"area\" {if (!n++ || \$2 < l) l = \$2; if (\$2 + \$4 > r) r = \$2 + \$4} END {exit !(n && r - l > w - 16 && r - l <= w + 8)}' $O/areas.txt"
    chk "hello's crash dialog has Android's focus while the desktop has it active; the next app's window takes it, the dialog stays open" "grep -q 'mCurrentFocus=.*Application Error' $O/focus-dialog.txt && grep -qE 'mCurrentFocus=Window\{.* (io.github.jimbambuli.ahl.contract|com.android.settings)/' $O/focus-beside.txt && grep -q 'Window{.*Application Error' $O/focus-beside.txt"
    chk "/system's files for an app: localhost is 127.0.0.1 first, the root certificates, fonts.xml's families, hyphenation, the system's sounds (natively the part contract)" "grep -q 'CONTRACT localhost \[localhost/127.0.0.1' $O/logcat.txt && grep -qE 'CONTRACT certificates [1-9][0-9]{2}' $O/logcat.txt && grep -q 'CONTRACT fonts cursive true casual true serif-monospace true sans-serif-smallcaps true source-sans-pro true' $O/logcat.txt && grep -qE 'CONTRACT hyphens de Donau[a-z]*-' $O/logcat.txt && grep -qE 'CONTRACT tones [1-9][0-9]* default content://media/internal/.* true' $O/logcat.txt"
    RX=$(sed -n 's/.*CONTRACT traffic total \([0-9]*\) .*/\1/p' $O/logcat.txt | head -1)
    chk "TrafficStats' total is what the computer's hardware interfaces received since its start ($RX0 to $(hw_rx) bytes: $RX), the sandbox reads their counters (natively the part contract)" "[ -n '$RX' ] && [ '$RX' -ge $RX0 ] && [ '$RX' -le $(hw_rx) ]"
    chk "... mobile counters 0, a usage callback registers; ECDH with a key of the keystore" "grep -q 'CONTRACT traffic mobile 0 0 0 0' $O/logcat.txt && grep -q 'CONTRACT traffic callback true' $O/logcat.txt && grep -q 'CONTRACT agreement true' $O/logcat.txt";;
  dnd) P=io.github.jimbambuli.ahl.settings TD=$(grep -oE "hwc3-wayland: task [0-9]+: app $P " $O/logcat.txt | head -1 | awk '{print $3}' | tr -d :)
    chk "the starter app's window (MainActivity) is shown on the test session's $COMP" "[ -n '$TD' ] && grep -qE 'hwc3-wayland: -> broker: shown $TD( |\$)' $O/logcat.txt"
    chk "a program of the desktop outside the Flatpak offers an APK the Flatpak does not see as a FileTransfer of the session's document portal" "grep -q 'testdnd .* filetransfer key' $O/testdnd.log"
    chk "... dragged onto the starter's window: the broker retrieves it from the document portal in the Flatpak's sandbox (no right of the manifest)" "grep -q 'desktop drag: the desktop.s drag [0-9]*: 1 files of the document portal.s transfer' $O/broker.log && grep -qE 'desktop drag: the desktop.s drag [0-9]* dropped at .*: 1 items' $O/broker.log"
    chk "... the starter takes the drop and installs it without a question (SA5): hello installed by the starter" "grep -q 'broker: installed io.github.jimbambuli.ahl.hello uid [0-9]* .* by $P' $O/broker.log"
    chk "... the desktop's program hears its drag finished (the drop consumed)" "grep -q 'testdnd .* finished' $O/testdnd.log && grep -qE 'desktop drag: the desktop.s drag [0-9]* ended: consumed' $O/broker.log"
    chk "the starter app does not crash" "! grep -aqs 'FATAL EXCEPTION' $O/log/$P.log"
    chk "the app win's file dragged out of its window onto the desktop's program outside the Flatpak: a document of the session's document portal and its FileTransfer, which the program takes and reads" "grep -qE 'desktop drag: an app.s drag \\(uid [0-9]*\\): 1 files as documents of the document portal and its transfer' $O/broker.log && grep -q 'testdnd .* received transfer file-out-R6d (1 files' $O/testdnd.log";;
  session)
    chk "hello runs (its process forked by AOSP's zygote in a portal sub-sandbox)" "grep -q 'system zygote: io.github.jimbambuli.ahl.hello uid [0-9]* seq [0-9]* forked by AOSP.s zygote' $O/broker.log"
    chk "the session's Flatpak portal ends: the broker ends at once, the world's sandbox with it (no abort of system_server)" \
      "grep -q 'session end: the session.s Flatpak portal ended.*: the broker ends' $O/broker.log && grep -q 'device-world: the broker ended' $O/broker.log && ! grep -q 'FATAL EXCEPTION IN SYSTEM PROCESS' $O/logcat.txt"
    chk "... and starts no sandbox after it (no new portal)" "! sed -n '/session end: /,\$p' $O/broker.log | grep -q 'hals: started\|zygote of .*: its socket'"
    # natively the part persist; not the app's language: ActivityTaskManager writes it behind WindowManager's lock (ahl.DeviceLife.halt)
    . $S/persistlib.sh
    chk "what was changed a moment before is there at the next start ($(grep -ho 'pending state .*' $O/broker.log | head -1); lost: $(lost $O/state2.txt 1))" "[ -s $O/state2.txt ] && [ -z \"\$(lost $O/state2.txt 1 | sed 's/locale ;//')\" ]";;
  dex)
    chk "hello: installed through PackageManagerService" "grep -q '^Success' $O/install-hello.txt"
    chk "hello: its code next to the APK (oat/x86_64/base.odex, base.vdex)" "grep -q '/oat/x86_64/base.odex [1-9]' $O/oat-hello.txt && grep -q '/oat/x86_64/base.vdex [1-9]' $O/oat-hello.txt"
    chk "hello: ART Service reports the code of the install" "grep -qE '\\[status=(speed-profile|verify)\\] \\[reason=install' $O/status-hello.txt"
    chk "hello: started through ActivityManagerService" "grep -q '^Status: ok' $O/start-hello.txt"
    chk "artd started on its first lookup, dex2oat run by it" "grep -q 'hals: started artd' $O/broker.log && grep -aq 'artd *: Running dex2oat' $O/logcat.txt"
    chk "no dexopt failed" "! grep -aqE 'ArtService: (Unexpected package-level exception|Failed to dexopt)' $O/logcat.txt"
    # its profile (tests/smoke/dexopt.sh): written where installd prepared it in its sandbox, merged by artd, compiled by the job
    chk "hello, work: their ProfileSavers write their current profiles, no 'Failed to create temp profile file'" "grep -qE '/primary.prof [1-9][0-9]*\$' $O/prof-hello.txt && grep -qE '/primary.prof [1-9][0-9]*\$' $O/prof-work.txt && ! grep -aq 'Failed to create temp profile file' $O/logcat.txt"
    chk "work: artd merges it into the reference profile; the background dexopt compiles it speed-profile (reason bg-dexopt)" \
      "grep -qE '/primary.prof [1-9][0-9]*\$' $O/ref-work.txt && grep -qE '\\[status=speed-profile\\] \\[reason=bg-dexopt' $O/status-bg-work.txt";;
  fds)
    # the portal calls of box.sh and render-server.sh, traced: descriptors = exposed paths + forwarded descriptors + 3 (stdio);
    # a view by its name (--sandbox-expose[-ro]=NAME) none. Per call its kind: an app's sandbox (appzygote-in), the system's
    # packages' (sys), the shell's (am-in), a native service's (hal-in: its program), a render server's
    awk '/^\++ .*flatpak-spawn .*--sandbox/ { t = "render-server"; if (match($0, /box\.sh (am|hal|appzygote)-in [^ ]*/)) { split(substr($0, RSTART, RLENGTH), w, " "); t = w[2] " " w[3] }
      if (t ~ /^appzygote-in sys$/) t = "system-packages"; else if (t ~ /^appzygote-in/) t = "app"; else if (t ~ /^am-in/) t = "shell"; else if (t ~ /^hal-in/) { if (match($0, /hal-in [^ ]* [0-9]* [^ ]*/)) { split(substr($0, RSTART, RLENGTH), w, " "); t = "hal " w[4] } }
      n = gsub(/--sandbox-expose-path|--forward-fd/, ""); m = gsub(/--sandbox-expose(-ro)?=/, ""); print n + 3, t, "names", m }' $O/home-log/*.log $O/shell-trace.txt > $O/fds.txt 2>/dev/null
    sort -k2 -u $O/fds.txt | sort -k2 > $O/fds-kinds.txt
    echo "portal calls $(grep -c . $O/fds.txt), descriptors per call at most $(sort -n $O/fds.txt | tail -1 | cut -d' ' -f1): app $(awk '$2 == "app"' $O/fds.txt | sort -n | tail -1 | cut -d' ' -f1), other $(awk '$2 != "app"' $O/fds.txt | sort -n | tail -1 | cut -d' ' -f1)" >> $O/summary.txt
    # the longest path in the data directory a socket of the broker's is bound to: its length, the part after the data directory
    # (ahl allows a data directory of at most 78 bytes), the path (a Unix socket's path: at most 107 bytes and its end;
    # devcase-in.sh)
    echo "longest socket path $(cat $O/sockmax.txt 2> /dev/null)" >> $O/summary.txt
    chk "the system's packages' sandbox started (its first process)" "grep -q 'system zygote: com.android.permissioncontroller uid [0-9]* seq [0-9]* forked by AOSP.s zygote' $O/broker.log"
    chk "an app's sandbox with an isolated process (the WebView's renderer) started, the page drawn" "grep -q 'system zygote: com.android.webview:sandboxed_process[0-9]*:[^ ]* isolated uid 99[0-9]* of io.github' $O/broker.log && grep -q 'WEB pixels .* background #e0f2f1' $O/app.txt"
    chk "a shared user id's sandbox with both packages started, each with its own directory of the shared storage (a marker there read and changed)" "[ \$(grep -c '^NSP done mark' $O/app.txt) -ge 2 ] && [ \$(grep -c '^NSP t ownext append .* =OPEN' $O/app.txt) -ge 2 ] && grep -q '^NSP t ownext read .*isoshare/files/ns-marker =OPEN' $O/app.txt && grep -q '^NSP t ownext read .*isoshare2/files/ns-marker =OPEN' $O/app.txt"
    # their data in one root: real directories at data/, user_de/0/ and misc/profiles/cur/0/ of the same root
    chk "a shared user id's packages: their data real directories in the root of their one sandbox, the broker's ce, de and prof links there: $(awk '{print $1, $2, $4}' $O/shared-data.txt | tr '\n' ';')" \
      "[ \$(grep -cE '^isoshare2? (ce|de|prof) link [^ ]+/root/(data|user_de/0|misc/profiles/cur/0)/io\.github\.jimbambuli\.ahl\.isoshare2? dir\$' $O/shared-data.txt) = 6 ] && [ \$(awk '{sub(/\/root\/.*/, \"\", \$4); print \$4}' $O/shared-data.txt | sort -u | wc -l) = 1 ]"
    chk "no portal call failed (the standard session bus: 16 descriptors per message)" "! grep -rq 'Portal call failed' $O/broker.log $O/home-log"
    chk "every portal call passed at most 16 descriptors (traced calls of every kind: at least 8)" "[ \$(grep -c . $O/fds.txt) -ge 8 ] && [ \$(sort -n $O/fds.txt | tail -1 | cut -d' ' -f1) -le 16 ]"
    # an app's: the registry by its name, the data of all packages of the sandbox in its directory, its storage besides
    chk "an app's sandbox at most 7 descriptors, every other at most 7; the views by name" "[ \$(awk '\$2 == \"app\"' $O/fds.txt | sort -n | tail -1 | cut -d' ' -f1) -le 7 ] && [ \$(awk '\$2 != \"app\"' $O/fds.txt | sort -n | tail -1 | cut -d' ' -f1) -le 7 ] && grep -q 'names [1-9]' $O/fds.txt"
    chk "every socket bound to a path in the data directory: at most 107 bytes, also with a data directory of 78" "[ -s $O/sockmax.txt ] && [ \$(cut -d' ' -f1 $O/sockmax.txt) -le 107 ] && [ \$(( 78 + \$(cut -d' ' -f2 $O/sockmax.txt) )) -le 107 ]";;
  pidns) bash $O/pidns.sh check $O || ok=1;;
  links) bash $O/links.sh check $O || ok=1;;
  datapath) bash $O/datapath.sh check $O || ok=1;;
  anr) bash $O/anr.sh check $O || ok=1;;
  nativecrash|nativecrasharm64) bash $O/nativecrash.sh check $O || ok=1;;
  lazyend) bash $O/lazyend.sh check $O || ok=1;;
  lmkd) bash $O/lmkd.sh check $O || ok=1;;
  rpcrace) bash $O/rpcrace.sh check $O || ok=1;;
  iso)   # the checks of tests/smoke/iso.sh's run with the kernel's Landlock (its runs with test builds of the library for older
    # Landlock ABIs replace a file of the device world: natively only)
    cp $O/broker.log $O/kernel-broker.log; cp $O/logcat.txt $O/kernel-logcat.txt; . $S/isocheck.sh; iso_check kernel "";;
  shell) . $S/shellcheck.sh; shell_check;;
  sensors)
    HL=$(ls $O/log/vendor.sensors-hal-multihal.log $O/home-log/vendor.sensors-hal-multihal.log 2>/dev/null | head -1)
    chk "the manifest has the right to talk to net.hadess.SensorProxy" "grep -q 'net.hadess.SensorProxy' $O/permissions.txt"
    chk "started with --system-no-talk-name=net.hadess.SensorProxy: the world is a device without sensors: none listed but the dynamic sensors' meta sensor, no feature, nothing claimed, nothing fails" "grep -q 'SENS sensors 1\$' $O/app.txt && grep -q 'SENS default light null' $O/app.txt && grep -q 'SENS feature light false proximity false accelerometer false' $O/app.txt && ! grep -q '^call ' $O/sensorfake-1.log && ! grep -aqE 'FATAL EXCEPTION|Fatal signal' $O/logcat.txt"
    chk "started with the manifest's rights: SensorService's sensors are those of AOSP's sensors multi-HAL, started through the sensors helper (the Flatpak's, built against its runtime)" "grep -q 'hals: started vendor.sensors-hal-multihal ' $O/broker2.log && grep -aq 'ahl_sensors: light claimed' '$HL'"
    chk "... the app lists the light, the proximity and the device orientation sensor, the features follow" "grep -q 'SENS sensors 4\$' $O/app2.txt && grep -q 'SENS default light 5 ' $O/app2.txt && grep -q 'SENS default proximity 8 .* wakeup true' $O/app2.txt && grep -q 'SENS default orientation 27 ' $O/app2.txt && grep -q 'SENS feature light true proximity true accelerometer false' $O/app2.txt"
    chk "... its listener gets the readings of now and the changes" "grep -q 'SENS event 5 120.0 age ok' $O/app2.txt && grep -q 'SENS event 8 5.0 age ok' $O/app2.txt && grep -q 'SENS event 27 0.0 age ok' $O/app2.txt && grep -q 'SENS event 5 300.5 age ok' $O/app2.txt && grep -q 'SENS event 8 0.0 age ok' $O/app2.txt && grep -q 'SENS event 27 3.0 age ok' $O/app2.txt";;
  magnet)
    HL=$(ls $O/log/vendor.sensors-hal-multihal.log $O/home-log/vendor.sensors-hal-multihal.log 2>/dev/null | head -1)
    chk "the manifest has the right to talk to com.nokia.SensorService and the socket /run/sensord.sock" "grep -q 'com.nokia.SensorService=talk' $O/permissions.txt && grep -q '/run/sensord.sock' $O/permissions.txt"
    chk "started with --system-no-talk-name=com.nokia.SensorService: the world is a device without a magnetometer: no magnetic field sensor, no feature compass, SensorFW not called, nothing fails" "grep -q 'SENS default magnetic null' $O/app.txt && grep -q 'SENS default magnetic_uncalibrated null' $O/app.txt && grep -q 'SENS feature compass false' $O/app.txt && ! grep -q '^call ' $O/sensorfwfake-1.log && ! grep -aqE 'FATAL EXCEPTION|Fatal signal' $O/logcat.txt"
    chk "started with the manifest's rights: SensorService's magnetic field sensors are SensorFW's through the sensors helper (the Flatpak's, built against its runtime)" "grep -q 'hals: started vendor.sensors-hal-multihal ' $O/broker2.log && grep -aq 'ahl_sensors: SensorFW.s magnetometer: session' '$HL'"
    chk "... the app lists them and the feature compass" "grep -q 'SENS default magnetic 2 android.sensor.magnetic_field .* vendor \"SensorFW\" range 4912.0 .* delay 10000..1000000 mode 0 ' $O/app2.txt && grep -q 'SENS default magnetic_uncalibrated 14 ' $O/app2.txt && grep -q 'SENS feature compass true' $O/app2.txt"
    chk "... its listener gets the field in µT, the bias, the accuracy" "grep -q 'SENS mag 2 20.0 -5.0 -40.0 acc 3 ' $O/app2.txt && grep -q 'SENS mag 14 21.0 -4.0 -41.0 1.0 1.0 -1.0 ' $O/app2.txt && grep -q '^call setInterval [0-9]* 200\$' $O/sensorfwfake.log";;
  phone)
    HL=$(ls $O/log/vendor.radio-ahl.log $O/home-log/vendor.radio-ahl.log 2>/dev/null | head -1)
    chk "the manifest has the right to talk to org.freedesktop.ModemManager1" "grep -q 'org.freedesktop.ModemManager1=talk' $O/permissions.txt"
    chk "started with --system-no-talk-name=org.freedesktop.ModemManager1: the world is a device without telephony: no feature, nothing fails" "grep -q 'DEV tel features false ' $O/app.txt && ! grep -aqE 'FATAL EXCEPTION|Fatal signal' $O/logcat.txt"
    chk "... the packages of the uid radio hidden at its start (kept), no phone process" "grep -q '^package:com.android.phone uid:1001' $O/all.txt && ! grep -q 'uid:1001$' $O/installed.txt && ! grep -q 'com.android.phone/1001' $O/processes.txt"
    chk "started with the manifest's rights: the phone process has the modem through the radio HAL and the modem helper (the Flatpak's, built against its runtime)" "grep -q 'hals: started vendor.radio-ahl ' $O/broker2.log && grep -aq 'ahl_modem: state: modem 1 sim 1' '$HL'"
    chk "... the app sees the features (messaging too), the SIM ready, the network's operator in service, the own number" "grep -q 'DEV tel features true false true ' $O/app2.txt && grep -q 'DEV tel sim = 5' $O/app2.txt && grep -q 'DEV tel netop = 22801/Testnet, Switzerland/ch' $O/app2.txt && grep -q 'DEV tel service = 0 22801' $O/app2.txt && grep -q 'DEV tel line1 = +41790000001' $O/app2.txt"
    chk "... the packages of the uid radio shown again, the phone process runs and sets telephony's properties in the portal sub-sandbox of the system's packages: none refused, no crash" \
      "grep -q '^package:com.android.phone uid:1001' $O/installed2.txt && grep -q 'com.android.phone/1001' $O/processes2.txt && ! grep -aq 'permission denied to set .* from uid 1001 ' $O/home-log/device.log && ! grep -aq 'Process: com.android.phone' $O/logcat2.txt"
    chk "... an SMS sent through the modem helper (ModemManager's Messaging.Create, Sms.Send), one received" \
      "grep -q \"^sms Send .* +41791234567 'Grüezi €'\" $O/mmfake.log && grep -q 'DEV tel answer one result -1 ' $O/app2.txt && grep -qE 'DEV tel received .* from \\+41790000009 .* text from the network\$' $O/app2.txt";;
  fprint)
    HL=$(ls $O/log/vendor.fingerprint-ahl.log $O/home-log/vendor.fingerprint-ahl.log 2>/dev/null | head -1); FL=$O/fprintfake.log
    chk "the manifest has the right to talk to net.reactivated.Fprint" "grep -q 'net.reactivated.Fprint=talk' $O/permissions.txt"
    chk "started with --system-no-talk-name=net.reactivated.Fprint: the world is a device without a reader: no feature, fprintd not called, nothing fails" "grep -q 'DEV bio feature false ' $O/app.txt && grep -q 'DEV bio can strong = 12' $O/app.txt && grep -q 'DEV bio error 12 ' $O/app.txt && ! grep -q '^fprint ' $O/fprintfake-1.log && ! grep -aqE 'FATAL EXCEPTION|Fatal signal' $O/logcat.txt"
    chk "started with the manifest's rights: FingerprintService has the reader through the fingerprint HAL and the fingerprint helper (the Flatpak's, built against its runtime)" "grep -q 'hals: started vendor.fingerprint-ahl ' $O/broker2.log && grep -aq 'ahl_fprint: verify' '$HL'"
    chk "... the fingers enrolled at the desktop are Android's, the feature fingerprint" "grep -q 'DEV bio feature true manager true fingerprint true' $O/app2.txt && grep -q 'bio enrolled = true' $O/app2.txt && grep -q '\"count\":2' $O/dumpsys2.txt"
    chk "... FingerprintManager: a match; the device claimed while Android verifies, released after it" "grep -q 'DEV bio fp succeeded' $O/app2.txt && awk '/^fprint Claim/ {c=1} c && /^fprint VerifyStart any/ {v=1} v && /^fprint Release/ {r=1} END {exit !r}' $FL && grep -q '^state claimed False verifying False' $FL"
    chk "... BiometricPrompt: its dialog (AhlDesktopFiles' DesktopBiometricPrompt), the sensor started when it shows, a match (BIOMETRIC_WEAK: the sensor is weak), released" \
      "grep -aq 'biometric prompt: dialog for io.github.jimbambuli.ahl.dev' $O/logcat2.txt && grep -q 'DEV bio succeeded 2' $O/app2.txt && [ \$(grep -c '^fprint Release' $FL) -ge 2 ] && [ \$(grep -c '^state claimed False verifying False' $FL) -ge 2 ]";;
  nfc)
    chk "the manifest has the right to pcscd's socket" "grep -q '^sockets=.*pcsc' $O/permissions.txt"
    chk "started with --nosocket=pcsc: the world is a device without NFC, nothing fails" "grep -q 'DEV nfc feature false adapter false' $O/app.txt && ! grep -aqE 'FATAL EXCEPTION|Fatal signal' $O/logcat.txt"
    chk "started with the manifest's rights: the feature, NfcAdapter, on" "grep -q 'DEV nfc feature true adapter true' $O/app2.txt && grep -q 'nfc enabled = true' $O/app2.txt"
    chk "... an NTAG in reader mode: its message, its page, its version" "grep -q 'reader tag 04a1b2c3d4e580 .NfcA, MifareUltralight, Ndef. ndef ahldev://one' $O/app2.txt && grep -q 'ultralight = . 01020304 version 0004040201000f03' $O/app2.txt"
    chk "... NDEF written, on the card" "grep -q 'write new = ahldev://written' $O/app2.txt && grep -q '^state text .*7772697474656e' $O/pcscfake.log"
    chk "... an app's sandbox has no socket of pcscd's" "grep -q 'DEV reach /run/pcscd/pcscd.comm false' $O/app2.txt && ! grep -q 'DEV reach .* true' $O/app2.txt"
    chk "... without a window of an app the card is free for a program of the desktop alone" "grep '^state alone' $O/pcscfake.log | tail -1 | grep -q 00000000"
    chk "... nothing crashed" "! grep -aqE 'FATAL EXCEPTION|Fatal signal' $O/logcat2.txt";;
  deskkey)
    KL=$O/keyfake.log; CODE=$(sed -n 's/^code=//p' $O/key1.txt)
    chk "the manifest has the right to talk to org.freedesktop.PolicyKit1" "grep -q 'org.freedesktop.PolicyKit1=talk' $O/permissions.txt"
    chk "the Secret portal's secret: the lock set as the desktop's key with a recovery code" "grep -q '^call RetrieveSecret secret given' $O/secretfake.log && grep -aq 'desktop key: the screen lock of user 0 is the desktop.s key now, with a recovery code' $O/broker.log && grep -qx state=desktop $O/key1.txt && grep -qE '^code=([0-9A-HJKMNP-TV-Z]{4}-){5}[0-9A-HJKMNP-TV-Z]{4}\$' $O/key1.txt"
    chk "no fingerprint reader: BiometricPrompt's device credential asks polkit through the Flatpak's system bus (AHL's action, the broker's own connection, user interaction)" \
      "grep -q '^polkit CheckAuthorization system-bus-name name :[0-9.]* is sender True action io.github.jimbambuli.ahl.confirm-credential flags 1 ' $KL"
    chk "... the agent's yes: the key of each use works with the broker's token" "grep -aq 'polkit: the desktop.s password confirmed' $O/broker.log && grep -q 'DEV key prompt op = 32' $O/app.txt"
    chk "another keyring's secret: the recovery code's window at the app's start, the code unlocks, the start goes on" \
      "grep -aq 'desktop key: the keyring.s secret is not the key.s: the recovery code unlocks' $O/broker2.log && grep -q 'recovery ok' $O/steps2.txt && grep -aq 'recovery: Android unlocked with the recovery code' $O/broker2.log && grep -q '^rc=0' $O/start2.txt"
    chk "... the lock a new desktop's key with the same code" "grep -aq 'recovery: the screen lock is a new desktop.s key now (the same recovery code)' $O/broker2.log && grep -qx state=desktop $O/key2.txt && [ \"\$(grep '^code=' $O/key2.txt)\" = \"code=$CODE\" ]";;
  location)
    HL=$(ls $O/log/vendor.gnss-ahl.log $O/home-log/vendor.gnss-ahl.log 2>/dev/null | head -1); FL=$O/geocluefake.log
    chk "no right of the manifest for the location (the portal's)" "! grep -qiE 'geoclue|location' $O/permissions.txt"
    chk "the features location and network, no GPS (mode desktop, no receiver): the network provider (AHL Settings'), no GNSS provider" "grep -q 'LOC feature location true gps false network true' $O/app.txt && grep -q 'LOC providers .*network' $O/app.txt && ! grep -q 'LOC providers .*gps' $O/app.txt"
    chk "the first use: the portal asks the user for the Flatpak (its id), no: no location, the broker logs the refusal" "grep -q '^access $ID no' $FL && grep -q 'listen1 none' $O/steps.txt && grep -aq 'location: start refused' $O/broker.log"
    chk "... the desktop keeps the no: asked no more" "[ \$(grep -c '^access ' $FL) = 2 ] && grep -q 'listen2 none' $O/steps.txt"
    chk "the answer taken back and yes: GeoClue's locations reach the app through the network provider (the broker's session of the portal; the first one may be GeoClue's last, with its own time)" "grep -q '^access $ID yes' $FL && grep -q 'LOC location network 47.3769 8.5417 acc 30 alt - speed - bearing - age ' $O/app.txt && grep -q 'location: a session of the location portal' $O/broker.log"
    chk "... its requests removed: GeoClue's client stops" "grep -q 'stopped ok' $O/steps.txt"
    chk "mode \"place set by hand\": the network provider reports the place set by hand" "grep -q 'listen4 came' $O/steps.txt"
    chk "the broker's log never names the place" "! grep -a 'location' $O/broker.log | grep -qE '47\\.37|8\\.54|46\\.94|7\\.44'";;
  cast)
    R='casttest *: '; I=$O/impl.log
    read -r G M < <(grep -oE "${R}frame 400x400 green [0-9]+ magenta [0-9]+" $O/app.txt | head -1 | awk '{print $5, $7}')
    chk "Android's dialog (AhlDesktopFiles' DesktopScreenCast) first, its yes: the desktop asked through the broker's bus of the Flatpak" "grep -q 'AhlDesktop *: screen capture: Android.s dialog for io.github.jimbambuli.ahl.casttest' $O/app.txt && grep -q 'screen cast for io.github.jimbambuli.ahl.casttest: the desktop asked' $O/app.txt"
    chk "... the ScreenCast portal of the session for the Flatpak: CreateSession, SelectSources of a monitor, Start" "grep -q '^CreateSession' $I && grep -qE \"^SelectSources .*'types': 1\" $I && grep -q '^Start' $I"
    chk "... yes: the app gets the projection, its display shows Android's display (casttest's green ${G:-?} pixels, the desktop's stream's magenta ${M:-?})" \
      "grep -qE '${R}result 7 -1 true' $O/app.txt && [ '${G:-0}' -ge 1000 ] && [ '${M:-x}' = 0 ]"
    chk "... a second display on the token refused, the projection's end closes the portal's session" "grep -qE '${R}again SecurityException' $O/app.txt && grep -qE '${R}stopped' $O/app.txt && grep -q '^Session.Close ' $I"
    chk "no in the desktop's dialog: RESULT_CANCELED" "grep -qE '${R}result 7 0 false' $O/app.txt && [ \$(grep -c '^Start' $I) -ge 2 ]";;
  usb)
    FL=$O/usbfake.log; d=$(cat $O/usb-asked.txt 2>/dev/null)
    chk "the manifest lets the USB portal enumerate every device (--usb=all)" "grep -qiE 'enumerable-devices=.*all' $O/permissions.txt"
    chk "the feature usb.host (the portal had devices at the world's start), UsbManager" "grep -q 'USB feature host true manager true' $O/app.txt"
    chk "the app lists devices of the machine as the portal enumerates them for the Flatpak, no root hub: $(grep -c '^USB device ' $O/app.txt) of $(grep -c . $O/sysfs-usb.txt) in sysfs" \
      "[ -n '$d' ] && ! grep -q '^USB device 1d6b:' $O/app.txt && [ -z \"\$(sed -n 's/^USB device \([0-9a-f:]*\) .*/\1/p' $O/app.txt | grep -vxFf <(cut -d' ' -f1 $O/sysfs-usb.txt))\" ]"
    chk "a request: the desktop's dialog for the Flatpak's id names the device; no: not granted, openDevice refused, no device opened" \
      "grep -q '^dialog $ID [^ ]* $d no' $FL && grep -q 'USB permission $d granted false' $O/app.txt && grep -q 'USB open $d null' $O/app.txt && [ \$(grep -c '^dialog' $FL) = 1 ]";;
  bt)
    chk "the manifest has the right to talk to org.bluez, and no Bluetooth sockets" "grep -q 'org.bluez=talk' $O/permissions.txt && ! grep -qi 'features=.*bluetooth' $O/permissions.txt"
    chk "started with --system-no-talk-name=org.bluez: the world's Bluetooth is off and cannot be switched on (the features all the same, a named deviation as Wi-Fi's), the stack never bound, no helper's service started" "grep -q 'BT features true true adapter true' $O/app.txt && grep -q 'BT state 10 enabled false' $O/app.txt && grep -q 'Bluetooth Status' $O/manager.txt && grep -q 'broker: Bluetooth off' $O/broker.log && ! grep -q 'hals: started ahl_bluetooth' $O/broker.log"
    chk "started with the manifest's rights: BluetoothManagerService binds AHL's stack app, which reaches BlueZ through the service ahl.bluetooth and the Bluetooth helper (the Flatpak's, built against its runtime)" "grep -q 'Bluetooth Status' $O/manager2.txt && grep -q 'hals: started ahl_bluetooth ' $O/broker2.log && grep -aq 'AhlBluetooth: state BLE_TURNING_ON -> BLE_ON' $O/logcat2.txt"
    chk "... an app has the adapter: on, the desktop's name, its bonded device" "grep -q 'BT features true true adapter true' $O/app2.txt && grep -q 'BT state 12 enabled true' $O/app2.txt && grep -q 'BT try name = Computer' $O/app2.txt && grep -q 'BT try bonded = \[C0:00:00:00:00:01 Pulse ' $O/app2.txt"
    chk "... an LE scan with a filter finds the device with the service, BlueZ discovered for it and stopped" "grep -qE 'BT scan C0:00:00:00:00:01 rssi -6[01] name Pulse ' $O/app2.txt && grep -q \"SetDiscoveryFilter  {'Transport': 'le', 'DuplicateData': True}\" $O/btfake.log && grep -q ' StopDiscovery' $O/btfake.log"
    chk "... the app reaches no system bus and not the helper's service, and opens no Bluetooth socket (AF_BLUETOOTH)" "[ \$(grep -c 'BT reach /.* false' $O/app2.txt) = 3 ] && ! grep -q 'BT reach /.* true' $O/app2.txt && grep -q 'BT try reach service = null' $O/app2.txt && [ \$(grep -cE 'BT try socket [03] = ErrnoException' $O/app2.txt) = 2 ]"
    chk "... pairing: BlueZ pairs with the desktop's agent, the pairing is kept as the world's own in its data" "grep -q 'BT createBond true' $O/app2.txt && grep -q 'recv BOND_STATE_CHANGED 00:00:00:00:00:02 11 12' $O/app2.txt && grep -q 'agent asks' $O/btfake.log && grep -qx '00:00:00:00:00:02' $O/bonds.txt"
    chk "... a GATT client: connected, services, MTU, read, write, an attribute's error, notifications, disconnected and connected again" "grep -q 'BT gatt services 0 3' $O/app2.txt && grep -q 'BT gatt mtu 185 0' $O/app2.txt && grep -q 'BT gatt read neu 0' $O/app2.txt && grep -q 'BT gatt read  15' $O/app2.txt && grep -q 'BT gatt notifications true' $O/app2.txt && [ \$(grep -c 'BT gatt state 0 2' $O/app2.txt) = 2 ] && grep -q 'BT try restricted = SecurityException' $O/app2.txt"
    chk "... a characteristic is not read before the app has discovered the services, nor under a number that is none of the device's handles; nothing of it reaches BlueZ" "[ \"\$(grep 'BT gatt' $O/app2.txt | sed -n '/BT gatt undiscovered/{n;p}' | grep -c 'BT gatt read  8$')\" = 1 ] && [ \"\$(grep 'BT gatt' $O/app2.txt | sed -n '/BT gatt forged/{n;p}' | grep -c 'BT gatt read  1$')\" = 3 ] && ! grep -q 'ReadValue.*char0031\|char0031.*ReadValue' $O/btfake.log"
    chk "... RFCOMM by a service's UUID, BlueZ handing the sockets over: as a client (data both ways) and as a server (two peers)" "grep -q 'BT spp HELLO connected true to 00:00:00:00:00:02' $O/app2.txt && grep -q 'BT srv 00:00:00:00:00:02 one' $O/app2.txt && grep -q 'BT srv 00:00:00:00:00:02 two' $O/app2.txt && grep -q 'peer got antwort1' $O/btfake.log"
    chk "... an advertisement and a GATT service of an app at BlueZ; a central's read is answered by the app and the app's notification reaches it; both gone when the app stops them" "grep -q 'BT adv started' $O/app2.txt && grep -q \"central read b'value'\" $O/btfake.log && grep -q 'central notified \[42\]' $O/btfake.log && grep -q '^state .* adverts 1 profiles 0 apps 1 ' $O/btfake.log && [ \"\$(grep '^state ' $O/btfake.log | tail -1 | grep -c ' adverts 0 profiles 0 apps 0 ')\" = 1 ]"
    chk "... a headset the desktop has connected (BlueZ's A2DP transport) is an output device of Android's (TYPE_BLUETOOTH_A2DP, its name) and in the profile A2DP; gone when it goes" "grep -qE \"BT devcb added .*\[8 sink 'Kopfhörer'\" $O/app2.txt && grep -q 'BT audio a2dp connected \[00:00:00:00:00:02\] state 2' $O/app2.txt && grep -qE 'BT devcb removed .*\[8 sink' $O/app2.txt"
    chk "the desktop's adapter is never switched by the world" "! grep -q '^Set .* Powered' $O/btfake.log";;
  gamepad) TG=$(sed -n 's/.*"ahl test gamepad \(fp[0-9]*\)".*/\1/p' $O/app2.txt | head -1)
    chk "the manifest has the right to the input devices, and no other device but the GPU" "grep -qx 'devices=dri;input;' $O/permissions.txt"
    chk "started with --nodevice=input: the sandbox has no /dev/input" "grep -qx 'no /dev/input' $O/devinput.txt"
    chk "... the world is a device without game controllers: the app lists the seat's devices alone, nothing fails" "grep -q 'PAD list id [0-9]* \"AHL Wayland pointer\"' $O/app.txt && ! grep -qE 'gamepad=true|joystick=true|ahl test' $O/app.txt && ! grep -aqE 'FATAL EXCEPTION|Fatal signal' $O/logcat.txt"
    chk "started with the manifest's rights: the pad of /dev/input is listed with its identity and sources (AOSP's EventHub and key layout)" "[ -n '$TG' ] && grep -qE 'PAD list id [0-9]+ \"ahl test gamepad $TG\" 045e:028e desc [0-9a-f]{40} sources 0x1000511 gamepad=true joystick=true controller [0-9]+ external true' $O/app2.txt"
    chk "... its button and stick reach the app whose window has the seat's keyboard focus ($COMP)" "grep -q \"event hub source: the seat's keyboard focus on a window\" $O/logcat2.txt && grep -q 'PAD key down KEYCODE_BUTTON_A scan 304 dev [0-9]* source 0x501' $O/app2.txt && grep -qE 'PAD motion ACTION_MOVE dev [0-9]+ source 0x1000010 X=1.000' $O/app2.txt"
    chk "... its rumble reaches the device" "grep -q 'ff 0 strong 32768 weak 32768 ms 300' $O/uinput.log"
    chk "... a pad made meanwhile comes, its button arrives, it goes" "grep -qE 'PAD added id [0-9]+ \"ahl test gamepad late $TG\" 1209:7a7d' $O/app2.txt && [ \$(grep -c 'PAD key down KEYCODE_BUTTON_A' $O/app2.txt) = 2 ] && grep -q 'PAD removed id' $O/app2.txt"
    chk "... the desktop's keyboard is no device of Android's: closed unread" "grep -q '\"ahl test keyboard $TG\" is the desktop.s: closed' $O/logcat2.txt && ! grep -q 'ahl test keyboard' $O/app2.txt"
    chk "... the app's own sub-sandbox has no /dev/input (the nodes are the input service's alone)" "grep -q 'PAD sandbox /dev/input none' $O/app2.txt && ! grep -q 'PAD sandbox /dev/input there' $O/app2.txt"
    chk "no crash with the right" "! grep -aqE 'FATAL EXCEPTION|Fatal signal' $O/logcat2.txt";;
  # (norecord: in a Flatpak the world's exit record of a process a signal ended has no reason and status, x86_64 code's as
  # well; open, not the bridge's: the crash dump of the process names the filter)
  arm64win) NT=io.github.jimbambuli.ahl.nattest
    T1=$(grep -oE "hwc3-wayland: task [0-9]+: app $NT " $O/logcat.txt | head -1 | awk '{print $3}' | tr -d :)
    grep -a 'nattest *: NAT ' $O/logcat.txt | sed 's/.*nattest *: \(NAT .*\)/\1/' > $O/nat.txt
    chk "composer3 with the Wayland bridge is the display: connected to the test session's $COMP" "grep -q 'hwc3-wayland: connected' $O/logcat.txt"
    chk "a native app (NativeActivity) as arm64 code: android_main, an EGL window, 120 frames, a key from its input queue" \
      "grep -q '^Success' $O/install-nattest.txt && grep -q '^Status: ok' $O/start-nattest.txt && grep -qE '^NAT start arm64 sdk [0-9]+ data writable asset asset of the native app vm ok' $O/nat.txt && grep -qE '^NAT window [0-9]+x[0-9]+ egl ok' $O/nat.txt && grep -q '^NAT frames 120' $O/nat.txt && grep -q '^NAT key up code 29' $O/nat.txt"
    chk "... its task is an xdg_toplevel of the desktop, shown" "[ -n '$T1' ] && grep -qE 'hwc3-wayland: task $T1: xdg_toplevel ' $O/logcat.txt && grep -qE 'hwc3-wayland: -> broker: shown $T1( |\$)' $O/logcat.txt"
    chk "hello installed with --abi arm64-v8a: its arm64 JNI library, Vulkan from arm64 code on a SurfaceView: 30 frames ($(grep -ao 'HELLO vulkan .*' $O/logcat.txt | head -1))" \
      "grep -q '^Success' $O/install-hello.txt && grep -aqE 'HELLO native arm64 via snprintf add 42 dir /data/app/.*/lib/arm64' $O/logcat.txt && grep -aqE 'HELLO vulkan .* 30 frames' $O/logcat.txt"
    chk "the native bridge ran both (Initialized Berberis)" "[ \$(grep -ac 'berberis: Initialized Berberis' $O/logcat.txt) -ge 2 ]"
    [ $COMP = kwin ] && chk "KWin's screenshot with the native app's window is there" "[ -s $O/shot.png ]";;
  setup) GPKG=$FP_GPKG SETUP_AURORA_UI=$FP_AURORA_UI; . $O/setupcheck.sh; setup_checks;;
  setupneg) . $O/setupcheck.sh; setup_neg_checks;;
  microg) MG=$O/microg MG_NET=false; . $S/microgcheck.sh   # the starter's stand-in (devcase-in.sh): no network location provider
    chk "microG's APKs are the repository's (SHA-256)" microg_apks
    microg_checks $O/logcat.txt
    [ $COMP = kwin ] && chk "KWin's screenshot with microG's self-check page is there" "[ -s $O/shot.png ]";;
  nblibs)   # as tests/smoke/nblibs.sh: extracted where the code runs through the native bridge, kept in the APK where not;
    # /proc/self/maps names the file by its place in the Flatpak (the code's view), not by its device path
    chk "an x86_64 library the app keeps in its APK stays there and loads from it: $(cat $O/x86.txt)" \
      "grep -qE '^flag keep abis x86_64,arm64-v8a dir /data/app/[^ ]+/lib/x86_64 files none build x86_64 v1 from /[^ ]+/base.apk$' $O/x86.txt"
    chk "an arm64 library the app keeps in its ABI split (added to its base) is extracted into its native library directory and loads from there: $(cat $O/v1.txt)" \
      "grep -q '^Success' $O/install-split.txt && grep -qE '^flag keep abis x86_64,arm64-v8a dir /data/app/[^ ]+/lib/arm64 files liblibdir.so build arm64 v1 from /[^ ]+/lib/arm64/liblibdir.so$' $O/v1.txt && grep -q liblibdir.so $O/v1-lib.txt"
    chk "an update (base and split of version 2): its library extracted and loaded: $(cat $O/v2.txt)" \
      "grep -q '^Success' $O/install-update.txt && grep -qE '^flag keep abis x86_64,arm64-v8a dir /data/app/[^ ]+/lib/arm64 files liblibdir.so build arm64 v2 from /[^ ]+/lib/arm64/liblibdir.so$' $O/v2.txt"
    chk "libprobe by its path in the APK and the files directory through a class loader of the app's own (only /data permitted): $(cat $O/x86.load)" "[ \"\$(cat $O/x86.load)\" = 'apk ok | dir none | data ok' ]"
    chk "an x86_64 library the app extracts is in its native library directory and loads from there: $(cat $O/xe.txt)" \
      "grep -q '^Success' $O/install-xe.txt && grep -qE '^flag extract abis x86_64,arm64-v8a dir /data/app/[^ ]+/lib/x86_64 files liblibdir.so,libprobe.so build x86_64 v1 from /[^ ]+/lib/x86_64/liblibdir.so$' $O/xe.txt"
    chk "libprobe through the class loader of its own from the APK, the native library directory and the files directory: $(cat $O/xe.load)" "[ \"\$(cat $O/xe.load)\" = 'apk ok | dir ok | data ok' ]"
    chk "its data directories by the device's paths are directories (in the sandbox' /data): $(cat $O/xe.data)" "[ \"\$(cat $O/xe.data)\" = '/data/data dir /data/user/0 dir /data/user_de/0 dir' ]"
    chk "another package's code (libdirx: createPackageContext with its code): its APK in the resources, its libprobe through its class loader; /data/app and its ~~ directory not listed, the package's directory listed: $(cat $O/xe.other)" \
      "[ \"\$(cat $O/xe.other)\" = 'res ok | lib ok | list app none | list tilde none | list pkg listed' ] && [ ! -s $O/xe-apkfail.txt ]";;
  arm64) L=$O/logcat.txt; . $S/arm64check.sh; arm64_nb_check norecord
    chk "hello installed with --abi arm64-v8a and started: its arm64 JNI library from its native library directory" \
      "grep -q '^Success' $O/install-hello.txt && grep -q '^Status: ok' $O/start-hello.txt && grep -aqE 'HELLO native arm64 via snprintf add 42 dir /data/app/.*/lib/arm64' $O/logcat.txt"
    # isotest's isolated processes with arm64 code: the checks of tests/smoke/iso.sh's run arm64 (without its comparison
    # with a run of x86_64 code in the same world: case iso is that run)
    cp $O/broker.log $O/arm64-broker.log; cp $O/logcat.txt $O/arm64-logcat.txt; . $S/isocheck.sh; iso_check arm64 "";;
  clock)
    python3 -I - $O <<'PY' > $O/tones.txt
import sys, numpy as np
o = sys.argv[1]; a = np.fromfile(o + '/out.raw', dtype='<i2').astype(float) / 32768; t0 = int(open(o + '/rec-start.txt').read())
for l in open(o + '/times-note.txt'):
    n, s, e = l.split(); c = a[max(0, int(s) - t0) * 48:max(0, int(e) - t0) * 48]; print(n, '%.4f' % (np.abs(c).max() if len(c) else 0))
PY
    lvl() { awk -v n=$1 '$1 == n {print $2}' $O/tones.txt; }
    chk "a timer of 45 s: its notification at the portal, with its label" "grep -q \"^AddNotification .*'body': 'Tea'.*'action': 'action0'\" $O/notify-portal.log"
    chk "... it alone keeps the world" "grep -q 'broker: stays, alarm of com.android.deskclock' $O/broker.log && ! grep -q 'broker: nothing to do for' $O/broker.log"
    chk "... it rings, with the desktop's notification sounds muted ($(lvl rings), before it $(lvl runs))" "awk -v a='$(lvl rings)' -v b='$(lvl runs)' 'BEGIN {exit !(a > 0.01 && b != \"\" && b < 0.001)}'"
    chk "... until Stop at the portal ($(lvl stopped))" "[ \$(grep -c \"^AddNotification .*'body': 'Tea'\" $O/notify-portal.log) = 2 ] && awk -v a='$(lvl stopped)' 'BEGIN {exit !(a != \"\" && a < 0.001)}'"
    chk "no command failed, no crash" "! grep -q 'CLOCK FAILED' $O/logcat.txt && ! grep -aqE 'FATAL EXCEPTION|Fatal signal' $O/logcat.txt";;
  notify)
    read NI NA < $O/notify-id
    chk "hello's notifications reach the session's Notification portal (AddNotification: title, body, icon; a click, a button)" "[ -n '$NI' ] && grep '^AddNotification $NI ' $O/notify-portal.log | grep \"'body': 'Click to open'\" | grep \"'default-action': 'default'\" | grep -q \"'icon': 'bytes\" && grep '^AddNotification $NA ' $O/notify-portal.log | grep \"'priority': 'low'\" | grep -q \"'label': 'Ping'\""
    chk "the button at the portal sends the action's PendingIntent (hello's broadcast)" "grep -q 'HELLO notification action ping' $O/logcat.txt $O/log/*.log 2>/dev/null"
    chk "a click at the portal opens the activity it names (Hidden), NMS's auto-cancel removes it at the portal" "grep -q 'HELLO Hidden onCreate' $O/logcat.txt $O/log/*.log 2>/dev/null && grep -q '^RemoveNotification $NI ' $O/notify-portal.log"
    chk "refused: an action of an id the world did not add" "grep -q 'notification nope: action default of none shown here, ignored' $O/broker.log"
    python3 -I - $O <<'PY' > $O/tones.txt
import sys, struct
o = sys.argv[1]; d = open(o + '/out.raw', 'rb').read(); t0 = int(open(o + '/rec-start.txt').read())
for l in open(o + '/times-note.txt'):
    n, s, e = l.split(); i, j = max(0, int(s) - t0) * 96, min(max(0, int(e) - t0) * 96, len(d)); c = struct.unpack('<%dh' % ((j - i) // 2), d[i:j]) if j > i else (0,)
    print(n, '%.4f' % (max(map(abs, c)) / 32768))
PY
    lvl() { awk -v n=$1 '$1 == n {print $2}' $O/tones.txt; }
    chk "no portal plays a sound yet (told silent): Android plays the channel's, for the app's own sound ($(lvl own)), none for a silent channel ($(lvl silent))" "grep '^AddNotification .*Note own' $O/notify-portal.log | grep -q \"'sound': 'silent'\" && awk -v a='$(lvl own)' -v b='$(lvl silent)' 'BEGIN {exit !(a > 0.01 && b != \"\" && b < 0.0005)}'"
    chk "... the desktop's notification sounds muted, as KDE's Do Not Disturb does: nothing is heard ($(lvl muted))" "[ \$(grep -c '^AddNotification .*Note again' $O/notify-portal.log) -ge 1 ] && awk -v a='$(lvl muted)' 'BEGIN {exit !(a != \"\" && a < 0.0005)}'";;
  midi)
    M=$O/app.txt
    chk "WirePlumber gives the world's client the rights of a Flatpak" "grep -q 'pipewire.access.*flatpak' $O/pwdump.json"
    chk "the device is there at the app's first question ($(grep -o 'devices . in .*' $M | head -1)): its ports with their names" "grep -q 'feature true devices 1 ' $M && grep -qF 'device \"Test Keys\" type 1 in 1 out 2 ports in:Test Keys MIDI 1 out:Test Keys MIDI 1 out:Test Keys MIDI 2' $M"
    chk "notes there and back: $(grep -o 'echo 200.*' $M)" "grep -qE 'echo 200 lost [0-4] ' $M"
    chk "a system exclusive message there and back" "grep -q 'exclusive 700 back 700 same true' $M"
    chk "the NDK: $(grep -o 'native .*' $M | head -1)" "grep -qE 'native type 1 in 1 out 2 got 91 41 50 ' $M"
    chk "no command failed, no crash" "! grep -q 'MUSIC FAILED' $M && ! grep -aqE 'FATAL EXCEPTION|Fatal signal' $O/logcat.txt";;
  print)
    X=$O/log/io.github.jimbambuli.ahl.print.log P=$O/print-portal.log
    chk "the desktop's print dialog, the app's window its parent" "grep -qE '^PreparePrint a5 parent=wayland:[^ ]+ ' $P"
    chk "the document as the dialog answered (A5 across, pages 2, 3 and 5), the job completed" "[ \"\$(pdftotext $O/pdf/a5.pdf - | grep -o 'Page number [0-9]*' | grep -o '[0-9]*\$' | tr '\n' ' ')\" = '2 3 5 ' ] && pdfinfo $O/pdf/a5.pdf | grep -qE 'Page size: +59[0-9](\.[0-9]+)? x (419|420)' && grep -q 'PR a5 state 5 completed' $X"
    chk "cancelled in the dialog: the job cancelled" "grep -q 'PR no state 7 cancelled' $X";;
  calls)
    python3 -I - $O <<'PY' > $O/tones.txt
import sys, math, struct
o = sys.argv[1]; d = open(o + '/out.raw', 'rb').read(); t0 = int(open(o + '/rec-start.txt').read())
def tone(c, f, n=4800):   # the seconds of the tone in it
    t = 0
    for i in range(0, len(c) - n, n):
        w = c[i:i + n]; k = 2 * math.cos(2 * math.pi * f / 48000); a = b = 0.0
        for x in w: a, b = x + k * a - b, a
        if (a * a + b * b - k * a * b) * 2 / n / n > 10000: t += 1
    return t / 10
for l in open(o + '/times-calls.txt'):
    n, s, e = l.split(); i, j = max(0, int(s) - t0) * 96, min(max(0, int(e) - t0) * 96, len(d)); c = struct.unpack('<%dh' % ((j - i) // 2), d[i:j]) if j > i else ()
    print(n, tone(c, 880), tone(c, 440))
PY
    ton() { awk -v n=$1 -v c=$2 '$1 == n {print $c}' $O/tones.txt; }
    chk "an incoming call reaches the session's Notification portal: urgent, the caller's name, Decline and Answer" "grep '^AddNotification .*Anna' $O/notify-portal.log | head -1 | grep \"'priority': 'urgent'\" | grep -qE \"'action0', 'label': '(Decline|Ablehnen)'.*'action1', 'label': '(Answer|Annehmen)'\""
    chk "... it rings ($(ton ring 2) s) and its window opens" "awk -v a='$(ton ring 2)' 'BEGIN {exit !(a >= 1.5)}' && grep -q 'CALL window opened' $O/logcat.txt"
    chk "answered at the portal: the ringing ends ($(ton talk 2) s), the voice plays ($(ton talk 3) s), the microphone is heard, the audio mode is a call's" "awk -v a='$(ton talk 2)' -v b='$(ton talk 3)' 'BEGIN {exit !(a != \"\" && a <= 0.5 && b >= 2)}' && grep -qE 'CALL microphone [0-9]+ peak [0-9]{4}' $O/logcat.txt && grep -q 'CALL state mode 3 ' $O/logcat.txt"
    chk "hung up at the portal: ended, the notification removed, the audio mode normal again" "grep -q 'CALL ended' $O/logcat.txt && grep -q '^RemoveNotification' $O/notify-portal.log && grep 'CALL state' $O/logcat.txt | tail -1 | grep -q 'mode 0 '"
    chk "no crash" "! grep -aqE 'FATAL EXCEPTION|Fatal signal' $O/logcat.txt";;
  home)
    chk "AHL_HOME outside the sandbox directory: refused at once with the reason, nothing made there" "grep -q 'ahl: AHL_HOME (.*) is not the Flatpak.s sandbox directory' $O/home-out.txt && grep -qx 'rc 1' $O/home-out.txt && grep -qx 'made 0' $O/home-out.txt"
    chk "... a directory in it, below it: refused the same way" "grep -q 'ahl: AHL_HOME (.*) is not the Flatpak.s sandbox directory' $O/home-in.txt && grep -qx 'rc 1' $O/home-in.txt && grep -qx 'made 0' $O/home-in.txt"
    chk "AHL_HOME naming the sandbox directory (through a link): the world starts on it" "grep -qx 'rc 0' $O/home-link.txt && grep -q ' uid [0-9]* system' $O/home-link.txt"
    chk "ahl stop: stopped" "grep -q '^stopped' $O/stop.txt";;
  docfile)
    chk "ahl boot: the broker serves; the app installed" "grep -q '^boot rc 0 ' $O/boot.txt && grep -q 'Success' $O/install-st.txt"
    chk "a second instance with the desktop entry's command (--file-forwarding): the file through the document portal, the app started" "grep -qx 'rc 0' $O/docfile.txt"
    chk "... the app gets it as a content Uri of AhlDesktopFiles' provider (VIEW, text/plain) and reads it" "grep -qE 'ST file android.intent.action.VIEW text/plain content://io.github.jimbambuli.ahl.desktopfiles.documents/document/f%3A[0-9]+ read hello file' $O/log/io.github.jimbambuli.ahl.st.log"
    chk "... writable like the file the portal gives (VIEW too), no other file of the provider" "grep -q 'ST file write allowed' $O/log/io.github.jimbambuli.ahl.st.log && grep -q 'ST file other denied' $O/log/io.github.jimbambuli.ahl.st.log"
    chk "ahl stop: stopped" "grep -q '^stopped' $O/stop.txt";;
  open)
    chk "ahl boot: the broker serves; the app installed, its entry offered to the DynamicLauncher portal (Install)" "grep -q '^boot rc 0 ' $O/boot.txt && grep -q 'Success' $O/install-open.txt && grep -q \"^Install .*io.github.Jimbambuli.AHL.io.github.jimbambuli.ahl.open.desktop\" $O/launcher.log"
    grep "^Install .*io.github.Jimbambuli.AHL.io.github.jimbambuli.ahl.open.desktop" $O/launcher.log | sed 's/.*MimeType=\([^\\]*\)\\n.*/\1/' | tr ';' '\n' | grep . > $O/types.txt
    chk "... with the file types it views and edits (PDF, Android's image types, text), no catch-all or type it only shares" "grep -qx application/pdf $O/types.txt && grep -qx image/png $O/types.txt && grep -qx text/plain $O/types.txt && ! grep -qE '^\\*|^application/octet-stream\$|^audio/' $O/types.txt"
    chk "the portal's command with a PDF's path (--file-forwarding): the document portal's file, the app started, VIEW, written back too" "grep -qx 'rc 0' $O/open-test.pdf.txt && grep -qE 'OT view android.intent.action.VIEW application/pdf content://io.github.jimbambuli.ahl.desktopfiles.documents/document/f%3A[0-9]+ bytes [0-9]+ head %PDF-1.4 pages 1' $O/log/io.github.jimbambuli.ahl.open.log && grep -q 'OT view written' $O/log/io.github.jimbambuli.ahl.open.log"
    chk "... with a text's path: EDIT, read, written back through the document portal into the desktop's file" "grep -qx 'rc 0' $O/open-note.txt.txt && grep -qE 'OT edit android.intent.action.EDIT text/plain content://.* read hello note' $O/log/io.github.jimbambuli.ahl.open.log && grep -q 'OT edit written' $O/log/io.github.jimbambuli.ahl.open.log && printf 'hello note\\nedited by Android\\n' | cmp -s - $O/note-after.txt"
    chk "a pinned shortcut whose id and label have several lines: its entry at the portal has one command, the shortcut's start" "python3 -I - $O/launcher.log \$(cat $O/pin-hex) <<'PY'
import ast, re, sys
from gi.repository import GLib
hx = sys.argv[2]; q = re.compile(r'''\"(?:[^\"\\\\]|\\\\.)*\"|'(?:[^'\\\\]|\\\\.)*\x27''')
e = [ast.literal_eval(q.findall(l)[2]) for l in open(sys.argv[1]) if l.startswith('Install ') and '.shortcut.' + hx in l]
assert len(e) == 1
k = GLib.KeyFile(); k.load_from_data(e[0], len(e[0].encode()), 0); lines = e[0].splitlines()
assert sum(l.startswith('Exec') for l in lines) == 1 and not any(l.startswith('X-Rest') for l in lines)
assert k.get_string('Desktop Entry', 'Exec').endswith(' shortcut io.github.jimbambuli.ahl.st ' + hx)
PY"
    chk "... and that command starts it" "grep -q 'ST intent android.intent.action.VIEW data ahlst://pinned' $O/log/io.github.jimbambuli.ahl.st.log"
    chk "uninstalled: its entry removed at the portal (Uninstall)" "grep -q '^Uninstall .*io.github.Jimbambuli.AHL.io.github.jimbambuli.ahl.open.desktop' $O/launcher.log"
    chk "ahl stop: stopped" "grep -q '^stopped' $O/stop.txt";;
  jdwp)
    chk "ahl boot: the broker serves; both apps installed" "grep -q '^boot rc 0 ' $O/boot.txt && [ \$(grep -c Success $O/install-st.txt) = 2 ]"
    chk "--debug of an app that is not debuggable: refused" "grep -q 'is not debuggable' $O/nodebug.txt && ! grep -qx 'rc 0' $O/nodebug.txt"
    chk "--debug of a debuggable app: its JDWP socket; the JDWP handshake and VirtualMachine.Version answered by ART" "grep -qx 'rc 0' $O/debug.txt && grep -q '^handshake JDWP-Handshake version reply 1 0x80 0' $O/jdwp.txt"
    chk "... then it runs" "grep -q 'ST create' $O/log/io.github.jimbambuli.ahl.stdbg.log"
    chk "only the debuggable app's sandbox has a JDWP control socket" "[ \$(grep -c '\\.jdwp\$' $O/sock.txt) = 1 ]"
    chk "ahl stop: stopped" "grep -q '^stopped' $O/stop.txt";;
  splash)
    s0=$(head -1 $O/splash-seen.txt 2> /dev/null | cut -d' ' -f1); t0=$(cat $O/t0 2> /dev/null); g0=$(head -1 $O/splash-gone.txt 2> /dev/null | cut -d' ' -f1)
    echo "flatpak run at $t0, splash seen ${s0:-never} (+$(( ${s0:-0} - ${t0:-0} )) ms), gone ${g0:-never}, the command ended $(cat $O/t1 2> /dev/null)" > $O/times.txt
    chk "the desktop entry's command (flatpak run ... ahl --uri PACKAGE): its splash screen at once, before the world (first line start), one" "[ \$(grep -c ' phase1\$' $O/splash-seen.txt) = 1 ] && [ \$(( ${s0:-0} - ${t0:-0} )) -lt 2500 ] && [ \"\$(head -1 $O/splash-lines.txt)\" = start ]"
    chk "... its steps: the services in order up to the last (each by its name), the app by its name, the app's window; the command after it, rc 0" "grep -q '^services 1 [0-9]* native service ' $O/splash-lines.txt && [ \"\$(grep '^services' $O/splash-lines.txt | tail -1 | cut -d' ' -f2)\" = \"\$(grep '^services' $O/splash-lines.txt | tail -1 | cut -d' ' -f3)\" ] && grep -qx 'app' $O/splash-lines.txt && grep -qx 'app AHL Settings' $O/splash-lines.txt && [ \"\$(tail -1 $O/splash-lines.txt)\" = done ] && grep -q '^rc 0' $O/start1.txt && [ -s $O/splash-gone.txt ]"
    chk "... on the screen (a screenshot while it shows a service step)" "[ -s $O/shot-splash.png ]"
    chk "the starter started again while the world runs: no splash screen" "grep -q '^rc 0' $O/start2.txt && ! grep -q ' phase2\$' $O/splash-seen.txt"
    chk "ahl stop: stopped" "grep -q '^stopped' $O/stop.txt"
    cat $O/times.txt >> $O/summary.txt;;
  quit)
    chk "ahl boot: the broker serves and owns $ID on the session bus (no further right)" "grep -q '^boot rc 0 ' $O/boot.txt && grep -q true $O/quit-owner.txt && grep -q 'broker: $ID owned on the session bus' $O/broker.log"
    chk "the desktop's Quit (ActivateAction quit): answered, AOSP's shutdown, the world ends, the name with it" "grep -qx '()' $O/quit.txt && grep -q '^rc 0' $O/quit.txt && grep -q 'the desktop asks AHL to quit' $O/broker.log && grep -q 'ShutdownThread' $O/log/system.log && grep -q false $O/quit-owner2.txt && grep -q '^ended' $O/quit-end.txt"
    grep -o "'instance': <'[^']*'>" $O/background.txt | sort -u | wc -l | sed 's/^/background apps of AHL (instances): /' >> $O/summary.txt;;
  tray)
    chk "the tray has AHL's icon (a name of the desktop's icon theme) and its menu" "grep -q '^item .* /StatusNotifierItem' $O/tray.txt && grep -q '^icon $ID-symbolic ' $O/tray.txt && grep -q 'enabled Quit AHL' $O/tray.txt"
    chk "... Quit AHL: AOSP's shutdown, the world ends" "grep -q 'the user ends AHL (the tray)' $O/broker.log && grep -q 'ShutdownThread' $O/log/system.log && grep -qx ended $O/quit-end.txt";;
  crash)
    chk "ahl list: the broker serves" "grep -q '^list0 rc 0' $O/crash.txt && grep -q ' uid [0-9]* system' $O/list0.txt"
    chk "the broker is killed (as a crash ends it); the next command, at once, starts the services anew by itself and is answered" \
      "grep -q '^killed [0-9]' $O/kill-done && grep -q '^list1 rc 0' $O/crash.txt && grep -q ' uid [0-9]* system' $O/list1.txt && ! grep -q 'ended unexpectedly' $O/list1.txt"
    chk "... by a new broker; the log of the one that crashed is kept (broker.log.1)" "grep -q '^brokers [0-9][0-9]* [0-9][0-9]* different' $O/crash.txt && grep -q 'broker: serving /' $O/log/broker.log.1"
    chk "ahl stop: stopped" "grep -q '^stopped' $O/stop.txt";;
  sfend)
    chk "SurfaceFlinger ended: the world with it, as zygote restarts on a device" "grep -q '^list0 rc 0' $O/sfend.txt && grep -q '^killed [0-9]' $O/kill-done && grep -q 'zygote restarts, and the world with it' $O/log/broker.log.1"
    chk "the next world comes by itself and answers" "grep -q '^next world' $O/sfend.txt && grep -q '^list1 rc 0' $O/sfend.txt && grep -q ' uid [0-9]* system' $O/list1.txt"
    chk "ahl stop: stopped" "grep -q '^stopped' $O/stop.txt";;
  devall)
    chk "with the host's /dev (override devices=all) the start fails within 30 s" "grep -qE '^boot rc [1-9][0-9]* ([0-9]|[12][0-9]|30) s' $O/boot.txt"
    chk "... with the reason, named to the user" "grep -q 'cannot make /dev/__properties__: this sandbox has the host.s /dev: an override gives it all devices (devices=all' $O/broker.log && grep -q 'devices=all' $O/boot.txt"
    chk "... and nothing of the world started" "! grep -q 'broker: serving\|property service' $O/broker.log";;
esac
case $C in session|devall|sfend|docfile|open|jdwp|home) ;; *) chk "the Codec2 HAL stays up: its VA-API helper links the runtime's FFmpeg" "grep -q 'hals: started vendor.media.c2-ahl' $O/broker.log && ! grep -q 'vendor.media.c2-ahl exited' $O/broker.log";; esac
case $C in session|devall|sfend|crash|home) ;; *) chk "the Codec2 HAL stays up: its VA-API helper links the runtime's FFmpeg" "grep -q 'hals: started vendor.media.c2-ahl' $O/broker.log && ! grep -q 'vendor.media.c2-ahl exited' $O/broker.log";; esac
chk "no linker refusal (the broker, the world's log, the apps' logs: ART's dlopen of an app's odex by its real path)" "! grep -q 'not accessible for the namespace' $O/broker.log $O/logcat.txt $O/log/*.log"
chk "every process ended with the sandbox" "[ ! -s $O/left.txt ]"
sed 's/^/time   /' $O/world-times.txt >> $O/summary.txt 2> /dev/null
cat $O/summary.txt; exit $ok

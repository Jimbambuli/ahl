# HAL in AHL

How a hardware abstraction layer of Android runs in AHL, shown by the first one: the light HAL. The pattern is the same
for every AIDL HAL and native daemon that follows.

## The rule

The AOSP side stays unchanged: the system service (here `LightsService` of services.jar) is AOSP's own in
system_server, and the HAL process is the binary of AOSP's x86_64 device build (bionic), as a device would run it. AHL only
provides what init, servicemanager and the kernel provide on a device. Where a HAL must reach Linux (sysfs, D-Bus,
PipeWire ...), that is a HAL implementation of its own; the services above it do not change.

## The pieces

| On a device | In AHL |
|---|---|
| init starts `class hal` services of `/vendor/etc/init/*.rc` at boot | `ahl.Hals` starts them on the first lookup of a declared instance (as servicemanager's `tryStartService`), each with `broker/box.sh hal` in a sandbox of its own: `/system` and `/vendor` of the device build, no network, nothing of the user, uid of the rc file's `user` |
| VINTF manifest: `isDeclared` | `ahl.Hals.declared`: the AIDL instances of `/vendor/etc/vintf/manifest/*.xml` |
| servicemanager on `/dev/binder` | the broker's service manager (`Broker.Sm`) on a socket of its own per HAL process, at `/dev/socket/rpc_servicemanager` in its sandbox (libbinder's UDS service manager, RPC binder); every call carries the HAL's uid |
| SELinux `add` check of servicemanager | only declared instances, only from a HAL process with that uid (`Hals.add`) |
| init's property area | `ahl_property_area` (this directory) makes it once from the device build's build.prop files: `box.sh properties` |
| property files owned by root (init) | patches `bionic properties-owned-by-the-own-uid`, `system/core property-info-of-the-own-uid`: the property area and `property_info` may also belong to the reading process's own uid (an unprivileged user namespace maps one uid, nobody is root; in a Flatpak every process has the user's uid) |
| each process has its Android uid (system_server 1000, a service its rc file's user) | the desktop user's uid may be any number, also one Android gives an app. A user namespace maps it to the Android uid where a sandbox can (natively each service); elsewhere `libahl_d_ids` (`broker/jni/ids_device.c`, `AHL_UID`) lets the process see its Android uid instead of the kernel's: the broker and what starts before it, in a Flatpak every service. Not translated: `fstat`, `/proc` (the broker's record of the starts answers `Process.getUidForPid`), the uid of a socket in the kernel's socket diagnosis. No security boundary: a caller is who its RPC session was made for |
| one libbinder of the system partition on both ends | patch `frameworks/native rpc-parcel-header`: the host build's Parcel header is the system's (`SYST`), as the device build's processes write it (`UNKN` before: every call of a HAL was refused as "Mixing copies of libbinder") |
| kernel binder thread pool | patch `frameworks/native rpc-service-manager-as-context`: the UDS service manager session takes incoming calls, `joinThreadPool` waits, `ProcessState` goes on without `/dev/binder` when the UDS socket is there |

The device build's files come from `components/device.sh`: the modules of `data/device-modules.txt` with everything their
installation brings along (programs, rc and manifest files, libraries, APEX packages), as `/system`, `/vendor` and `/apex`
of the device world.

## Adding a HAL (wave 1 and later)

1. Add its device module to `data/device-modules.txt`.
2. If its rc file's `user` is not in `Hals.AID` yet, add the uid of `android_filesystem_config.h`.
3. A smoke part that shows the AOSP service answering from the HAL (tests/smoke/modules.sh `hal`), and the CTS module
   of the subsystem.

A HAL that needs Linux libraries (glibc: PipeWire, D-Bus) has two parts: a program or library of the device build (bionic)
in the HAL's sandbox, and a small helper (glibc, `native/`) outside it, which has the desktop's side, starts the HAL and hands it
a socket (`box.sh hal`). The parts below are of this kind.

A helper that ends takes its HAL with it, and the broker starts both again, as init does a service that ends: 5 s from start to
start, doubled up to 60 s for one that ends again and again (`ahl.Hals`). The codec helper's decoding process, which reads what
apps give it, is started again by the helper; the codecs then open end with an error.

## A HAL of AHL's own on AOSP's library: the audio HAL

AOSP's reference audio HAL (`libaudioserviceexampleimpl`, unchanged) with a primary module of AHL's (`hal/audio`), a program of
the vendor APEX `com.android.hardware.audio` in the reference HAL's place (patch `hardware/interfaces audio-apex-with-ahl-hal`).

| On a device | In AHL |
|---|---|
| the sound card's driver (tinyalsa) | the audio helper `ahl_audio_pipewire` (`native/audio_pipewire.c`; on a desktop with PulseAudio and no PipeWire `ahl_audio_pulse`, `native/audio_pulse.c`): streams of the desktop's sound server, one client per process and one per app on an app bus; socket for open, close, pause (`ahl_audio.h`) |
| the card's buffer in memory and its interrupt | per stream a ring in shared memory (a sealed memfd): PipeWire's real-time callback takes from it or fills it and wakes the HAL by a futex, so the sound server's clock paces the HAL; the position of its last cycle is there, too |
| a USB or HDMI device comes and goes | the helper tells the HAL the sound server's devices, the HAL the broker (`ahl.AudioDevices`), which connects them at AudioService |
| - | whose an app bus is: the HAL asks the broker (`ahl.AudioDevices`, `ahl.AppAudio`) when a stream starts there, and names the stream as that app |

The sound server ends: the HAL plays to nothing in real time (or records silence) until the stream's next start. The helper
ends: the HAL ends with it and init's rule for its service starts it again, with audioserver.

Named limit: the HAL's stream threads keep the desktop's normal priority. They are in the HAL's own pid namespace, whose
threads the Realtime portal does not take. PipeWire's data thread in the helper asks for itself (module-rt, through the
Realtime portal, from a Flatpak and natively); the helper logs the answer ("real time for the sound: granted" or "refused")
and asks again when a sound starts, at most every 10 minutes.

Named limit: on a desktop that grants no real time (no rtkit), the sound has audible gaps while the CPUs are overloaded.

## A HAL that reads a kernel device: the camera

AOSP's external camera HAL (`android.hardware.camera.provider-V1-external-service`) is such an unchanged device binary; what
it needs from Linux is the kernel's V4L2 capture devices `/dev/videoN`. The cameras here are the desktop's (PipeWire, the
camera portal), so AHL provides those devices instead of the kernel (`hal/camera`):

| On a device | In AHL |
|---|---|
| the kernel's driver of a USB camera: `/dev/videoN`, the V4L2 calls, Motion-JPEG frames in memory-mapped buffers | `libahl_v4l2` in the HAL's process (`LD_PRELOAD`, `box.sh hal`): a file `/dev/videoN` per camera in the HAL's own `/dev`, `ioctl()` on it answered as a capture driver does, the buffers parts of that file |
| the camera itself | the camera helper `ahl_camera` (glibc, `native/camera.c`) outside the HAL's sandbox, which starts the HAL with a socket (as the Codec2 HAL's VA-API helper): the desktop's PipeWire nodes with `media.role` Camera (WirePlumber makes them of the cameras of V4L2 and of libcamera alike; a camera's raw frames are encoded here), their frames as Motion-JPEG; in a Flatpak a stream starts with the user's consent through the camera portal |
| where a built-in camera faces: the driver's control `V4L2_CID_CAMERA_ORIENTATION` (patch `hardware/interfaces external-camera-facing`: the HAL reads it, without it every camera is `LENS_FACING_EXTERNAL`; and it names capture devices of one piece of hardware, V4L2's `bus_info`, as conflicting devices) | the desktop's default camera (PipeWire's metadata `default`, `default.video.source`; without one the camera that came first) is two devices of one camera, `/dev/video0` on the back and `/dev/video1` on the front (camera ids 0 and 1, `CameraIdOffset` 0): apps ask for a camera by its facing, and CameraX and the old camera API find none among external cameras only. A named deviation: a device has two sensors there. They conflict: cameraserver has one of the two open at a time (an app's own second one is refused, `CAMERA_IN_USE`), and one streams at a time (the other's `VIDIOC_STREAMON`: `EBUSY`). Further cameras are external ones |
| a camera plugged in and out (the HAL's inotify on `/dev`) | the node's file made and removed as PipeWire's registry names the camera; when the desktop's PipeWire restarts, its cameras go and come again as the helper connects anew |

Named limits of the camera:

- One camera at a time over all apps together. AOSP's external camera HAL, unchanged, names the cost 100 for every camera
  (`ExternalCameraDevice::getResourceCost`) and cameraserver allows 100 in all: two webcams are never used by two apps at
  the same time (part `camera`: an app of another uid that opens the external camera while an app streams camera 0 gets
  it, the first one's device is disconnected). No patch of the HAL's cost.
- The desktop's no: in a Flatpak the desktop keeps the user's answer of the camera portal's dialog, also a no; every
  further stream is refused without a dialog until the user allows the camera in the desktop's privacy settings. The helper
  tells the user once by a desktop notification (Notification portal, in the desktop's language as far as the starter app
  has it); the next refusal after an allowed stream is told again.

### A desktop without a camera (the placeholder is gone)

A desktop without a camera is a device without one: `getCameraIdList()` is empty, the features `android.hardware.camera` and
`camera.front` are not there (`broker/device-world.sh`: the camera helper's `ahl_camera --probe` at the world's start; the
features are written only with a camera, not the product's), `camera.external` and `camera.any` stay (a camera plugged in is
listed at once; the two features come with the world's next start). The number of cameras is the desktop's: none, or the
first as devices 0 and 1 and every further one external. A camera plugged in takes its devices at once, one that goes
(also the desktop's PipeWire ending) takes them away, a stream on them ends as when a camera is unplugged
(`onDisconnected`). Tests: part `camera` (a world without a camera, then a camera that comes and goes), the Flatpak's case
`camera`.

## A HAL of AOSP with a part of its own: the sensors

AOSP's sensors multi-HAL (`android.hardware.sensors-service.multihal`) is the unchanged device binary too; a vendor's part of
it is a sub-HAL library it loads (`/vendor/etc/sensors/hals.conf`). The sensors here are the desktop's (iio-sensor-proxy
on the system bus, and SensorFW's magnetometer where SensorFW runs), so AHL's part is such a sub-HAL (`hal/sensors`):

| On a device | In AHL |
|---|---|
| the vendor's sub-HAL on its sensor hub or kernel drivers | `libahl_sensors_subhal`: a light, a proximity and a device orientation sensor, as far as the desktop has them; no sensor made up from another |
| the sensors themselves | the sensors helper `ahl_sensors` (glibc, `native/sensors.c`) outside the HAL's sandbox, which starts the HAL with a socket: the service's properties, a sensor claimed while it is active; a claim the desktop refuses (polkit) fails the sensor's activation, as a sensor that cannot be enabled (an app's `registerListener` is false) |
| the sensors of a device are fixed, its features with them | the sensors the desktop has when the world starts are the HAL's list and the world's features (`device-world.sh`); a sensor that comes later is a dynamic sensor (the meta sensor, `SensorNotificationService`) |
| the magnetometer and its driver | SensorFW's (sensord, `com.nokia.SensorService` on the system bus and its data socket `/run/sensord.sock`, as waydroid-sensors reads it; Linux phones run it, a PC desktop rarely): the magnetic field sensor (calibrated, the level of SensorFW's calibration as the accuracy) and the uncalibrated one (raw, the bias between the two), continuous, in µT (SensorFW's nT / 1000); their periods, range and resolution SensorFW's (`getAvailableIntervals`, `getAvailableDataRanges`), the time of a sample SensorFW's (CLOCK_MONOTONIC, as `elapsedRealtimeNanos`); one session of SensorFW while one of them is active, at the shorter period; a session SensorFW refuses fails the activation. With it the feature `android.hardware.sensor.compass`. iio-sensor-proxy has no raw field (its compass is a heading alone): no magnetometer from it. Without SensorFW nothing changes |

## A HAL of AHL's own on AOSP's interface: the location (a deliberate deviation from a device)

On a device LocationManagerService has a network provider (a system app's service, `config_networkLocationProviderPackageName`)
and a GNSS provider (`GnssLocationProvider`, unchanged) on the GNSS HAL (`android.hardware.gnss`, `IGnss/default`); AOSP's
FusedLocation fuses them. Here the desktop's location is GeoClue's, through xdg-desktop-portal's location portal (natively and in
a Flatpak alike); on a desktop it is mostly made of Wi-Fi networks or the IP address, a network provider's kind of location.
The user can also set a place by hand (AHL Settings' location page: a world map in the package, a search of places by name
at OpenStreetMap's Nominatim on the user's request).

| On a device | In AHL |
|---|---|
| `android.hardware.location` and `.network` where the device has them | on every desktop (`product/common/ahl_desktop.xml`), also without GeoClue or a portal: **the named deviation**. Reason: Google Play implies `location` from the location permissions and offers such apps no device without it (169 of 541 apps of the corpus); a desktop without a location is a device whose location is unavailable |
| the user's choice | one of three in AHL Settings: **desktop location** (the default): the desktop's location, the place set by hand while the desktop gives none; **place set by hand**: that place alone, no GPS; **place set by hand, also as GPS position**: that place for the network provider and the GPS alike |
| the network provider: a system app's (Google's) | AHL Settings' service (`com.android.location.service.v3.NetworkLocationProvider`; the overlay names its package, `config_enableNetworkLocationOverlay` false). It reports what the broker gives it (`ahl.HostLocation`, through AppConfig's `location watch`): in the modes with the place set by hand that place with its accuracy (default 1 km); in the mode desktop the desktop's location as it comes (a session of the location portal while the provider wants locations, exact accuracy asked, GeoClue's accuracy), and the place set by hand while the desktop gives none (no portal or GeoClue, the desktop's no, nothing within 30 s); without either no location |
| `android.hardware.location.gps` and the GNSS HAL: the device's receiver | only (a) in the mode "place set by hand, also as GPS position": the GPS provider reports that place, its altitude (the page's field) and a receiver's accuracy (5 m), the network provider the same place; or (b) in the mode desktop where GeoClue gave the broker a location of a satellite receiver (its `Description` "GPS GGA", "GPS RMC", "GPS GGA+RMC", which geoclue's `gclue_location_create_from_nmeas` gives the locations of its sources modem GPS and NMEA alone; Wi-Fi, IP and a static place have others): from the world's next start the GPS provider reports the desktop's satellite locations (those alone), the network provider all of the desktop's. Never in the mode "place set by hand" (the network's place and the GPS's never differ). Otherwise no GPS feature and no GNSS HAL (`ahl.Hals` declares `IGnss/default` with the feature alone), also where the desktop has a location portal |
| the vendor's GNSS HAL on its receiver | `android.hardware.gnss-service.ahl` (`IGnss` V6, `hal/gnss`, bionic, a sandbox of its own): `start` and `stop` as the provider calls them, a location with its accuracy, altitude, speed and bearing as far as the source has them, and its time; no capabilities, no satellites, no NMEA, no extension (measurements, navigation messages, batching, geofences, assistance data, power statistics, antenna: unsupported) |
| the receiver itself | the location helper `ahl_location` (glibc, `native/location.c`) outside the HAL's sandbox, which starts the HAL with a socket (`ahl_location.h`): (a) the place at the provider's interval, (b) a session of the location portal while the HAL is started, nothing in the mode "place set by hand"; it reads the broker's file again while the HAL runs, a change acts at once; never the place in a log |
| the features of a device are fixed | they are fixed at the world's start: a change of the mode that changes the GPS feature is there with the world's next start (AHL Settings says so); the place and the locations of a change act at once |

The place set by hand, its accuracy (default 1 km), altitude, the mode and the broker's note of a satellite receiver are
kept per world in `/data/system/ahl-location` (`ahl.HostLocation`). Named deviations beside the features: the GPS reports no
satellites (`GnssStatus` never reports any); Android's location switch is Android's (the desktop's location services and the
user's answer act at the portal); a desktop with a satellite receiver gets the GPS only after GeoClue gave one of its
locations (the broker cannot ask GeoClue's sources through the portal, and a Flatpak has no right to talk to GeoClue itself).

Expected CTS consequences (E, not run): `SystemFeaturesTest#testLocationFeatures` holds (network provider and
`location.network` together; the GPS provider and `location.gps` together). With `location` on every desktop the location
tests of `CtsLocationFineTestCases`, `CtsLocationCoarseTestCases` and `CtsLocationNoneTestCases` become applicable; those that
need a location of the network provider fail on a desktop that gives none and has no place set by hand ("technically open",
none relabelled "not applicable"); `CtsLocationGnssTestCases` are skipped without the GPS feature
(`TestUtils.deviceHasGpsFeature`) and with the GPS see one without satellites (as before). Tests: part `location`
(each mode with and without a portal, with and without a satellite receiver of the fake GeoClue: features and which provider
reports which place), part `contract`, the Flatpak's case
`location`.

## A HAL of AHL's own on AOSP's library: the modem

On a device the phone process (TeleService, `com.android.phone`, uid radio) talks to the radio HAL (`android.hardware.radio.*`,
AIDL: config, modem, SIM, network, messaging, voice, data), which runs the device's modem. Here the modem is the desktop's:
ModemManager runs it (`org.freedesktop.ModemManager1` on the system bus), as on a Linux phone. AOSP has a library for a radio
HAL whose modem is not the device's own (`hardware/interfaces/radio/aidl/minradio/libminradio`: the answers AOSP gives itself,
the SIM's files from values, the slot); AHL's radio HAL is its own service on it (`hal/radio`, bionic, a sandbox of its own):

| On a device | In AHL |
|---|---|
| the vendor's radio HAL on its modem | `android.hardware.radio-service.ahl` (V4) on libminradio, for one SIM slot: `IRadioConfig/default`, `IRadioModem/slot1`, `IRadioSim/slot1`, `IRadioNetwork/slot1`, `IRadioMessaging/slot1` |
| the modem itself | the modem helper `ahl_modem` (glibc, `native/modem.c`) outside the HAL's sandbox, which starts the HAL with a socket (`ahl_modem.h`): ModemManager's first modem: read (its state, SIM, registration, operator, access technologies, signal, own number), sent to the HAL whenever it changes; its messages (`Modem.Messaging`: an SMS sent as Android sends it, those received while the HAL runs handed over); never a number, text or identity in a log |
| the SIM card and its files | the card's state from ModemManager (present, absent, waiting for the PIN or PUK); the files the framework reads (ICCID, MSISDN, the MNC's length in EF_AD, the service provider's name in EF_SPN) made by libminradio's SIM file system from what ModemManager read of the card; the IMSI as ModemManager has it |
| the network | the registration, the operator's code and name and the radio technology as ModemManager has them; the cell's identity as far as ModemManager names it (the operator, no cell number); the signal as ModemManager measures it (`Modem.Signal`: GSM, UMTS, LTE, NR); where it measures nothing (its measurements are the desktop's to switch on), its signal quality, which is its percentage of the RSSI's ASU, as the ASU of a GSM signal |
| SMS | the modem's PDUs: an SMS-SUBMIT read into number, text and status report request (`hal/radio/Pdu.cpp`, 3GPP TS 23.040, GSM 7 bit and UCS-2), sent by ModemManager (`Messaging.Create`, `Sms.Send`); a received message (ModemManager's text, or data, of all its parts) made into SMS-DELIVER PDUs for Android (the default alphabet where it has every character, else UCS-2; long ones as concatenated parts), one at a time, each acknowledged; a status report (the sent SMS's `DeliveryState`) as an SMS-STATUS-REPORT |
| a device has a modem: the features | `android.hardware.telephony`, `.radio.access`, `.subscription` and `.messaging` when ModemManager has a modem at the world's start (`device-world.sh`); without one none, and the phone process has no modem. The device's abilities (`TelephonyManager.isDeviceSmsCapable`, `isDeviceVoiceCapable`, `isDataCapable`) are these features: the product's first API level is 35 (vendor API level 2024Q2) |

Named deviations and limits (SIM and messages first, calls with their sound later):

- The desktop's modem stays the desktop's: Android's radio power (airplane mode) is what Android sees, ModemManager's modem is
  never switched by it; a SIM's PIN is entered at the desktop (Android's PIN entry is not supported).
- No calls (no `IRadioVoice`, no feature `telephony.calling`); Telecom serves the calls apps make themselves (`data/system-services.txt`, step telecom).
- SMS: ModemManager takes a message's text and makes its parts itself. Android's parts of a long text (SMS-SUBMIT with a
  concatenation header, one after the other) are collected; each but the last is answered at once with its message reference
  (Android counts it sent before the network has it: a named deviation), the whole text goes to ModemManager with the last
  part, and a status report comes for the last part's reference only. ModemManager sends no application port (its `Data` is
  the user data alone): Android's data SMS (`sendDataMessage`) fail (`REQUEST_NOT_SUPPORTED`), as do national language shift
  tables and compressed text. A received data SMS reaches Android without its port. Received messages stay ModemManager's
  (the desktop's SMS app keeps or deletes them); one that comes while the world does not run reaches Android neither then
  nor later; one Android does not store (acknowledged as failed) is not offered again. No cell broadcasts, no SMS on the
  SIM, no SMSC of Android's (`getSmscAddress`, `setSmscAddress`), no IMS: they fail clearly. ModemManager asks polkit
  (`org.freedesktop.ModemManager1.Messaging`, by default the active session's user's).
- MMS: `MmsServiceBroker` runs as on a device with telephony (SystemServer: with the feature `android.hardware.telephony`),
  without AOSP's MMS app (`com.android.mms.service`), which sends and fetches MMS over the carrier's MMS network (mobile
  data, which the world does not have): an app's `sendMultimediaMessage` and `downloadMultimediaMessage` fail
  (`MMS_ERROR_UNSPECIFIED` after the broker's wait for that app); an MMS notification (WAP push) still reaches the default
  SMS app.
- The SMS role: no app holds it unless the user chooses it (`RoleManager`'s request
  dialog, Settings' default apps); AOSP makes the first app that qualifies the holder when there is no SMS app of the
  system's (`SmsRoleBehavior`), whose role then reads the device's identifiers and number without a permission
  (`packages/modules/Permission sms-role-without-fallback`). The role is there only with a modem (`isSmsCapable`): a world started without one
  ends the role and with it the user's choice, as AOSP ends a role that is no longer available (`RoleUserState.setRoleNames`).
- No mobile data of Android's own: the modem's data connection is the desktop's NetworkManager's, which reaches the world as a
  network of NetworkManager's; no `IRadioData`, no feature `telephony.data`.
- No cell information (cell numbers, neighbours), no network scan or manual network selection, no USSD, no SIM toolkit.

## A HAL of AHL's own on AOSP's interface: the fingerprint reader

On a device FingerprintService talks to the vendor's fingerprint HAL (`android.hardware.biometrics.fingerprint`,
`IFingerprint/default`), which runs the sensor in its trusted environment and keeps the enrolled prints. Here the reader is
the desktop's: fprintd runs it (`net.reactivated.Fprint` on the system bus) and keeps the prints the user enrolled at the
desktop. AOSP's example HAL makes up its sensor (sysprops, the virtual HAL); AHL's fingerprint HAL is its own implementation
of the interface (`hal/fingerprint`, bionic, a sandbox of its own):

| On a device | In AHL |
|---|---|
| the vendor's HAL on its sensor | `android.hardware.biometrics.fingerprint-service.ahl` (`IFingerprint` V4): one sensor (REAR: a reader of its own, WEAK, up to 10 fingers), `authenticate`, `enumerateEnrollments`, the lockout, the authenticator id |
| the sensor itself | the fingerprint helper `ahl_fprint` (glibc, `native/fprint.c`) outside the HAL's sandbox, which starts the HAL with a socket (`ahl_fprint.h`): fprintd's default device, its fingers of the desktop's user (fprintd's finger number is the enrollment id), a verification of any enrolled finger with the device claimed (`Device.Claim`, `VerifyStart any`) until a match, a cancel or the lockout, then released |
| the user enrolls in Settings, Android keeps the list (FingerprintUtils) | the fingers are enrolled at the desktop: the framework takes the HAL's enrollments (frameworks/base fingerprints-enrolled-by-the-host, `config_fingerprintHalOwnsEnrollments` in the product's overlay), at the sensor's registration and at each internal cleanup; `enroll` is refused with the product's vendor message (`fingerprint_error_vendor`: set up at the desktop); `removeEnrollments` is answered, nothing is removed at fprintd |
| a device has a sensor: the feature | `android.hardware.fingerprint` when fprintd has a device at the world's start (`device-world.sh`; the bus starts fprintd); without fprintd, a device or (Flatpak) the right `--system-talk-name=net.reactivated.Fprint` none, and FingerprintService does not start |

Named deviations and limits:

- A finger enrolled or removed at the desktop reaches Android at the next internal cleanup (the world's next start, the HAL's
  next connection); a finger removed so is removed from Android's list as AOSP removes a dangling one (with AOSP's
  notification that fingerprints were removed). A finger removed in Android's settings comes back at that time.
- fprintd verifies "any" finger and does not say which one matched where the device identifies: the HAL reports the finger
  fprintd selected, else the first enrolled one.
- The authentication token has no valid MAC (the HAL has no part in the shared secret of KeyMint and the gatekeeper HAL)
  and no secure user id: keys bound to the user's authentication never take it. BiometricPrompt and FingerprintManager with a CryptoObject are a named limit;
  without one they work.
- The sensor is WEAK (class 2), not STRONG: the match is made on the host (fprintd),
  not in a trusted environment, and its token proves nothing to keystore. So, as on a device whose sensor is weak,
  `BiometricManager.canAuthenticate(BIOMETRIC_STRONG)` is `BIOMETRIC_ERROR_HW_NOT_PRESENT` (12), a BiometricPrompt that
  allows only `BIOMETRIC_STRONG` (and every one with a CryptoObject) ends at once with that error, `BIOMETRIC_WEAK` (and
  the old `canAuthenticate()`) is 0; FingerprintManager without a CryptoObject is not concerned. A successful
  BiometricPrompt gives keystore no token (AuthSession drops it for a weak sensor) and resets no other sensor's lockout.
- While Android verifies, the device is claimed: the desktop cannot use the reader meanwhile (its lock screen, pam_fprintd);
  a device the desktop holds is unavailable for Android (`HW_UNAVAILABLE`), as is a reader that is gone or an fprintd that
  ends while verifying.
- The lockout is the HAL's (AOSP's interface): 5 failures in a row lock out for 30 s, 20 until `resetLockout` (whose token's MAC
  is not checked); it lasts as long as the HAL process (the world). Because the sensor is weak, the framework keeps it longer:
  AOSP ends a weak sensor's lockout only with a strong authentication (`AuthSessionCoordinator.resetLockoutFor` ignores the
  HAL's end of it for a weak sensor; the screen lock's credential ends it, below). Without a screen lock, after 5 failures
  FingerprintManager and BiometricPrompt get the lockout (7) until the world's next start, while
  `canAuthenticate(BIOMETRIC_WEAK)` says 0 again once the HAL's 30 s are over.
- Android's user 0 is the desktop's user; other users have no fingers (no multiuser).
- BiometricPrompt's dialog (SystemUI's AuthController on a device) is an Android dialog
  in a window of its own on the desktop: AhlDesktopFiles' `DesktopBiometricPrompt`, which the broker's status bar
  (`DesktopStatusBar`) starts for BiometricService. It has AOSP's texts (the app's title, subtitle, description and negative
  button, else Cancel; "Touch the fingerprint sensor", "Not recognized", the fingerprint service's errors) and starts the
  sensor when it shows, as AuthController; its negative button, Cancel, Back, a tap outside and the desktop closing its
  window end the prompt as on a device. With a screen lock it has the device credential's view (PIN, password or pattern,
  below). Not there: the app's logo and content view, the animations.

## No HAL at all: Bluetooth (a named exception)

AOSP's Bluetooth HALs are at the controller (HCI). On a desktop Linux has the adapter: the desktop's BlueZ runs it, with the
desktop's devices, keys and pairing dialogs, and an Android stack on the same controller would take all of that away. So
there is no HAL here. `BluetoothManagerService` and `framework-bluetooth` are AOSP's, unchanged; in the place of AOSP's
Bluetooth app they bind AHL's stack app (`vendor/ahl/bluetooth`), which is Android's view of the desktop's BlueZ:

| A device | Here |
|---|---|
| the Bluetooth app with its native stack on the HCI HAL | the stack app implements the app's binders (`IAdapter`, `IBluetooth`, `IBluetoothGatt`, `IBluetoothScan`, `IBluetoothAdvertise`, `IBluetoothSocketManager`); the checks of a caller are the Bluetooth app's own source (`Utils.java`) |
| the stack talks to the controller | the stack app talks to the service `ahl.bluetooth` (`hal/bluetooth`, bionic, a sandbox of its own, for the Bluetooth uid alone), which the Bluetooth helper `ahl_bluetooth` (glibc, `native/bluetooth.c`) starts with a socket; the helper is the one process on `org.bluez` (protocol and the helper's rules towards the desktop: `hal/bluetooth/ahl_bluetooth.h`) |
| Bluetooth is a feature of the device | the features `bluetooth` and `bluetooth_le` on every desktop (`PRODUCT_COPY_FILES`), also without an adapter: **a named deviation** (below); Android's "on" follows the desktop's switch and never switches the adapter off |
| the stack pairs and keeps the keys | BlueZ pairs, the desktop's agent asks the user; an app removes only a pairing this world made |
| the stack keeps what Android stores of a device (`BluetoothDevice.setMetadata`) | the stack app keeps it, in a file of its data, until the device's pairing goes |
| the stack runs the audio profiles and a Bluetooth audio HAL carries the sound | the sound is the desktop's (below) |

### Bluetooth audio

A headset's sound belongs to the desktop: BlueZ connects it, the desktop's sound server (PipeWire) holds the transport,
picks the profile (A2DP or the call profile) and the default device. Android's sound reaches the headset as all sound of
the world does, as streams of the audio HAL at the sound server; there is no Bluetooth audio provider
(`hal/audio/BluetoothAudio.cpp`) and no second way for the sound. Android only sees the headset:

- The profiles A2DP and Headset are a state in the stack app (`AudioProfiles.java`), read from BlueZ: a device is connected
  in A2DP while BlueZ has a media transport for it whose end here is the source (`org.bluez.MediaTransport1`: the stream
  is configured with the sound server), and it plays while that transport is active; a device is connected in Headset
  while BlueZ has a link with it and it names the Hands-Free or Headset service. The profiles' proxies
  (`BluetoothA2dp`, `BluetoothHeadset`), their broadcasts and `getProfileConnectionState` follow that.
- The audio device: the stack app tells AudioService the A2DP device as AOSP's Bluetooth app does
  (`AudioManager.handleBluetoothActiveDeviceChanged`, and `getActiveDevices` when AudioService asks). AudioService and the
  audio policy do the rest unchanged: `AudioManager.getDevices` has a `TYPE_BLUETOOTH_A2DP` device with the headset's
  name, `AUDIO_BECOMING_NOISY` is sent when it goes. Its port is one of the primary module
  (`data/primary_audio_policy_configuration.xml`), as the USB and HDMI devices' ports.
- Where the sound plays is the desktop's choice alone. Android's audio policy routes to the A2DP device by its own rules,
  and an app may prefer it or another device for a track; the stream stays one stream at the sound server, which plays it
  where the desktop says (its default sink, or where the user moved the app in the desktop's mixer). Nothing an app asks
  for changes the headset's profile, the desktop's default device or a stream's target.

What BlueZ's D-Bus interface has no counterpart for fails as Android's interfaces say a failure (an `IOException`, `false`,
an error status or the failure callback), never silently:

- sockets: L2CAP and LE connection-oriented channels, an RFCOMM channel by its number (RFCOMM is by a service's UUID alone:
  BlueZ's `Profile1`), any offload; the SDP search of an app; a UUID has one server socket in the world, and BlueZ goes on
  listening for a closed server socket until the last connection it gave has ended (it closes a profile's connections with
  the profile);
- GATT client: the PHY, connection parameters, the RSSI of a link, subrating, reliable writes over several characteristics,
  signed writes, a refresh of the cache; pairing with a device BlueZ has never seen;
- GATT server: a service that includes another; a server's own connection to a device BlueZ has never seen (to one it
  knows BlueZ connects; cancelled, a link the world did not make stays); whether a write asked for a
  response (every write does) and prepared writes (BlueZ puts them together); which of notifications and indications a
  device asked for (BlueZ sends what the device subscribed to, and none to a device that has not subscribed);
- advertising: periodic advertising, a set's own address (its type, reading it), directed and anonymous advertising, a
  number of advertising events, a GATT server of a set's own; interval and tx power are BlueZ's to take; a scan response
  holds each kind of data once; no advertising at all without the adapter's role peripheral;
- a device's alias (`BluetoothDevice.setAlias`) is the desktop's: refused after AOSP's checks, also for an app with a
  companion device association, which on a device may set it (a named rejection);
- the adapter: its name, its visibility and its settings are the desktop's (read only); switching: Android's Bluetooth
  "off" ends the world's session with BlueZ and never switches the desktop's adapter off, "on" switches it on (the
  dialog of `ACTION_REQUEST_ENABLE`, or an app of a target SDK before 33 as on a device); no HCI (vendor commands, a
  link's handle), no out-of-band pairing data; PIN, passkey and confirmation of a pairing never come from an app
  (`setPin` and its like are false: pairing is with the desktop's dialog);
- audio: Android connects and disconnects no audio profile, chooses no active device and no codec, and sets no volume of
  the headset (`connect`, `setActiveDevice`, `setConnectionPolicy`, the codec and buffer settings and the absolute volume
  of the profiles fail or do nothing); no SCO audio of Android's: `startBluetoothSco` ends at once with the state
  disconnected and there is no `TYPE_BLUETOOTH_SCO` device (a call's sound goes to the desktop's default devices, and the
  desktop switches a headset to its call profile by its own rules); a headset is an A2DP device for Android while BlueZ
  has its A2DP transport, also while the desktop uses it in its call profile or not at all; a headset with the call
  profile alone or with LE Audio is no Bluetooth audio device for Android (it is the desktop's default device like any
  other); the codec named for the device is SBC whatever the sound server uses; Headset's "connected" is the device's
  link and its services, BlueZ shows no state of that profile;
- profiles: no proxy of any other profile (`getProfileProxy` never connects): A2DP sink, AVRCP controller, HID host and
  device (input devices are the desktop's), MAP, PAN, PBAP, SAP, OPP, hearing aids and LE Audio.

A named deviation of the stack app: it has no access to the property service; in the sandbox of the
system's packages only the processes of the uids radio and system set properties (ahl_property_area). On a device the Bluetooth app invalidates the caches of `framework-bluetooth` (`IpcDataCache`, the properties
`cache_key.bluetooth.*`) through properties when its state changes; here those properties stay unchanged, the caches of the
apps are never valid, and every query of the adapter's state goes to the stack app. The answers are the same, only slower;
the property service's boundary stays as it is.

### Bluetooth without an adapter (a deliberate deviation from a device)

A device without Bluetooth has neither feature nor `BluetoothAdapter`. Here the features are the product's on every desktop,
as Wi-Fi's: Google Play implies `android.hardware.bluetooth` (and `bluetooth_le`) from an app's Bluetooth
permissions and offers such apps no device without it (100 apps of the corpus lack `bluetooth`, 8 `bluetooth_le`);
apps written for phones take Bluetooth for granted. A desktop without an adapter at the world's start (no adapter of BlueZ, no
bluetoothd, no system bus, or in a Flatpak no right to talk to `org.bluez`) is a device whose Bluetooth is off and cannot be
switched on:

| A device | Here, without an adapter |
|---|---|
| `BluetoothAdapter.getDefaultAdapter()` null, no `bluetooth_manager` | the adapter there, `STATE_OFF`, `isEnabled()` false; `BluetoothManagerService` (unchanged) runs and never binds the stack app |
| an app, the shell or Settings switches Bluetooth on | refused before any state change, as on a managed device: the broker sets AOSP's user restriction `DISALLOW_BLUETOOTH` of the system user at a start without an adapter (cleared at a start with one); `BluetoothManagerService` checks it before any start (its boot phase, `enable`, `enableBle`: false). No `BLE_TURNING_ON`, no restart of a stack that only reports OFF, no loop. Settings shows Bluetooth as restricted |
| an adapter plugged in | there with the world's next start (as before) |

Expected CTS consequences (not run): with the features the Bluetooth tests are applicable on a desktop without an adapter.
`CtsBluetoothTestCases` and the Bluetooth parts of other modules that switch Bluetooth on (`BluetoothAdapter.enable`, the shell's
`cmd bluetooth_manager enable`) or need it on fail there or are skipped by their own checks (`assumeTrue` of an adapter that is
on); `SystemFeaturesTest.testBluetoothFeature` holds (the adapter is there). None is relabelled "not applicable":
"deliberately not supported" where they switch Bluetooth on without an adapter, "technically open" otherwise. With an adapter
nothing changes. Tests: part `bt` (worlds b and b2: no BlueZ, bluetoothd without an adapter), the Flatpak's case `bt`.

Two limits of the boundary to the desktop that BlueZ gives no means to close:

- A pairing this world made, which the desktop removes and makes anew while no world runs, still counts as the world's:
  an app could remove that pairing of the desktop. While a world runs the helper sees the removal and forgets the pairing.
- A link this world made is closed with the world's last use of it, also when the desktop has come to use the same link
  meanwhile (BlueZ does not count the users of a device's link). A link the desktop made is never closed by the world.

## The microphone: on every desktop (a deliberate deviation from a device)

The audio HAL's input streams record the desktop's default source at its sound server (PipeWire), where the desktop says.
The feature `android.hardware.microphone` is the product's on every desktop (`ahl_desktop.xml`, as AOSP's PC device declares
it): Google Play implies it from `RECORD_AUDIO` (99 apps of the corpus lack it). A desktop without a source (no
microphone, no `Audio/Source` node at the sound server) is a device whose microphone hears nothing: a record stream there
records silence at its own rate (`native/audio_pipewire.c`, the stream not linked and no source to link it to), not an error; a
source that comes is linked by the desktop's session manager and its sound follows in the same stream. Without a sound server
at all the input stream fails as before (as an audio HAL without its card).

Expected CTS consequences (not run): tests that record and check the signal (level, frequency, glitches of a real microphone;
`CtsMediaAudioTestCases`' `AudioRecordTest` checks of the signal, `CtsVoiceInteractionTestCases`, the microphone parts of
`CtsMediaV2TestCases`) fail on a desktop without a microphone, as on a device whose microphone hears silence; tests of the API
(states, buffers, timestamps) hold. "Technically open", none relabelled. Tests: part `sys` (a source, then none).

## Audio effects: no pre-processing (a named limit)

The effects are AOSP's reference effects HAL with its software effects (`data/ahl_audio_effect_hal.rc`), configured by
`data/audio_effects_config.xml`: AOSP's example configuration without its pre-processing (echo canceller, noise suppressor,
gain control of `libpreprocessingaidl`). No effect of AHL's own.

- Echo canceller: it needs the sound that plays as its reference; on a device the audio HAL or its DSP gives it. Here the
  desktop's sound server mixes what plays (the world's streams and the desktop's own), and the audio HAL has no such
  reference; AOSP's canceller would take the recording itself as its far end.
- Noise suppressor, gain control: AudioFlinger hands a record's pre-processing to the audio HAL's input stream
  (`IStreamCommon.addEffect`), which runs none (AOSP's default `StreamCommonImpl::addEffect`: unsupported; logcat
  "EffectChain: Error when adding effect: -38"). Offered, they were switched on without any effect on the recording.

So `AcousticEchoCanceler`, `NoiseSuppressor` and `AutomaticGainControl` are not available (`isAvailable()` false, `create`
gives null), as on a device without them, and VOICE_COMMUNICATION records without pre-processing. Apps that process the
sound themselves (WebRTC in the app) are unaffected; an echo canceller of the desktop's sound server (PipeWire's
echo-cancel module, if the user loads one) works below the world. Part `sys` checks it.

## No HAL at all: Wi-Fi (a deliberate deviation from a device)

AOSP's Wi-Fi stack runs the radio itself (wificond, wpa_supplicant, the Wi-Fi HAL). On a desktop NetworkManager runs it, so
there is no HAL: `WifiService` is AOSP's with one patch (`packages/modules/Wifi wifi-run-by-another-system`, externally managed Wi-Fi), which the
broker's `ahl.HostWifi` tells NetworkManager's state, connection, scans and saved networks.

| A device | Here |
|---|---|
| `android.hardware.wifi` where the device has Wi-Fi | on every desktop (`PRODUCT_COPY_FILES`), also without a Wi-Fi device: **the named deviation**. A desktop without one is a device whose Wi-Fi is off. Reason: Google Play implies the feature from `ACCESS_WIFI_STATE` and `CHANGE_WIFI_STATE` and offers such apps no device without it (JW Library: Play answers the world's profile without the feature with no version, with it with the app); apps written for phones take Wi-Fi for granted |
| Wi-Fi on or off: the user's switch | NetworkManager's radio and its Wi-Fi devices: enabled while the radio is on and it runs a Wi-Fi device, else disabled; without NetworkManager a wireless interface that is up |
| without a Wi-Fi device | `WifiManager` there, state disabled, no connection or DHCP info, no scan results, an app's scan refused, no saved networks (NetworkManager's saved Wi-Fi connections are no networks of a device without Wi-Fi) |
| an app or Settings switches Wi-Fi | refused, as on a managed device: the user restrictions `DISALLOW_CHANGE_WIFI_STATE`, `DISALLOW_CONFIG_WIFI`, `DISALLOW_ADD_WIFI_CONFIG`; without a device it stays off |

Expected CTS consequences (the feature makes the Wi-Fi tests applicable on a desktop without a Wi-Fi device): `CtsWifiTestCases`
and the Wi-Fi parts of `CtsNetTestCases` that need a connection, scans, `setWifiEnabled` of the shell or saved networks fail
there or are skipped by their own checks (`assumeTrue` of a connected Wi-Fi); none is relabelled "not applicable".
They are "deliberately not supported" where they switch Wi-Fi (as `data/cts-exceptions.txt` names it), "technically
open" otherwise. Tests: parts `wifi` (a desktop without a Wi-Fi device: off), `sysnet`, `net2` (with one), `contract` (the feature).

## NFC: the desktop's contactless smart card reader (NFC/pcscd)

AOSP's NFC app (`NfcNciApex` in the APEX com.android.nfcservices, with its NCI stack) runs unchanged but for one line
(packages/modules/Nfc no-card-emulation: enabling NFC on a device without card emulation). Below it is AHL's own NFC HAL (`hal/nfc`, `INfc/default` V2):
the interface carries NCI packets, so the HAL is the controller's side of NCI 2.0 as far as a reader needs it (reset, polling, one tag at
a time, data, deactivation). The other seam of AOSP, the app's `DeviceHost`, would have meant to write NDEF detection, reading, writing and
formatting of every tag type anew, which AOSP's stack does over a HAL.

| On a device | In AHL |
|---|---|
| the features `android.hardware.nfc` and `nfc.any`, the persistent NFC app | with a contactless reader of pcscd's at the world's start (`ahl_nfc` without arguments, `device-world.sh`); without one neither (the app hidden, the HAL not declared, `NfcAdapter` null). A reader that comes later is there with the next start; one that was there may go and come |
| the NFC controller | the NFC HAL and its helper `ahl_nfc` (glibc, `native/nfc.c`: PC/SC through pcsc-lite's client library) outside the HAL's sandbox, the only process that talks to pcscd. Flatpak right: `--socket=pcsc`; no app's sandbox has the socket |
| the controller polls while the screen is on and unlocked | also only while an app's window is shown (`ahl.HostNfc`, property `ahl.nfc.poll`): the reader is the desktop's too. Otherwise no connection to pcscd at all; with one, cards are shared (`SCARD_SHARE_SHARED`), and one another program holds alone is tried again |
| which readers are NFC | PC/SC does not tell. By the card on it (the ATR's form for contactless cards, PC/SC part 3), else by the reader's name; a reader with another card in it is none (security keys) |
| type A and B ISO-DEP | APDUs (short ones); commands of the class FF, which are the reader's, are answered 6E00 and never sent |
| type 2, MIFARE Classic, ISO 15693 | PC/SC part 3's commands for storage cards (read, write, load key, authenticate); any other command as a transparent exchange (PC/SC part 3 amendment 1, or a PN532's on an ACR122U), a timeout where the reader has none |

Limits: no card emulation, secure element or payment (none of their features), no FeliCa and type 1 tags, no extended APDUs, no raw frames
below ISO-DEP (NfcA/NfcB on such a card), no value blocks of MIFARE Classic, ATQA and SAK of an ISO-DEP card as such cards have them (PC/SC
does not tell), one reader at a time. Test: the part `nfc` (virtual readers, tools/test-pcscd.sh).

## No HAL at all: USB host devices

AOSP's `UsbHostManager` finds devices itself in `/dev/bus/usb` (libusbhost) and opens them in the system process; AOSP's USB
HAL (`IUsb`) is about the device's own ports, not about devices on them. In the Flatpak the world has no `/dev/bus/usb`: the
desktop gives USB devices through its USB portal (`org.freedesktop.portal.Usb`), each device only after its user's yes in the
desktop's dialog. So there is no HAL; `UsbService` is AOSP's with one patch (`frameworks/base usb-devices-of-a-portal`): its `UsbHostManager`
has its devices from a `UsbHostManager.Portal`, the broker's `ahl.HostUsb` on the portal (over the desktop bridge).

| A device | Here |
|---|---|
| USB host is a feature of the device | `android.hardware.usb.host` and `UsbService` when the portal had a device at the world's start (`device-world.sh`) |
| the system reads every device's descriptors at once | before the user's yes the portal tells vendor, product, names, version and serial number, no class and no configurations: the app's list has the device without them; with the yes it has its descriptors |
| AOSP leaves hubs and HID boot devices (keyboard, mouse) out by their class | hubs: the devices the portal names as another's parent and those without a parent (root hubs; the manifest's `--usb=all` makes every device enumerable); an empty external hub and a HID boot device only once their descriptors are known: after the user's yes the device is refused, detached and released at the portal |
| `requestPermission`: the system's dialog (`UsbPermissionActivity`) | the desktop's dialog (the portal's `AcquireDevices`), its answer the app's permission; `openDevice` of a device the app has Android's permission for but the user has not given yet asks the desktop first |
| `openDevice`: the system opens the device | the portal's descriptor of it (writable where the desktop gives the user the device, else read only: descriptors, no transfers) |
| the names of configurations and interfaces from the device's strings | none: the system cannot ask the device through its address; the device's names are the portal's |
| USB audio and MIDI devices through the kernel's ALSA | not through Android: the desktop's PipeWire has the sound devices |

Natively (not in a Flatpak) the portal lets a program of the host enumerate every device (xdg-desktop-portal 1.22.1,
`xdp-app-info-host.c`: "all"), so the native world has the same USB as the Flatpak; the earlier choice of no USB natively rested on a
wrong reading of the portal and names no limit. Not tested: transfers (`tests/smoke/usb.sh` has a fake portal whose descriptor is a file of descriptors);
they need a real device (the hardware run with the owner).


## No HAL at all: the touch screen

The desktop's touch screen is its seat's `wl_touch`: the composer's bridge hands its points to the EventHub source (the world's touch screen "AHL Wayland touch screen" while the seat has touch.

| A device | Here |
|---|---|
| `android.hardware.touchscreen` where the device has one | where the desktop's seat has touch when the world starts (`device-world.sh`: the seat helper `native/seat.c`, `ahl_seat`), as the sensors' features; a touch screen that comes later is there for the apps, its feature with the next start |
| `.multitouch`, `.multitouch.distinct`, `.multitouch.jazzhand` by the screen's points | none: `wl_touch` does not say how many points the screen has, and the kernel's devices are not the world's (no feature made up) |
| `android.hardware.faketouch` | on every desktop (the pointer drives the world's touch screen device) |

Mutter gives its seat touch only with the first touch of its session (KWin while a touch device is there): a GNOME session
whose touch screen has not been touched yet starts the world without the feature (part touchmutter).

## No HAL at all: an app's own log

| A device | Here |
|---|---|
| an app's `logcat` reads logd's `logdr`; logd gives a reader without log credentials only the entries of its uid | logd knows every process of the world by the desktop user's uid; each app sandbox has a `logdr` of its own, served by the broker (`ahl.LogReaders`), which hands on logd's entries of the reader's uid only (whose an entry is: the process the system zygote forked for that uid, or one that descends from it), with the pids, tids and uid the app knows; no logd patch |
| a reader with log credentials (uid root, system, log, or `READ_LOGS`) reads every entry | the same below the first app uid (the system's packages); an app's uid with `READ_LOGS` reads its own entries: a device asks the user first (LogcatManagerService), here **a named deviation**, as if the user declined |
| `logcat -c`, `-g`, `-S` (logd's control socket) | none in an app's sandbox (its `logcat -c` clears nothing) |

## An app's sandbox in a Flatpak: no /usr

A portal sub-sandbox always has the Flatpak runtime's `/usr` (its programs and libraries; `/lib`, `/lib64`, `/sbin` link into
it), which no option of Flatpak leaves out. The zygote's Landlock layer (`broker/jni/seal.h`, `seal_sys_view`) gives an app no
right below it: listing, reading and running a program of it are refused (EACCES, a program 126), natively it is not there
(ENOENT, 127; part pidns and the Flatpak case pidns). No exception is needed: an app's code, fonts (`/system/fonts`), graphics
(Venus, `/vendor`) and linker are the device world's (Flatpak cases web, win, arm64win and starter). Named limits: `stat`,
`access` and `readlink` of a name in `/usr` are not covered (Landlock has no right for them); without Landlock ABI 2 an app
reaches `/usr` as before. `/run/host/fonts` (the host's fonts, SF1) stays, as before.

## The machine's name

init sets the host name `localhost` (`init.rc`), and SELinux closes `/proc/sys/kernel/hostname` to apps. Natively every sandbox of
the world has a UTS namespace with that name (`ahl`, `box.sh`). Flatpak has no such option and its seccomp filter allows no
namespace, so libc's `uname`, `gethostname` and `getdomainname` answer as Android (`broker/jni/hostname_device.c`, in every
process of the device world; also for translated arm64 code), and opening the file is refused (`storage_device.c`).

- **Named deviation**, in a Flatpak only: the `uname` system call made without libc, and the file opened by one, give the desktop's name.
- The desktop's name on purpose: the Bluetooth adapter's (BlueZ's alias, usually the machine's name, which nearby devices see
  too; an app needs `BLUETOOTH_CONNECT`), and a recording's filter, which takes it out (`HOSTNAME`, `ahl.Recording`).

## A descriptor handed over read only: the reader

| A device | Here |
|---|---|
| a read-only descriptor of another app's file (MediaStore `"r"`, a FileProvider, SAF) cannot be opened again for writing by `/proc/self/fd/N`, nor its mode, times or xattrs changed: the file is another uid's (DAC, SELinux), or FUSE asks MediaProvider again | every process of the world has the desktop user's uid, so the file is the receiver's own to the kernel. The broker hands such a descriptor to an app of another uid group only as the **reader's** descriptor of the same file (`box.sh reader`, `broker/jni/reader.c`: a sub-sandbox whose views of the shared storage, the desktop's folders in it, the apps' data, the registry and the device world are read only; no network, no app code), whose mount refuses every change (EROFS); or, where the reader has no view (a file of the broker's `/data`, a deleted file), as a private copy sealed for writing (a memfd up to 64 MiB, above a file of the copies' directory the reader opens). Never the original: where neither works, the transaction or reply fails |

The rule is at the one place where the broker writes descriptors for a session (`frameworks/native rpc-descriptor-filter`, the filter in
`aosp/vendor/ahl/rpc/RpcLoader.cpp`): a regular file opened read only (or `O_PATH`) for a process of an app sandbox, whose sender
is not of its uid group (the caller of a forwarded call, the target of its reply; the broker's own descriptors count as
another's). Unchanged: descriptors opened for writing, those whose mount is read only already, memfds sealed for writing
(SharedMemory after `setProtect(PROT_READ)`), sockets, pipes, dma-bufs, fences, and descriptors for native services and the
system's packages. AHL decides nothing about who may read what: that was the sender's (MediaProvider's, the provider app's).
Checked by parts pidns (MediaStore, another app's provider), files (another app's picture, the desktop's), sysserv (the font
map, the reader serving) and the Flatpak case pidns, with one routine in the receiving app (`tests/apps/rofd`).

Named deviations: the descriptor's offset starts at 0 and `readlink` of it names the reader's view or `memfd:ahl-copy`; an app
cannot write through a read-only descriptor of its own media file either (a device's FUSE asks MediaProvider again); a copy
costs its size once, the reader some 10 to 30 µs per descriptor (another app's provider: 115 µs before, 146 µs with it). Not covered: pipes (their other end may be opened again), a
descriptor two apps with INTERNET pass each other over an abstract socket where the kernel's Landlock is older than ABI 6 (from
there on `seal_sys_view` keeps an app's connections to abstract sockets in its sandbox), a descriptor handed over for writing only.

## The shared storage's FUSE session over a socket

| A device | Here |
|---|---|
| vold mounts the emulated volume with FUSE (`/dev/fuse`) and hands the device descriptor to StorageManagerService (`IVoldMountCallback.onVolumeChecking`), which starts MediaProvider's FUSE daemon on it; the kernel speaks FUSE on the other end | no `/dev/fuse` and no mount in a sandbox: the vold stand-in (`ahl.StandIns.Vold`) hands over one end of a SEQPACKET socket pair; the daemon serves it with libfuse's custom I/O (`packages/providers/MediaProvider fuse-over-a-socket`: read and writev, no splice, the passthrough descriptor with the OPEN or CREATE reply as SCM_RIGHTS). The stand-in keeps the kernel's end until the unmount and sends INIT as a mount does. The system's packages' sandbox shows the volume's lower file system at `/data/media` too (natively a bind, in a Flatpak a link that `libahl_d_path` names as a mount point), where the daemon and MediaProvider's database backup (xattrs of `/data/media/USER`, `.transforms/recovery`) use it. MediaProvider's decisions and file operations are unchanged |

Since the volume is mounted with a session, StorageManagerService tells MediaProvider its states and MediaProvider scans
the volume once it is mounted, as on a device. The broker's INIT offers Android's passthrough and the
daemon agrees (`persist.sys.fuse.passthrough.enable`); MediaProvider then opens every file of a ContentResolver open through
`/mnt/user/USER/emulated` (below).

## The shared storage by path: the broker in the kernel's role, the service ahl.storage

| A device | Here |
|---|---|
| the kernel's FUSE client: an app's path call goes to the daemon with the caller's uid and pid in the header; dentries and attributes cached as long as the daemon's replies say, each lookup counted until its FORGET, invalidated by the daemon's notifications | the broker's FUSE client (`ahl.Fuse`) on the kernel's end: INIT (7.39, Android's passthrough), the dentry and inode cache with the daemon's valid times, BATCH_FORGET when an entry is dropped (the daemon's `notify_inval_entry`/`delete`, an unlink or rename, the least used above 8192 nodes), READ at most 128 KiB (the socket's send buffer), 30 s per request (then EIO, a late reply given back); the daemon's end closing fails every call with ENOTCONN until StorageManagerService mounts the volume anew (a new session) |
| an app calls the C library, the kernel walks the path | no mount in an app's sandbox: the service `ahl.storage` (stable AIDL `aosp/vendor/ahl/storage`, `ahl.Storage`): stat, access, list, open, mkdir, unlink, rmdir, rename, truncate, utimens, statfs, chmod (version 2: SETATTR with the mode, which the daemon checks and keeps) by absolute path below `/storage/emulated`, the uid and pid from the caller's RPC session, never from an argument (MediaProvider's own `tid` for its `openWithFuse` alone); an isolated process does not find it; what is in `Android/data` and `Android/.uid-UID` (where box.sh keeps a uid's own directories in the volume) is ENOENT there (each sandbox's own binds, as vold's on a device), what is in `Android/obb` is the daemon's: another app's directory for an app that installs packages alone (a device: vold's `/mnt/installer`; here MediaProvider asks StorageManagerService's mount mode at every access, patch 0002), ENOENT for any other; `Android/data` and `Android/obb` themselves are the daemon's (MediaProvider refuses their listing, EACCES). Every decision and every file operation is MediaProvider's |
| `open` gives the file itself (passthrough) or a FUSE file | the daemon's descriptor of the lower file, with the reply (passthrough), reading, writing, `O_CREAT` (CREATE); where the daemon opened it `O_RDWR` without `O_APPEND` for the kernel's sake, the broker opens it again with the caller's flags, and asks the daemon for the attributes of a file opened for writing each time (written past it); a read-only one reaches an app as the reader's view of the file. Without a descriptor (MediaProvider redacts, e.g. GPS without `ACCESS_MEDIA_LOCATION`, or transcodes) a read-only open is copied over READ: a sealed memfd, above 64 MiB the reader's view of a file in the copies' directory; writing without one is EROFS. Without passthrough agreed writing is EROFS before the daemon is asked |
| an app's C library calls go to the kernel (`open`, `fopen`, the `stat`, `access`, directory, `mkdir`, `rename`, `unlink` and `rmdir` families, `realpath`, `statfs`/`statvfs`, `truncate`, `utimes`/`utimensat`, `chmod`, `readlink`, `chdir`/`fchdir`/`getcwd`), also those of the programs it runs; a directory has a descriptor (OPENDIR) for `fdopendir`, `fstat` and the `*at` calls | `libahl_d_storage` (`broker/jni/storage_device.c`, LD_PRELOAD of every app process after `libahl_d_appzygote` and before `libahl_d_path`, inherited by the programs it runs, and of the shell's) sends them for `/storage/emulated/0`, `/sdcard` and `/storage/self/primary` to `ahl.storage` (its stable AIDL by hand over libbinder_ndk), except `Android` and the own packages' `Android/data/PKG` and `Android/obb/PKG`, the sandbox' binds, and for the shell `Android/data` and `Android/obb` themselves (the volume's, as vold binds them with `MOUNT_MODE_EXTERNAL_ANDROID_WRITABLE`); before its constructor every call is the kernel's (an earlier preload's constructor: libbinder is not initialized yet); `Android/media` with the own directories in it is the daemon's, as on a device. A directory opened (`O_DIRECTORY`, `O_PATH`, or read only: the daemon's OPENDIR at the open) is a descriptor of the sandbox' skeleton that stands for it (`fdopendir`, `fstat`, the `*at` calls, `dup`, `fchdir`); `chdir` into the storage keeps the working directory in the process for relative paths and `getcwd`. Checked: nftw, fts with and without chdir, opendir+dirfd+fstatat, java.nio `Files.walk`/`Files.list`, toybox `ls` (part fuse). A listing's attributes are kept 1 s for `stat` (a gallery), dropped at any change made in the process. Compatibility, not a boundary: the sandbox shows no shared folder |
| MediaProvider opens a file it redacts or transcodes, and the picker's, through vold's FUSE mount `/mnt/user/USER/emulated` (`openWithFuse`); its daemon finds the open it waits for by the thread's id, and takes the mount's device id (`lstat`) | no mount: in the system's packages (`AHL_MNT_USER`) `libahl_d_storage` sends the calls on such a path to `ahl.storage` as `/storage/emulated/...`, `open` with the thread's id; the broker puts it into the header as the pid for MediaProvider's uid alone. `st_dev` of a path is the volume's lower file system, that of the descriptors an open gives (the daemon's `CheckFdAccess` takes them) |

Checked by part fuse (an app's uid at each stage: none, pictures, location, revoked, partial access, all, MANAGE and its
revocation, by hand and by path with Java's File API, the NDK's `fopen` and a program the app runs; writing and creating,
ContentResolver `"r"` redacted through `/mnt/user`; a forked child; a gallery of 1000 pictures; the daemon killed and the
volume mounted anew), parts files and pidns and the Flatpak case folders.

Named deviations: direct system calls, static programs and programs without the inherited LD_PRELOAD
find the sandbox' skeleton (ENOENT); a child forked without exec gets ENOENT (its parent's session); a directory's
descriptor is the skeleton's to a direct system call (`getdents64`) and after exec, `O_PATH` of a file is EOPNOTSUPP, a
working directory in the storage is the process' own (a program it runs starts in the kernel's); inotify/FileObserver
are not supported; a directory's stream is the listing at `opendir`; the shell's `Android` is the volume's, with the
hidden `.uid-UID` directories in it; another process' change may show in `stat` up to 1 s after a listing; arm64 code over the
bridge needs a hook in its system call layer; redacted files come as a copy (another inode in `fstat`), AppFuse's
proxies read only as a copy; `readlink(/proc/self/fd/N)` names the host's path; a metadata call costs some 30 µs over
`ahl.storage` (part fuse's notes) instead of the kernel's cache, a read-only open the reader's 9 µs more.

### CTS of the shared storage

CtsScopedStorageDeviceOnlyTest, CtsScopedStorageGeneralTest, CtsScopedStorageRedactUriTest and
CtsMediaProviderTestCases. Their known failures (`data/cts-exceptions.txt`) are these named deviations:

| A device | Here | Tests |
|---|---|---|
| the emulated volume's lower file system is casefolded (ext4/f2fs `+F` on `/data/media`): names differ in case only once | the desktop's file system, case-sensitive | ScopedStorageDeviceTest#testCreateUpperCaseDeleteLowerCase, #testCreateLowerCaseDeleteUpperCase, #testCreateMixedCaseDeleteDifferentMixedCase, #testCacheConsistencyForCaseInsensitivity, #testInsertDefaultPrimaryCaseInsensitiveCheck, #testAndroidDataObbDoesNotForgetMount; MediaStore_FilesTest#testCaseSensitivity |
| a ContentResolver descriptor with passthrough is a FUSE file (`readlink` of `/proc/self/fd/N`: `/mnt/user/...`) | no FUSE mount: the daemon's descriptor of the lower file (`/storage/emulated/...`) | ScopedStorageDeviceTest#testOpenContentResolverFirstWriteFilePath, #testOpenContentResolverFirstWriteContentResolver, #testOpenFilePathFirstWriteFilePath, #testOpenFilePathFirstWriteContentResolver, #testOpenContentResolverWriteOnly, #testOpenContentResolverDup |
| without fuse-bpf an app can probe another app's `Android/data/PKG` and `Android/obb/PKG` (`ro.fuse.bpf.is_running` unset) | each sandbox has its own alone, as with fuse-bpf; the property stays unset, since the daemon would then take its BPF path | ScopedStorageDeviceTest#testCantProbeOtherAppsExternalDirs |
| a transcoded file (HEVC for an app without it) is a FUSE file: transcoded at the first read, written through the daemon, known again by its descriptor | transcoded at `open`, which gives a read-only copy: the same bytes, no write (EROFS), no way back to the original by the descriptor | CtsMediaProviderTranscodeTests' TranscodeTest: 13 tests, most measure how long the first read takes |

Picking media (ACTION_PICK): pictures and videos in Gallery2, which has no other part here (no icon, no VIEW), with its action
bar also without a touchscreen; audio with AhlDesktopFiles' `AudioPicker`, since AOSP's MusicPicker is an empty placeholder:
the file picker (DocumentsUI), its answer handed to the app as MediaStore's audio item with a read grant.

## Windows as on a desktop of Android, sound per app

- A window's place and size belong together and come from the desktop where it keeps them (xdg-session-management, KWin): the
  next window opens as the session has it, before its first frame, and the app's size in AHL Settings follows each window
  (`State::keepSize`, `ahl.DesktopTasks.kept`). A size chosen in AHL Settings goes the other way, into the session, with the
  next window. Without such a session (Mutter, or the place not to be remembered) only the size is kept. Android's own memory of
  the bounds of each activity's last window (LaunchParamsPersister), which it gives a task again with every activity started
  into it, is cleared with each window (`IActivityTaskManager.clearLaunchParamsForPackages`).
- An app that is not resizable (resizeableActivity false, a fixed orientation: a game as Unity builds one) is a window of the
  desktop. AOSP's freeform launch maximizes such an app when its orientation is the display's (TaskLaunchParamsModifier
  "unresizable-forced-maximize"); `ahl.DesktopTasks` moves it into a window as AOSP 16's desktop windowing does
  (freeform, 75 % of the display). Sized by the user, WindowManager keeps the app's own size and scales it into the window,
  letterboxed (size compatibility mode); the input follows the scale. `config_supportsNonResizableMultiWindow` 1: also on
  a display under 600 dp. Started again, such an app gets the size its window had last as its own (no scaling): the task has it before the app's first frame. Between the world's bars a scaled app
  begins right below the caption and ends at the navigation bar: WindowManager gives a scaled app the bars' insets in its
  own pixels (the caption covered the top of a smaller game; with the app below the caption they left a band),
  so while the task's size is not the app's own, the task's app bounds lie between the bars, as WMShell's caption of such
  an app (`shouldExcludeCaptionFromAppBounds`, there for apps before SDK 35), and the bars' insets are not the app's
  (`ahl.WindowBar.fit`). At its own size the app bounds stay the task's and the insets keep the app between
  the bars, not scaled (an app of SDK 35 and later takes the task's bounds as its size).
  Floating (not maximized, tiled or fullscreen) the window keeps the app's aspect ratio: the bridge answers the desktop's
  configure with the largest size within it at which the scaled app fills the window between the bars, or the app's own
  size where that is larger (xdg-shell lets a floating window take less than asked, as mpv's keepaspect; the broker's
  "aspect", from WindowManager's aspect ratio of the app's size compatibility). A game that runs only across stays across,
  no band beside it, and the size remembered is across. Maximized, tiled or
  fullscreen the desktop's size stays and the app is scaled into it with a black band beside it (WindowManager's own
  letterbox: aconfig flag `app_compat_refactoring` off, since no WMShell draws one). **Named limit:** dragging one
  edge outward does not enlarge the window (the other edge keeps the ratio): a corner does.
- Fullscreen: F11 in a window (the key is the desktop's) and the desktop's own (KWin's window menu). Android's immersive
  mode stays the app's.
- Per app (AHL Settings, App details "Window"): a phone's or a tablet's screen, upright or across (412 x 732 or
  1280 x 800 dp as ChromeOS' modes; a fixed size, a smaller density where the display has no room for it), fullscreen at the
  start, the size remembered (on by default), the place remembered under KDE (on by default). The place is the desktop's: xdg-session-management-v1 (KWin 6.8), asked for where XDG_CURRENT_DESKTOP names
  KDE. **Named limit:** not under GNOME: Mutter 51 restores more than the place (a window minimized when it closed comes
  minimized); there the desktop places a new window itself.
- The window bar of all apps is the desktop's by default ("system": KWin's decoration; Mutter has none, the world draws a
  caption in its style); "back" (the world's caption with Back) and "nav" are the user's choice (a choice made before stays).
- Each task is a window of its own, also where tasks overlap on Android's display: SurfaceFlinger covers a layer by the
  opaque layers of its own task only (frameworks/native layers-covered-by-their-own-task). A window under another one
  keeps drawing as a desktop program's (no more "covered = its last frame"), its caption stays, and a new app's task
  that lies behind larger windows on the display gets its window at once. Layers the desktop cannot compose are in
  SurfaceFlinger's one client target, where tasks lie over each other: a window's part of it is shown without the other
  windows' layers. **Named limit:** where such a layer covers one of its own, the window keeps its last pixels until it is uncovered,
  and through a translucent layer of the front window the one behind shows. Only a task Android itself hides (moved to the
  back, the home screen) keeps its last frame.
- An app that is not resizable scales up into a larger window too (frameworks/base size-compat-fills-a-freeform-window: AOSP does it in desktop mode only;
  AOSP's desktop mode itself changed the windows' first sizes and focus).
- Picture-in-picture (`android.software.picture_in_picture`; with PiP2 of the release the entry is the shell's:
  frameworks/base picture-in-picture-without-a-shell lets the fallback transition player move the activity to a pinned task): the pinned task at the display's bottom right as WMShell
  places it; under KWin a layer of the desktop above the windows (zwlr_layer_shell_v1), Android's controls drawn by
  `ahl.WindowBar` (the app's actions, close, the full window). **Named limit:** GNOME (Mutter) has no layers: there the
  window is a toplevel, above the others only with the user's "Always on Top" of its window menu.
- An app's window of no task that is neither focusable nor touchable (a screen filter): under KWin a layer above everything
 , never activated, no entry in the task bar; under Mutter the toplevel as before.
- Sound per app: each app's stream is a client of the sound server of its own, named as the app on the desktop
  (application.name: its desktop entry's name, application.id: its windows' app id, its icon's name), so the desktop's mixer
  lists and mutes it per app and Plasma's task manager puts it on the app's window (by the name; the portal app id and the pid
  do not tell the world's apps apart). Android's own volume stays. **Named limit (Flatpak):** PipeWire gives every client of
  the Flatpak the portal app id io.github.Jimbambuli.AHL (module-access); Plasma's task manager matches that id first, so
  AHL Settings' window (that app id) shows the sound of all apps as well; an app's window shows its own.

## Protected media: AOSP's ClearKey alone

`MediaDrm` and `MediaCas` find AOSP's ClearKey plugins, in the lazy HALs goldfish and AOSP's example have
(`android.hardware.drm-service-lazy.clearkey`, `android.hardware.cas-service.example-lazy`): `ahl.Hals` starts one when it is
first asked for (init's `disabled`), it ends without clients. No Widevine.

## The screen lock: AOSP's software gatekeeper

LockSettingsService's credentials (PIN, pattern, password) are AOSP's: gatekeeperd (`data/system-services.txt`) on AOSP's
non-secure gatekeeper HAL (`hardware/interfaces/gatekeeper/aidl/software`, the vendor APEX
`com.android.hardware.gatekeeper.nonsecure` as goldfish has it; its init service and VINTF fragments in vendor/etc for
`ahl.Hals`, `components/device.sh`). Its `ISharedSecret/gatekeeper` takes part in keystore2's shared secret with KeyMint, so
its authentication tokens are KeyMint's: keys bound to the user's authentication (`setUserAuthenticationRequired`, with a
time or for each use through BiometricPrompt) and to the unlocked device (`setUnlockedDeviceRequired`) work as on a device;
they need a screen lock, and removing it removes the keys bound to the user's authentication. The feature
`android.software.secure_lock_screen` (as AOSP's PC device) lets LockSettingsService take a credential.

The user is locked from the world's start until the credential is confirmed (direct boot; vold's stand-in knows of no
unlocked CE storage at the start, `ahl.StandIns.Vold`): only direct-boot-aware components run. The keyguard WindowManager
binds is AhlDesktopFiles' `DesktopKeyguard` (`config_keyguardComponent`; SystemUI's on a device): it shows while the
secured user is locked, its bouncer is Android's credential prompt (Settings' `ConfirmDeviceCredentialActivity` in a window
of its own, titled as its package, Desktop files), which the shell's start of an app asks for (`ahl.Shell.unlocked`: `dismissKeyguard`); the prompt takes
the launcher's activation token, the app's window comes from the prompt's. Cancelled, the start ends with "the device is
locked". BiometricPrompt with the device credential has the credential's view in `DesktopBiometricPrompt` (gatekeeper's
token for the operation, as SystemUI's CredentialInteractor). Test: part lock.

The desktop is the key (no PIN of Android, no login of its own, and still keys
bound to the lock and passkeys): when user 0 has no screen lock at a world's start, the broker sets one (`ahl.DesktopKey`),
a password nobody types: the HMAC-SHA256 of a random salt of the world (`/data/system/ahl_desktop_key`) under the secret the
desktop's keyring keeps for AHL, which xdg-desktop-portal's Secret portal hands out (KDE: ksecretd, GNOME: gnome-keyring; no
Flatpak permission). At each start the broker verifies it without a prompt (CE storage, keystore's keys, gatekeeper's token
for keys with a time). The keyguard locks as Android's display sleeps (the desktop locked or idle, `ahl.DesktopIdle`; as
KeyguardViewMediator locks when a device sleeps); when the display wakes and the desktop is not locked the broker verifies
the key again and tells the keyguard; while the desktop is locked nothing is verified. The keyguard asks the broker before it
would show a prompt; BiometricPrompt's view of the device credential asks the user's fingerprint at the desktop's reader
(FingerprintManager, fprintd) and the broker then gives gatekeeper's token for the operation. A lock the user set (before,
or later with the shell's `cmd lock_settings`: LockSettingsService's protector changed) stays the user's: Android's prompt,
as above, also when the display wakes locked.

The lock is always the desktop's key: Settings has no screen lock page, its
entry under Security and in the search goes (Settings' own switch for a device without it,
`config_show_unlock_set_or_change` false, `vendor/ahl/overlay/packages/apps/Settings`). The world has no Safety Center
(`config_enableSafetyCenter` false, as a device that does not support it): its group Device unlock would still list Screen
lock (PermissionController's `safety_center_config.xml`, `initialDisplayState="disabled"`); Settings' own Security page is
the page then. Apps still see a secure device
(`KeyguardManager.isDeviceSecure`, keys bound to the lock).

The desktop's password: where the desktop has no fingerprint reader (or no finger enrolled), BiometricPrompt's
view of the device credential asks the desktop user's own password through polkit: the broker's `CheckAuthorization` of the
action `io.github.jimbambuli.ahl.confirm-credential` (`data/io.github.Jimbambuli.AHL.policy`: `auth_self` for any session,
never kept, so each use asks) with user interaction; the desktop's polkit agent (KDE's, GNOME Shell's) shows its dialog and
checks the password with PAM; then the broker gives gatekeeper's token. polkit reads actions only from the host's files: the
optional step `ahl --setup-auth` installs the file into `/etc/polkit-1/actions` with sudo (in a Flatpak it prints the
command); without it the dialog says how to set it up and only Cancel ends it. Not confirmed (the agent cancelled, a wrong
password): "Try again". Cancelling Android's dialog cancels polkit's check. Flatpak right: `--system-talk-name=org.freedesktop.PolicyKit1`
(the subject is the broker's bridge's own connection; polkit takes the desktop's display session for a process outside a
session, polkit 127). Chosen over the Secret Service (`--talk-name=org.freedesktop.secrets`): a collection of its own asks the
password of that collection, not the desktop's, locking the login collection locks it for every program, and the right
would give AHL every secret of the user.

The recovery code: with the desktop's key the broker makes a code of 24 characters (Crockford's base32, groups
of four: 120 bits), shown in AHL Settings (Privacy, with Copy). `/data/system/ahl_desktop_key_recovery` holds the key's
credential encrypted (AES-GCM) under a key of the code (PBKDF2-HMAC-SHA256, 200000 rounds, salt of its own) and the code
encrypted under the HMAC of the keyring's secret: the code needs the keyring, the credential needs the code. The salt file
keeps a mark of the keyring's secret (HMAC), so another secret is known without a failed attempt at gatekeeper. Where the
keyring has no secret or another one, the keyguard's bouncer is AhlDesktopFiles' `DesktopKeyguardRecovery` ("Enter recovery
code"); the code verifies the old credential (the user unlocks) and, with the keyring's new secret, the lock becomes a new
desktop's key (`setLockCredential` from the old credential: keys bound to the lock stay), with the same code. A world of
the desktop's key of an earlier start gets its code at its next start with the keyring.

Named deviations and limits:

- No trusted environment (keystore): the gatekeeper is software in a process of the world, its password key is
  AOSP's fixed one and its failure records are in memory (a new world counts afresh; LockSettingsService's own limits stay);
  the credential's handle and the keys' blobs are files of the world's data, which only the user's account reads. No Weaver
  (AOSP's path without it), no file-based encryption: CE storage is locked and unlocked as AOSP's state, its files are not
  encrypted.
- ActivityTaskManager's lock screen is not set: the prompt is a window of the desktop, no lock screen over Android's tasks;
  while locked, the windows of running apps stay as they are (keys bound to the unlocked device refuse).
- The desktop's key is only as strong as the desktop's lock and keyring. Without the keyring's secret and without the
  recovery code a world locked with it stays locked. The recovery code opens the world to whoever has it and the world's
  files (as a PIN would, without gatekeeper's attempts: guessing 120 bits with PBKDF2 is out of reach).
- Without the keyring the code unlocks once; the key stays the old one, so the code is asked again after the desktop's lock
  until the keyring is back.
- A world whose user set a PIN of the user's own before keeps it: changing it to the desktop's key needs that
  PIN, which only Settings' prompt sees (not converted; such worlds are test worlds). Apps may still open Settings' choice of
  the lock (`DevicePolicyManager.ACTION_SET_NEW_PASSWORD`): it asks for the current lock, which nobody can type there.
- The desktop's password needs the action on the host (`ahl --setup-auth`, sudo, once); polkit's agent shows the action's
  message, not the app's name.

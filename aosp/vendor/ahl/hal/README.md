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
| property files owned by root (init) | patches `bionic-0001`, `system-core-0004`: the property area and `property_info` may also belong to the reading process's own uid (an unprivileged user namespace maps one uid, nobody is root; in a Flatpak every process has the user's uid) |
| one libbinder of the system partition on both ends | patch `frameworks-native-0008`: the host build's Parcel header is the system's (`SYST`), as the device build's processes write it (`UNKN` before: every call of a HAL was refused as "Mixing copies of libbinder") |
| kernel binder thread pool | patch `frameworks-native-0007`: the UDS service manager session takes incoming calls, `joinThreadPool` waits, `ProcessState` goes on without `/dev/binder` when the UDS socket is there |

The device build's files come from `components/device.sh`: the modules of `data/device-modules.txt` with everything their
installation brings along (programs, rc and manifest files, libraries, APEX packages), as `/system`, `/vendor` and `/apex`
of the device world.

## Adding a HAL (Welle 1 and later)

1. Add its device module to `data/device-modules.txt`.
2. If its rc file's `user` is not in `Hals.AID` yet, add the uid of `android_filesystem_config.h`.
3. A smoke part that shows the AOSP service answering from the HAL (tests/smoke/modules.sh `hal`), and the CTS module
   of the subsystem.

A HAL that needs Linux libraries (glibc: PipeWire, D-Bus) is not an unchanged device binary; it is AHL's own
implementation of the AIDL interface and needs its own decision on how it is built.

## A HAL that reads a kernel device: the camera

AOSP's external camera HAL (`android.hardware.camera.provider-V1-external-service`) is such an unchanged device binary; what
it needs from Linux is the kernel's V4L2 capture devices `/dev/videoN`. The cameras here are the desktop's (PipeWire, the
camera portal), so AHL provides those devices instead of the kernel (`hal/camera`):

| On a device | In AHL |
|---|---|
| the kernel's driver of a USB camera: `/dev/videoN`, the V4L2 calls, Motion-JPEG frames in memory-mapped buffers | `libahl_v4l2` in the HAL's process (`LD_PRELOAD`, `box.sh hal`): a file `/dev/videoN` per camera in the HAL's own `/dev`, `ioctl()` on it answered as a capture driver does, the buffers parts of that file |
| the camera itself | the camera helper `ahl_camera` (glibc, `native/camera.c`) outside the HAL's sandbox, which starts the HAL with a socket (as the Codec2 HAL's VA-API helper): the desktop's PipeWire nodes with `media.role` Camera, their frames as Motion-JPEG; in a Flatpak a stream starts with the user's consent through the camera portal |
| where a built-in camera faces: the driver's control `V4L2_CID_CAMERA_ORIENTATION` (patch `hardware-interfaces-0004`: the HAL reads it, without it every camera is `LENS_FACING_EXTERNAL`; and it names capture devices of one piece of hardware, V4L2's `bus_info`, as conflicting devices) | the desktop's first camera is two devices of one camera, `/dev/video0` on the back and `/dev/video1` on the front (camera ids 0 and 1, `CameraIdOffset` 0): apps ask for a camera by its facing, and CameraX and the old camera API find none among external cameras only. A named deviation: a device has two sensors there. They conflict: cameraserver has one of the two open at a time (an app's own second one is refused, `CAMERA_IN_USE`), and one streams at a time (the other's `VIDIOC_STREAMON`: `EBUSY`). Further cameras are external ones |
| a camera plugged in and out (the HAL's inotify on `/dev`) | the node's file made and removed as PipeWire's registry names the camera |

## A HAL of AOSP with a part of its own: the sensors

AOSP's sensors multi-HAL (`android.hardware.sensors-service.multihal`) is the unchanged device binary too; a vendor's part of
it is a sub-HAL library it loads (`/vendor/etc/sensors/hals.conf`). The sensors here are the desktop's (iio-sensor-proxy
on the system bus), so AHL's part is such a sub-HAL (`hal/sensors`):

| On a device | In AHL |
|---|---|
| the vendor's sub-HAL on its sensor hub or kernel drivers | `libahl_sensors_subhal`: a light, a proximity and a device orientation sensor, as far as the desktop has them; no sensor made up from another |
| the sensors themselves | the sensors helper `ahl_sensors` (glibc, `native/sensors.c`) outside the HAL's sandbox, which starts the HAL with a socket: the service's properties, a sensor claimed while it is active |
| the sensors of a device are fixed, its features with them | the sensors the desktop has when the world starts are the HAL's list and the world's features (`device-world.sh`); a sensor that comes later is a dynamic sensor (the meta sensor, `SensorNotificationService`) |

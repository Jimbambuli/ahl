# How AHL works

AHL runs Android apps as windows of a Linux desktop. It does not imitate Android: it runs the system services, the runtime and the libraries of the
Android Open Source Project (AOSP), and gives them what they expect of a device from the Linux desktop below. There is no virtual machine, no root and no
kernel module. This page explains the parts and how they work together. Paths are those of this repository.

![The parts of AHL: the Linux desktop with compositor, sound server, D-Bus services and GPU; below it AHL's sandbox with the composer HAL, helpers, render servers, Android's native services, the broker, and a sandbox for each app](img/architecture.svg)

Blue: AHL's own programs. Green: Android's, some with a part of AHL's own in them. Purple: the app's own code. Grey: the desktop.

Three rules explain most of the design:

1. **Android decides what Android decides.** Permissions, the life of processes, windows within an app: AOSP's services do that. AHL adds no rules of its own.
2. **The desktop decides what the desktop decides.** Focus, where windows are, the screen lock, sleep, networks, Bluetooth: Android follows.
3. **No special rules for single apps.**

## Three languages

| Where | Language | Why |
| --- | --- | --- |
| the Linux side: the command `ahl`, the sandboxes, the helpers, the shared storage, the start window (`runtime/rust/`) | Rust | it handles data from apps, which nobody can trust |
| the broker and AHL Settings (`runtime/broker/src/`, `settings/`) | Java | they live among AOSP's services and apps |
| inside Android: HALs, the composer, libraries loaded into Android's processes (`runtime/aosp/vendor/ahl/`, `runtime/broker/jni/`) | C++ and C | AOSP's interfaces and build system |

Programs of others are used as they are, with small patches where needed: bubblewrap, the D-Bus filter xdg-dbus-proxy and virglrenderer. Shell scripts build and test AHL, none runs on your computer
when AHL does.

## The parts

### The world

"World" is our word for one running Android system. The command `ahl` usually starts it when the first app is opened, and it ends by itself some time after the last one. It lives in a sandbox
made with bubblewrap (`runtime/rust/host/`), which shows it AHL's own data, the shared folders the user has switched on, the GPU and the few sockets it needs, not
the rest of the home. Menu entries and the autostart are written outside, by `ahl`, when the world asks for one.

Inside, `ahl world` (`runtime/rust/world/`) does what `init` does on a device: properties, logging, the class path, and then the broker. Each step begins as soon as what it needs is there. Android's own files
(`/system`, `/vendor`, `/apex`) are read only and the same for all apps. `runtime/components/device.sh` builds them, and `runtime/data/device-modules.txt` lists what is in them and why.

### The broker

The broker is the process that is called `system_server` on a device, and the service manager in one. It runs in Android's own runtime (ART) and starts AOSP's system services, such as
ActivityManager, WindowManager and PackageManager, in the order AOSP's `SystemServer` does. `runtime/data/system-services.txt` lists each service, and for those left out the reason.
Beside them are AHL's own classes, which connect them to the desktop: notifications, clipboard, menu entries, networks and so on.
Interfaces of daemons that make no sense here (disks, firewall) have stand-ins, which refuse what they cannot do.
The code is in `runtime/broker/src/ahl/`, its native part in `runtime/aosp/vendor/ahl/rpc/`.

### A sandbox for each app

Every installed app gets a sandbox of its own (`ahl sandbox`, `runtime/rust/sandbox/`): its own process numbers, its own view of the files, and a network
of its own that is empty. For an app with the INTERNET permission a program outside, `appnet`, makes the connections (see [The apps' network](#the-apps-network)); without it there are none.
The data of other apps is not forbidden there but absent. In the sandbox runs AOSP's Zygote, the process that starts the app's others when ActivityManager asks for them.

Every app starts the same way. First comes a sandbox that is no app's yet, with a Zygote that has loaded what every app needs. Then it is made the app's: its user id, its folders, its rights, and
with the INTERNET permission the way to `appnet`. Only then does the app's code run. One such sandbox can be kept ready for the next app, which starts it faster (AHL Settings, Desktop integration).
A sandbox that was an app's is never given to another.

Packages that share a user id share a sandbox, and so do the packages of the Android system.
Isolated processes, for example those in which the WebView handles web pages, are confined further when they start (`runtime/broker/jni/seal.h`).

### Render servers

Android's side has no access to the GPU's device. Vulkan calls go through Mesa's Venus driver over a socket to a render server, a Linux program from virglrenderer
that uses the system's Vulkan driver. Every app sandbox has one of its own, and so has each native service that draws; it serves each process with a process of its own. So a crash there takes no other app along. OpenGL ES comes from ANGLE, which draws with Vulkan.
Code: `runtime/rust/sandbox/src/render.rs` starts it, `runtime/components/venus/` has our patches.

### SurfaceFlinger and the composer HAL

SurfaceFlinger, Android's compositor, is AOSP's. Below it, where a device has the driver of its display, AHL has a composer HAL that is a Wayland client:
each Android task becomes a window of the desktop, and the layers of the task become subsurfaces of that window. The desktop's compositor puts the picture together.
This HAL is also where the keyboard, the pointer and touches come in. Code: `runtime/aosp/vendor/ahl/composer3/`.

### HALs and native services

A HAL is the part of Android that talks to hardware. AHL uses AOSP's own where they fit, and has its own for the desktop's sound, camera, sensors, location, modem,
fingerprint reader, NFC and video decoding. They are ordinary Android programs, each in a sandbox of its own, and start when a service first asks for them.
Bluetooth and Wi-Fi have none: the desktop runs those devices, and AHL connects Android's services to BlueZ and NetworkManager.
Code: `runtime/aosp/vendor/ahl/hal/`; its [README](../runtime/aosp/vendor/ahl/hal/README.md) describes each one and every difference from a device.

### Helpers on the Linux side

Android programs use Android's C library, and cannot load the desktop's libraries. So whatever needs PipeWire, D-Bus or VA-API is a small Linux program
beside the HAL, with a socket and a small protocol between the two (the `ahl_*.h` beside each HAL).
Helpers have no rules: they carry data. If one is missing or its service does not run, Android sees a device without that hardware.

Each helper of a HAL is a process in a sandbox of its own, without a network, with the one way to the desktop it is there for: the Bluetooth helper reaches BlueZ, the audio helper the sound server, and
neither reaches anything else of the desktop. One more helper serves the broker and carries D-Bus for it: notifications, portals, media controls.

Each is written the same way: one thread waits for everything the program serves and owns all state, and what comes from the other side is checked before it is used.
Code: `runtime/rust/`; its [README](../runtime/rust/README.md) lists the programs and the rules for them.

### ARM apps on a PC

On x86_64, apps with only 64-bit ARM code run through Digitalis, a translator based on AOSP's Berberis. Android loads it by its regular interface for this, the native bridge.
The source is pinned in `runtime/aosp/local_manifests/`. On an ARM computer the code runs directly.

### AHL Settings

The app that people see: setting up, installing, options, error reports. It is an ordinary privileged Android app. What concerns the desktop it asks of the broker.
Code: `settings/` ([README](../settings/README.md)).

## Four paths through the system

### A picture

1. The app draws. Android's toolkit and games use Vulkan or OpenGL ES; both arrive at the app's render server as Vulkan, which draws with the system's driver into a buffer.
2. The app hands the buffer to SurfaceFlinger, with a fence that says when the drawing is done.
3. SurfaceFlinger gives each layer to the composer HAL and says which task it belongs to.
4. The composer HAL attaches the buffer itself, without a copy, to the subsurface of that layer in the task's window. What a subsurface cannot show (shadows, blur), SurfaceFlinger draws first.
5. The desktop's compositor shows the window and tells when it did. Android's clock for the next picture follows from that.

### An input

1. The desktop's compositor sends a key, a click or a touch to the window that has the focus, and so to the composer HAL.
2. The HAL passes it to the broker as an event of an input device (`runtime/aosp/vendor/ahl/input/`), in the place where AOSP reads `/dev/input`.
3. AOSP's InputReader and InputDispatcher do the rest, as on a device: they find the window and send the event to the app.

Game controllers are the exception: they are no part of Wayland, so AOSP's own reader takes them from `/dev/input`, and only them. Text comes from the desktop's input methods through a small
Android input method (`runtime/aosp/vendor/ahl/inputmethod/`).

### A call to the system

1. An app calls a system service, for example to start an activity. On a device the kernel's Binder driver carries this. Desktop kernels usually lack it, so AHL uses the
   other transport AOSP's Binder library has: RPC over Unix sockets.
2. Each app sandbox has a socket of its own to the broker. The broker knows the caller by that socket and by the process the kernel names as its other end, not by what the caller says.
3. AOSP's service gets the call with the app's uid and process, and checks permissions as always.
4. Objects one process hands another go through the broker, which forwards the calls with the identity of the caller.

System calls to the kernel are not intercepted: the app makes them itself, and the walls of its sandbox apply. For ARM code on a PC the translator makes them. Files in the shared storage
are a FUSE file system: every open is answered by AOSP's MediaProvider, which decides what the app may see (`runtime/rust/storage/` carries the requests).

### A sound

1. The app's sound goes to AOSP's audioserver, as on a device. Each app has an output of its own there.
2. The audio HAL writes it into a ring of shared memory.
3. The audio helper takes it from there, at the pace of the sound server, and plays it as a stream with the app's name. So the desktop's mixer has a slider for each app.

Recording goes the same way back.

## Memory that processes share

*This is the one place that describes it; the other sections do not repeat it.*

- **Picture buffers** come from AOSP's allocator with a backend of AHL's (`runtime/aosp/vendor/ahl/gralloc/`), which gets them from the desktop's Vulkan driver, through the same render server as an app's
  drawing. One place chooses the memory:
  - With a graphics card, a buffer that only the card and the desktop touch lies in the card's own memory, in a layout that driver and desktop both take. One that a program also reads or writes (camera,
    video, screenshots) lies in ordinary memory, row by row. Both are passed on as dma-bufs.
  - Without one, a driver on the processor (Mesa's lavapipe) draws, and every buffer is plain shared memory: a memfd that nobody can cut any more. One that could still be cut is refused, since whoever
    reads it would crash. The desktop gets it over `wl_shm`, as it is, or as a copy with red and blue exchanged where the compositor does not take Android's order (KWin).

  No kernel module and no device of its own is needed for that, so AHL also runs in a virtual machine, or on a server without a desktop (`ahl headless`).
- **Other shared memory**: where Android expects `ashmem`, AOSP's libraries use a memfd.

## The apps' network

Each app has a network namespace of its own with nothing in it. When an app with the INTERNET permission asks the kernel for a socket of the internet, a system call filter hands the call to `appnet`
(`runtime/rust/appnet/`), a program outside the app's sandbox. It makes the socket in the computer's network and connects it; what the app then sends and receives goes through the kernel alone.

| An app reaches | |
| --- | --- |
| the internet, the local network (also multicast: Chromecast, printers), the desktop's VPN | yes |
| its own servers and those of other apps at `localhost` | yes, as on a device |
| a service of this computer on all its addresses | yes, at the computer's address in the network |
| a service that this computer offers to itself alone (`127.0.0.1`, `::1`) | only if the user allows it: AHL Settings, the app's page |
| abstract sockets of the desktop's programs, the list of the computer's connections | no |

If an app was kept from a service, AHL Settings says so once and offers to allow it. Downloads through Android's DownloadManager count as the app's that asked for them.
Landlock keeps an app from getting round `appnet`: for TCP from its version 4, for UDP from version 10. `ahl check` says what the kernel has.

## What keeps things apart

| Between | What separates them |
| --- | --- |
| the world and your desktop | the outer sandbox: only what [runtime/README.md](../runtime/README.md) lists under "What AHL sees of the desktop"; D-Bus through a filter with a list of names |
| a helper of a HAL and the rest | a sandbox of its own, no network, one service of the desktop |
| two apps | separate namespaces for processes, files and the network; no capabilities, a filter for system calls, no further namespaces |
| an app and its isolated processes | seccomp and Landlock |
| an app and the hardware | render servers, HALs and helpers in processes of their own |
| what an app may ask of Android | Android's permissions, checked by AOSP's services |

What is **not** a wall, and must not be taken for one:

- **Android's user ids.** Without root all processes run as your user. Android's uids exist for Android's own checks. What makes a process see its uid is there so that apps work.
- **SELinux.** The desktop's kernel does not have Android's policy. A few services, such as the service manager and keystore2, look things up in AOSP's policy themselves; the kernel enforces nothing of it.
- **The sandbox of the Android system's own packages.** They share one, and MediaProvider and AHL Settings are among them.

AHL is not a certified Android device: there is no Play Integrity and no Widevine.
Found a hole? [SECURITY.md](../SECURITY.md).

## What is AOSP's, and why there are patches

The aim is AOSP without changes. `runtime/aosp/manifest.xml` pins every project at a commit, `runtime/aosp/security/` adds Android's security fixes, and
`runtime/aosp/patches/series` lists our patches: what is not named there is AOSP's code as it is. Our own modules are not patches, they lie beside AOSP's in `runtime/aosp/vendor/ahl/`.

A patch is the last choice. Most exist because AOSP takes something for granted that a program without root on a foreign kernel does not have. The third column of `series` is the group:

| Group | Why |
| --- | --- |
| `rpc-binder` | there is no Binder driver: RPC Binder learns what services expect of the kernel's (the caller's identity, connections on demand, forwarding) |
| `one-uid`, `pid-namespaces` | all processes run as one Linux user, and each app counts its processes from 1 |
| `app-zygotes` | each app has its own Zygote: they shall share memory as if there were one |
| `desktop-kernel` | the desktop's kernel lacks what Android's has: BPF programs, a log large enough, Android's settings |
| `desktop-network` | names of sockets that all programs of the desktop could see |
| `desktop-services` | the desktop has a program for it already: Bluetooth, Wi-Fi, printing, pictures; and the FUSE session over a socket |
| `windows`, `input` | the desktop decides about focus, places and sizes, and delivers the events |
| `graphics` | the Wayland composer, Venus with Android's buffers and fences, the buffers' backend |
| `sound`, `camera` | an output for each app; the desktop's cameras |
| `memory`, `shutdown` | measuring and freeing memory without rights; saving what is pending, as a world ends often |
| `foreign-apps` | ARM apps, and microG as a replacement of Google's services |
| `translator` | corrections in the ARM translator: system calls, signals, floating point |
| `faults`, `build` | faults of AOSP's own that have nothing to do with AHL; the build |

Each patch says at its top what AOSP does, why that does not fit and what stays as it was.

## Where to go on

- Build it: [runtime/docs/building.md](../runtime/docs/building.md)
- Change something: [CONTRIBUTING.md](../CONTRIBUTING.md)
- The programs of the Linux side: [runtime/rust/README.md](../runtime/rust/README.md)
- Test it: [runtime/docs/tests.md](../runtime/docs/tests.md)

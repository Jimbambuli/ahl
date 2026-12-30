package ahl;

/**
 * Stand-ins of the device-ART broker for native services and HAL instances that AHL does not run yet
 * (data/system-services.txt names each and why): a method the line names (zero:M,N,... or zero:*) answers with zero values,
 * every other one is named there as refused and fails as the native service would (ServiceSpecificException), which its callers in
 * the system handle. Installd, Vold, Netstats and Netd answer more; Netstats, which apps reach, refuses nothing.
 * tools/standin-list.py checks at the build that no method is missing.
 */
final class StandIns {
    private static final java.util.Set<String> SEEN = java.util.concurrent.ConcurrentHashMap.newKeySet();

    static android.os.IBinder of(String name, String descriptor, java.util.Set<String> zero) {
        switch (name) {
            case "installd": return new Installd(zero);
            case "vold": return new Vold(zero);
            case "netstats": return new Netstats(descriptor, zero);
            case "netd": return new Netd(descriptor, zero);
            case "android.system.suspend.ISystemSuspend/default": return new Suspend(name, descriptor, zero);
            default: return new StandIn(name, descriptor, zero);
        }
    }

    static java.util.Set<String> zero(String word) {
        if (!word.startsWith("zero:")) throw new IllegalArgumentException("stand-in without zero:METHODS: " + word);
        String l = word.substring(5);
        return l.equals("*") ? null : new java.util.HashSet<>(java.util.Arrays.asList(l.split(",")));
    }

    static class StandIn extends android.os.Binder {
        private final String name;
        final java.util.Set<String> zero;   // null: all
        StandIn(String name, String descriptor, java.util.Set<String> zero) {
            this.name = name;
            this.zero = zero;
            attachInterface(null, descriptor);
            if (name.contains("/")) try {   // a HAL instance (VINTF): its clients check the stability
                android.os.Binder.class.getMethod("markVintfStability").invoke(this);
            } catch (ReflectiveOperationException e) { D.warn("stand-in: markVintfStability " + name + ": " + e); }
        }
        @Override protected boolean onTransact(int code, android.os.Parcel data, android.os.Parcel reply, int flags) throws android.os.RemoteException {
            if (code < FIRST_CALL_TRANSACTION || code > LAST_CALL_TRANSACTION) return super.onTransact(code, data, reply, flags);
            String m = method(getInterfaceDescriptor(), code);
            boolean answered = zero == null || zero.contains(m);
            if (SEEN.add(name + "/" + code)) D.log("stand-in: " + name + " " + m + " from uid " + getCallingUid() + (answered ? "" : ": refused"));
            if (reply == null) return true;   // oneway
            if (!answered) {
                reply.writeException(new android.os.ServiceSpecificException(android.system.OsConstants.EOPNOTSUPP, name + ": " + m));
                return true;
            }
            // 8 zero bytes read as 0, false, null, an empty array or 0L (a Java proxy reads zeros past the end anyway)
            reply.writeNoException(); reply.writeLong(0);
            return true;
        }
    }

    /** Android's wake locks as its power library takes them: each is given, and keeps nothing awake (the desktop decides when the computer sleeps) */
    static final class Suspend extends StandIn {
        private final StandIn wakeLock = new StandIn("wake lock/any", "android.system.suspend.IWakeLock", null);   // its one call is release
        Suspend(String name, String descriptor, java.util.Set<String> zero) { super(name, descriptor, zero); }
        @Override protected boolean onTransact(int code, android.os.Parcel data, android.os.Parcel reply, int flags) throws android.os.RemoteException {
            if (code != FIRST_CALL_TRANSACTION || reply == null) return super.onTransact(code, data, reply, flags);
            reply.writeNoException();   // acquireWakeLock
            reply.writeStrongBinder(wakeLock);
            return true;
        }
    }

    static String method(String descriptor, int code) {
        try {
            for (java.lang.reflect.Field f : Class.forName(descriptor + "$Stub").getDeclaredFields())
                if (f.getName().startsWith("TRANSACTION_") && f.getType() == int.class) {
                    f.setAccessible(true);
                    if (f.getInt(null) == code) return f.getName().substring(12);
                }
        } catch (ReflectiveOperationException | LinkageError e) { }
        return "code " + code;
    }

    /** vold as far as the services need it. As vold after a boot it knows of no unlocked CE storage: LockSettingsService unlocks it
     *  as on a device without file-based encryption. The shared storage is vold's emulated volume of /data/media, told to the
     *  listener as vold tells it. The FUSE mounts are the sandboxes' (rust/storage): mount hands the callback one end of a socket pair as the FUSE device
     *  for MediaProvider's daemon (packages/providers/MediaProvider fuse-over-a-socket), the program behind the mounts has the other. Every other call as a stand-in */
    static final class Vold extends StandIn {
        Vold(java.util.Set<String> zero) { super("vold", "android.os.IVold", zero); }
        private volatile android.os.IVoldListener listener;
        /** a user's emulated volume (vold's VolumeBase and EmulatedVolume) */
        private static final class Volume {
            final int user;
            final String id;
            int state = android.os.IVold.VOLUME_STATE_UNMOUNTED;
            StorageProgram.Session session;   // its FUSE session, the mounts' end
            Volume(int user) { this.user = user; id = "emulated;" + user; }
        }
        private final java.util.Map<Integer, Volume> volumes = new java.util.HashMap<>();   // guarded by lock
        /** vold's mLock: one call on the volumes at a time, a mount until its session started (ACQUIRE_LOCK in VoldNativeService) */
        private final Object lock = new Object();
        private final java.util.concurrent.ScheduledExecutorService later = java.util.concurrent.Executors.newSingleThreadScheduledExecutor();
        /** vold's listener calls come from its own thread (oneway), never in a call of StorageManagerService's */
        private final java.util.concurrent.ExecutorService events = java.util.concurrent.Executors.newSingleThreadExecutor();
        private interface Event { void send(android.os.IVoldListener l) throws android.os.RemoteException; }
        private void tell(Event e) {
            final android.os.IVoldListener l = listener;
            if (l != null) events.execute(() -> { try { e.send(l); } catch (android.os.RemoteException x) { D.warn("stand-in: vold listener: " + x); } });
        }
        private static int user(String volId) {
            return volId.startsWith("emulated;") ? Integer.parseInt(volId.substring(9)) : -1;
        }
        @Override protected boolean onTransact(int code, android.os.Parcel data, android.os.Parcel reply, int flags) throws android.os.RemoteException {
            String m = method("android.os.IVold", code);
            switch (m) {
                case "mount": {
                    data.enforceInterface("android.os.IVold");
                    final String id = data.readString();
                    data.readInt(); data.readInt();   // mountFlags, mountUserId
                    mount(id, android.os.IVoldMountCallback.Stub.asInterface(data.readStrongBinder()), reply);
                    return true;
                }
                case "setListener": case "reset": case "onUserStarted": case "onUserStopped": case "unmount": case "setupAppDir":
                    data.enforceInterface("android.os.IVold");
                    if (volume(m, data)) { if (reply != null) reply.writeNoException(); return true; }
                    // vold's own kind of error (VoldNativeService's error()): the only one StorageManagerService's threads outlive
                    if (reply != null) reply.writeException(new android.os.ServiceSpecificException(android.system.OsConstants.ENOENT, "AHL stand-in vold: " + m + " of no emulated volume"));
                    return true;
                default: break;
            }
            // no FUSE mount in the sandbox: a mount that has ended (its other end closed), so StorageManagerService cleans up and the app gets the documented IOException
            if (m.equals("mountAppFuse")) {
                data.enforceInterface("android.os.IVold");
                final java.io.FileDescriptor k = new java.io.FileDescriptor(), d = new java.io.FileDescriptor();
                try {
                    android.system.Os.socketpair(android.system.OsConstants.AF_UNIX, android.system.OsConstants.SOCK_SEQPACKET | android.system.OsConstants.SOCK_CLOEXEC, 0, k, d);
                    close(k);
                    reply.writeNoException();
                    reply.writeRawFileDescriptor(d);
                } catch (android.system.ErrnoException e) {
                    reply.writeException(new android.os.ServiceSpecificException(e.errno, "AHL stand-in vold: mountAppFuse: " + e));
                } finally {
                    close(d);
                }
                return true;
            }
            if (m.equals("unmountAppFuse")) {
                data.enforceInterface("android.os.IVold");
                reply.writeNoException();
                return true;
            }
            if (m.equals("getUnlockedUsers")) {
                data.enforceInterface("android.os.IVold");
                reply.writeNoException();
                reply.writeIntArray(new int[0]);
                return true;
            }
            if (m.equals("getStorageSize")) {
                // the size of /data's file system: the block device vold reports is not readable in a sandbox
                data.enforceInterface("android.os.IVold");
                reply.writeNoException();
                reply.writeLong(new java.io.File("/data").getTotalSpace());
                return true;
            }
            if (m.equals("getStorageRemainingLifetime")) {   // unknown, as vold without the health HAL's data
                data.enforceInterface("android.os.IVold");
                reply.writeNoException();
                reply.writeInt(-1);
                return true;
            }
            if (m.equals("monitor")) {   // the Watchdog's question: as vold, once its lock is free
                data.enforceInterface("android.os.IVold");
                synchronized (lock) { }
                reply.writeNoException();
                return true;
            }
            if (!m.equals("prepareUserStorage")) return super.onTransact(code, data, reply, flags);
            data.enforceInterface("android.os.IVold");
            String uuid = data.readString();
            int user = data.readInt(), fl = data.readInt();
            if (uuid == null) {   // the internal volume; adopted volumes (/mnt/expand) as a stand-in
                java.util.List<String> dirs = new java.util.ArrayList<>();
                if ((fl & 1) != 0) dirs.addAll(java.util.Arrays.asList("system/users/", "misc/profiles/cur/", "system_de/", "vendor_de/", "misc_de/", "user_de/"));   // STORAGE_FLAG_DE
                if ((fl & 2) != 0) dirs.addAll(java.util.Arrays.asList("system_ce/", "vendor_ce/", "media/", "misc_ce/", "user/"));   // STORAGE_FLAG_CE
                for (String d : dirs) new java.io.File("/data/" + d + user).mkdirs();
            }
            D.log("stand-in: vold prepareUserStorage " + uuid + " user " + user + " flags " + fl);
            reply.writeNoException();
            return true;
        }

        private void state(Volume v, int state) {
            v.state = state;
            tell(l -> l.onVolumeStateChanged(v.id, state, v.user));
        }

        /** as VolumeBase::mount and EmulatedVolume::doMount: a mounted volume stays as it is (EBUSY; StorageManagerService asks twice
         *  when a reset meets the user's unlock), unmountable and EIO when the session fails */
        private void mount(String id, android.os.IVoldMountCallback cb, android.os.Parcel reply) {
            synchronized (lock) {
                final Volume v = volumes.get(user(id));
                if (v == null) {
                    reply.writeException(new IllegalArgumentException("AHL stand-in vold: mount of no emulated volume"));
                    return;
                }
                if (v.state != android.os.IVold.VOLUME_STATE_UNMOUNTED && v.state != android.os.IVold.VOLUME_STATE_UNMOUNTABLE) {
                    D.log("stand-in: vold mount " + id + ": mounted already");
                    reply.writeException(new android.os.ServiceSpecificException(android.system.OsConstants.EBUSY, "AHL stand-in vold: " + id + " is mounted"));
                    return;
                }
                state(v, android.os.IVold.VOLUME_STATE_CHECKING);
                tell(l -> l.onVolumeInternalPathChanged(id, "/data/media"));
                tell(l -> l.onVolumePathChanged(id, "/storage/emulated"));
                final boolean ok = cb == null || session(v, cb);
                state(v, ok ? android.os.IVold.VOLUME_STATE_MOUNTED : android.os.IVold.VOLUME_STATE_UNMOUNTABLE);
                D.log("stand-in: vold mount " + id + (ok ? "" : ": unmountable"));
                if (ok) reply.writeNoException();
                else {
                    recover(v);
                    reply.writeException(new android.os.ServiceSpecificException(android.system.OsConstants.EIO, "AHL stand-in vold: no FUSE session of " + id));
                }
            }
        }

        private boolean session(Volume v, android.os.IVoldMountCallback cb) {
            final java.io.FileDescriptor k = new java.io.FileDescriptor(), d = new java.io.FileDescriptor();
            StorageProgram.Session f = null;
            try {
                android.system.Os.socketpair(android.system.OsConstants.AF_UNIX, android.system.OsConstants.SOCK_SEQPACKET | android.system.OsConstants.SOCK_CLOEXEC, 0, k, d);
                f = new StorageProgram.Session(v.user, k);   // its INIT first, as the mount sends it
                if (!cb.onVolumeChecking(d, "/storage/emulated", "/data/media")) throw new java.io.IOException("StorageManagerService started no session");
                f.ready(v.user, () -> recover(v));
                D.log("stand-in: vold " + v.id + ": FUSE session, MediaProvider's daemon serves the mounts");
                v.session = f;
                return true;
            } catch (Exception e) {
                D.warn("stand-in: vold " + v.id + ": no FUSE session: " + e);
                close(f);
                return false;
            } finally {
                close(k);
                close(d);
            }
        }

        /** A volume without a session is mounted anew. StorageManagerService does so itself when MediaProvider died (at once) or
         *  started no session (after 10 s, FAILED_MOUNT_RESET_TIMEOUT_SECONDS); what it does not see is left here after 15 s. */
        private void recover(Volume v) {
            later.schedule(() -> {
                synchronized (lock) {
                    if (volumes.get(v.user) != v) return;
                    if (v.state != android.os.IVold.VOLUME_STATE_UNMOUNTABLE && !(v.state == android.os.IVold.VOLUME_STATE_MOUNTED && v.session != null && v.session.ended())) return;
                }
                D.warn("stand-in: vold " + v.id + ": its FUSE session is gone, StorageManagerService resets the volumes");
                com.android.server.LocalServices.getService(com.android.server.StorageManagerInternal.class).resetUser(v.user);
            }, 15, java.util.concurrent.TimeUnit.SECONDS);
        }

        /** as VolumeBase::unmount; the daemon's session ends, as with the unmount of its FUSE file system */
        private void unmount(Volume v) {
            state(v, android.os.IVold.VOLUME_STATE_EJECTING);
            close(v.session);
            v.session = null;
            state(v, android.os.IVold.VOLUME_STATE_UNMOUNTED);
            D.log("stand-in: vold unmount " + v.id);
        }

        /** as VolumeBase::destroy */
        private void destroy(Volume v) {
            final boolean mounted = v.state == android.os.IVold.VOLUME_STATE_MOUNTED;
            if (mounted) unmount(v);
            state(v, mounted ? android.os.IVold.VOLUME_STATE_BAD_REMOVAL : android.os.IVold.VOLUME_STATE_REMOVED);
            tell(l -> l.onVolumeDestroyed(v.id));
        }

        private static void close(StorageProgram.Session f) { if (f != null) f.close(); }

        private static void close(java.io.FileDescriptor f) {
            if (f != null && f.valid()) try { android.system.Os.close(f); } catch (android.system.ErrnoException e) { }
        }

        private boolean volume(String m, android.os.Parcel data) {
            switch (m) {
                case "setListener":
                    listener = android.os.IVoldListener.Stub.asInterface(data.readStrongBinder());
                    return true;
                case "reset":
                    synchronized (lock) {
                        for (Volume v : volumes.values()) destroy(v);
                        volumes.clear();
                    }
                    return true;
                case "onUserStarted": {
                    final int u = data.readInt();
                    synchronized (lock) {
                        if (volumes.containsKey(u)) return true;
                        final Volume v = new Volume(u);
                        volumes.put(u, v);
                        new java.io.File("/data/media/" + u).mkdirs();
                        D.log("stand-in: vold " + v.id + " created (/data/media/" + u + ")");
                        tell(l -> l.onVolumeCreated(v.id, android.os.IVold.VOLUME_TYPE_EMULATED, null, null, u));
                        state(v, android.os.IVold.VOLUME_STATE_UNMOUNTED);
                    }
                    return true;
                }
                case "onUserStopped":
                    synchronized (lock) {
                        final Volume v = volumes.remove(data.readInt());
                        if (v != null) destroy(v);
                    }
                    return true;
                case "unmount":
                    synchronized (lock) {
                        final Volume v = volumes.get(user(data.readString()));
                        if (v == null) return false;
                        if (v.state == android.os.IVold.VOLUME_STATE_MOUNTED) unmount(v);
                        else throw new android.os.ServiceSpecificException(android.system.OsConstants.EBUSY, "AHL stand-in vold: " + v.id + " is not mounted");
                    }
                    return true;
                case "setupAppDir": {
                    // as VolumeManager::setupAppDir, without an owner: the sandbox maps one uid
                    String path = data.readString();
                    if (path.endsWith("/")) path = path.substring(0, path.length() - 1);
                    java.nio.file.Path p = java.nio.file.Paths.get(path).normalize();
                    if (!p.toString().equals(path) || !p.startsWith("/storage/emulated") || p.getNameCount() < 6 || !p.getName(3).toString().equals("Android")) return false;
                    // its package's directory is the system's to make; below it is the app's, no link followed
                    java.nio.file.Path own = p.getRoot().resolve(p.subpath(0, Math.min(6, p.getNameCount())));
                    try {
                        if (!java.nio.file.Files.isDirectory(own)) java.nio.file.Files.createDirectories(own);
                        HeldDir d = HeldDir.at(own);
                        for (int i = 6; d != null && i < p.getNameCount(); i++) try (HeldDir in = d) { d = in.make(p.getName(i).toString()); }
                        if (d != null) d.close();
                        return d != null;
                    } catch (java.io.IOException e) { D.warn("stand-in: vold setupAppDir " + path + ": " + e); return false; }
                }
                default: return false;
            }
        }
    }

    /** netd: keeps the networks ConnectivityService gives it, for ahl_resolv (resolv_device.c) in /data/misc/net/networks. Interfaces,
     *  routes and firewall are the desktop's, and changing them needs CAP_NET_ADMIN: a call that asks for what already holds succeeds,
     *  the line's zero:METHODS are answered as a stand-in, every other call fails with EPERM (INetd's ServiceSpecificException) */
    static final class Netd extends StandIn {
        private final String descriptor;
        private final java.util.Map<Integer, java.util.List<String>> interfaces = new java.util.TreeMap<>();
        private int defaultNet;   // 0: none
        Netd(String descriptor, java.util.Set<String> zero) { super("netd", descriptor, zero); this.descriptor = descriptor; }
        @Override protected boolean onTransact(int code, android.os.Parcel data, android.os.Parcel reply, int flags) throws android.os.RemoteException {
            String m = method(descriptor, code);
            switch (m) {
                case "networkAddInterface": case "networkRemoveInterface": case "networkDestroy": case "networkSetDefault": case "networkClearDefault":
                    break;
                // IPsec is the kernel's XFRM, which needs CAP_NET_ADMIN: no SPI (IpSecManager's checked exceptions), and nothing that builds on one
                case "ipSecAllocateSpi":
                    if (SEEN.add("netd/" + code)) D.log("stand-in: netd " + m + " from uid " + getCallingUid() + ": no SPI (no IPsec without CAP_NET_ADMIN)");
                    reply.writeException(new android.os.ServiceSpecificException(android.system.OsConstants.ENOENT, "no IPsec: the kernel's XFRM needs CAP_NET_ADMIN"));
                    return true;
                case "ipSecAddSecurityAssociation": case "ipSecApplyTransportModeTransform": case "ipSecAddSecurityPolicy": case "ipSecUpdateSecurityPolicy":
                case "ipSecAddTunnelInterface": case "ipSecUpdateTunnelInterface": case "ipSecMigrate":
                    reply.writeException(new UnsupportedOperationException("AHL stand-in netd: " + m + ": the kernel's XFRM needs CAP_NET_ADMIN"));
                    return true;
                default:
                    if (code < FIRST_CALL_TRANSACTION || code > LAST_CALL_TRANSACTION || zero == null || zero.contains(m)) return super.onTransact(code, data, reply, flags);
                    data.enforceInterface(descriptor);
                    boolean holds = holds(m, data);
                    if (SEEN.add("netd/" + code + holds)) D.log("stand-in: netd " + m + " from uid " + getCallingUid() + (holds ? ": holds already" : ": refused"));
                    if (reply == null) return true;
                    if (holds) reply.writeNoException();
                    else reply.writeException(new android.os.ServiceSpecificException(android.system.OsConstants.EPERM, "AHL stand-in netd: " + m + " needs CAP_NET_ADMIN"));
                    return true;
            }
            data.enforceInterface(descriptor);
            synchronized (this) {
                int net = m.equals("networkClearDefault") ? 0 : data.readInt();
                switch (m) {
                    case "networkAddInterface": interfaces.computeIfAbsent(net, k -> new java.util.ArrayList<>()).add(data.readString()); break;
                    case "networkRemoveInterface": {
                        java.util.List<String> l = interfaces.get(net);
                        if (l != null) { l.remove(data.readString()); if (l.isEmpty()) interfaces.remove(net); }
                        break;
                    }
                    case "networkDestroy": interfaces.remove(net); if (defaultNet == net) defaultNet = 0; break;
                    default: defaultNet = net; break;   // networkSetDefault, networkClearDefault (0)
                }
                if (SEEN.add("netd/" + code)) D.log("stand-in: netd " + m + " from uid " + getCallingUid() + ": the networks file");
                publish();
            }
            if (reply != null) reply.writeNoException();
            return true;
        }
        /** whether what the call asks for is so without it */
        private boolean holds(String m, android.os.Parcel data) {
            try {
                switch (m) {
                    case "interfaceSetMtu": {
                        java.net.NetworkInterface i = java.net.NetworkInterface.getByName(data.readString());
                        return i != null && i.getMTU() == data.readInt();
                    }
                    case "interfaceAddAddress": {
                        java.net.NetworkInterface i = java.net.NetworkInterface.getByName(data.readString());
                        java.net.InetAddress a = android.net.InetAddresses.parseNumericAddress(data.readString());
                        int prefix = data.readInt();
                        return i != null && i.getInterfaceAddresses().stream().anyMatch(x -> x.getNetworkPrefixLength() == prefix
                                && java.util.Arrays.equals(x.getAddress().getAddress(), a.getAddress()));   // without the scope
                    }
                    case "setProcSysNet": {
                        int ip = data.readInt(), which = data.readInt();
                        String iface = data.readString(), name = data.readString(), value = data.readString();
                        if (iface.contains("/") || name.contains("/")) return false;
                        return value.equals(java.nio.file.Files.readString(java.nio.file.Path.of("/proc/sys/net/ipv" + ip,
                                which == android.net.INetd.CONF ? "conf" : "neigh", iface, name)).trim());
                    }
                    case "bandwidthSetInterfaceQuota": data.readString(); return data.readLong() == Long.MAX_VALUE;   // no limit
                    case "firewallSetFirewallType": return data.readInt() == android.net.INetd.FIREWALL_DENYLIST;   // open but for rules
                    case "networkRejectNonSecureVpn": return !data.readBoolean();   // no such rule was made
                    // the default network's routes reach its hosts already
                    case "networkAddLegacyRoute": synchronized (this) { return defaultNet != 0 && data.readInt() == defaultNet; }
                    default: return false;
                }
            } catch (java.io.IOException | IllegalArgumentException e) { return false; }
        }
        private void publish() {
            StringBuilder b = new StringBuilder();
            if (defaultNet != 0) b.append("default ").append(defaultNet).append('\n');
            for (java.util.Map.Entry<Integer, java.util.List<String>> e : interfaces.entrySet()) {
                int i;
                try { i = android.system.Os.if_nametoindex(e.getValue().get(0)); } catch (Throwable x) { i = 0; }
                b.append(e.getKey()).append(' ').append(Math.max(i, 0)).append('\n');
            }
            java.io.File dir = new java.io.File("/data/misc/net"), t = new java.io.File(dir, "networks.new");
            try {
                dir.mkdirs();
                java.nio.file.Files.write(t.toPath(), b.toString().getBytes(java.nio.charset.StandardCharsets.UTF_8));
                java.nio.file.Files.move(t.toPath(), new java.io.File(dir, "networks").toPath(),
                        java.nio.file.StandardCopyOption.REPLACE_EXISTING, java.nio.file.StandardCopyOption.ATOMIC_MOVE);
            } catch (java.io.IOException e) { D.warn("stand-in: netd: networks file: " + e); }
        }
    }

    /** netstats as far as TrafficStats needs it: NetworkStatsService lives in service-connectivity, whose native library needs
     *  BPF, so nothing is counted per app (TrafficStats.UNSUPPORTED); the total and an interface's come from the kernel (HostTraffic).
     *  Every other call as a stand-in */
    static final class Netstats extends StandIn {
        private final String descriptor;
        private final java.util.concurrent.atomic.AtomicInteger requests = new java.util.concurrent.atomic.AtomicInteger();
        Netstats(String descriptor, java.util.Set<String> zero) { super("netstats", descriptor, zero); this.descriptor = descriptor; }
        @Override protected boolean onTransact(int code, android.os.Parcel data, android.os.Parcel reply, int flags) throws android.os.RemoteException {
            String m = method(descriptor, code);
            if (m.equals("openSession") || m.equals("openSessionForUsageStats")) {   // as NetworkStatsService: no checks to open one
                data.enforceInterface(descriptor);
                String pkg = null;
                if (m.equals("openSessionForUsageStats")) { data.readInt(); pkg = data.readString(); }
                if (SEEN.add("netstats/" + m)) D.log("stand-in: netstats " + m + " from uid " + getCallingUid() + ": a session without traffic");
                reply.writeNoException();
                reply.writeStrongBinder(new NetstatsSession(pkg));
                return true;
            }
            if (m.equals("registerNetworkStatsProvider")) {   // NetworkStatsService's checks; the tethering service registers two
                data.enforceInterface(descriptor);
                String tag = data.readString();
                android.os.IBinder provider = data.readStrongBinder();
                if (SystemServices.ctx.checkCallingOrSelfPermission(android.Manifest.permission.NETWORK_STATS_PROVIDER) != android.content.pm.PackageManager.PERMISSION_GRANTED)
                    SystemServices.ctx.enforceCallingOrSelfPermission(android.net.NetworkStack.PERMISSION_MAINLINE_NETWORK_STACK, "NetworkStats");
                java.util.Objects.requireNonNull(provider, "provider is null");
                java.util.Objects.requireNonNull(tag, "tag is null");
                if (SEEN.add("netstats/" + m + "/" + tag)) D.log("stand-in: netstats " + m + " " + tag + ": never asked, what it tells is not kept");
                reply.writeNoException();
                reply.writeStrongBinder(new NetstatsProviderCallback());
                return true;
            }
            if (m.equals("incrementOperationCount")) {   // NetworkStatsService.incrementOperationCount's checks
                data.enforceInterface(descriptor);
                int uid = data.readInt(), tag = data.readInt(), count = data.readInt();
                if (android.os.Binder.getCallingUid() != uid)
                    SystemServices.ctx.enforceCallingOrSelfPermission(android.Manifest.permission.UPDATE_DEVICE_STATS, "NetworkStats");
                if (count < 0) throw new IllegalArgumentException("operation count can only be incremented");
                if (tag == 0) throw new IllegalArgumentException("operation count must have specific tag");   // TrafficStats.TAG_NONE
                reply.writeNoException();
                return true;
            }
            if (m.equals("registerUsageCallback")) {   // NetworkStatsService's checks and a request to unregister; no traffic, so no call
                data.enforceInterface(descriptor);
                String pkg = java.util.Objects.requireNonNull(data.readString(), "calling package is null");
                android.net.DataUsageRequest q = java.util.Objects.requireNonNull(data.readTypedObject(android.net.DataUsageRequest.CREATOR), "DataUsageRequest is null");
                java.util.Objects.requireNonNull(q.template, "NetworkTemplate is null");
                java.util.Objects.requireNonNull(data.readStrongBinder(), "callback is null");
                String[] own = SystemServices.ctx.getPackageManager().getPackagesForUid(getCallingUid());
                if (own == null || !java.util.Arrays.asList(own).contains(pkg)) throw new SecurityException(pkg + " does not belong to uid " + getCallingUid());
                reply.writeNoException();
                reply.writeTypedObject(new android.net.DataUsageRequest(requests.incrementAndGet(), q.template, q.thresholdInBytes), 0);
                return true;
            }
            if (m.equals("getDataLayerSnapshotForUid")) {   // hidden API of old apps: nothing counted
                data.enforceInterface(descriptor);
                reply.writeNoException();
                reply.writeTypedObject(new android.net.NetworkStats(android.os.SystemClock.elapsedRealtime(), 0), 0);
                return true;
            }
            if (m.equals("getMobileIfaces")) {
                data.enforceInterface(descriptor);
                reply.writeNoException();
                reply.writeStringArray(HostTraffic.mobile());
                return true;
            }
            long[] counts = null;   // StatsResult's: received bytes and packets, sent bytes and packets
            if (m.equals("getTotalStats")) counts = HostTraffic.total();
            else if (m.equals("getIfaceStats")) {
                data.enforceInterface(descriptor);
                counts = HostTraffic.of(java.util.Objects.requireNonNull(data.readString()));
            }
            switch (m) {
                case "getRateLimitCacheConfig": case "getUidStatsForTransport": case "getUidStats": case "getIfaceStats": case "getTotalStats": break;
                default: return super.onTransact(code, data, reply, flags);
            }
            try {
                Class<?> r = null;
                for (java.lang.reflect.Method x : Class.forName(descriptor).getMethods()) if (x.getName().equals(m)) r = x.getReturnType();
                if (r == null || !android.os.Parcelable.class.isAssignableFrom(r)) return super.onTransact(code, data, reply, flags);
                java.lang.reflect.Constructor<?> c = r.getDeclaredConstructors()[0];
                for (java.lang.reflect.Constructor<?> k : r.getDeclaredConstructors())   // one of primitive values only (NetworkStats: not its Parcel's)
                    if (java.util.Arrays.stream(k.getParameterTypes()).allMatch(Class::isPrimitive) && (k.getParameterCount() == 0 || !java.util.Arrays.stream(c.getParameterTypes()).allMatch(Class::isPrimitive))) c = k;
                Object[] a = new Object[c.getParameterCount()];
                for (int i = 0; i < a.length; i++) a[i] = c.getParameterTypes()[i] == long.class ? -1L : c.getParameterTypes()[i] == int.class ? (Object) 0 : c.getParameterTypes()[i] == boolean.class ? (Object) false : null;
                c.setAccessible(true);
                if (counts != null) for (int i = 0; i < a.length; i++) a[i] = counts[i];
                Object o = c.newInstance(a);
                if (SEEN.add("netstats/" + m)) D.log("stand-in: netstats " + m + (counts == null ? ": " + o : ": the kernel's counters"));
                reply.writeNoException();
                reply.writeTypedObject((android.os.Parcelable) o, 0);
                return true;
            } catch (ReflectiveOperationException e) { throw new IllegalStateException(e); }
        }
    }

    /** what NetworkStatsService gives a provider of statistics: nothing is recorded here, so nothing it tells is kept */
    static final class NetstatsProviderCallback extends android.net.netstats.provider.INetworkStatsProviderCallback.Stub {
        @Override public void notifyStatsUpdated(int token, android.net.NetworkStats iface, android.net.NetworkStats uid) { }
        @Override public void notifyAlertReached() { }
        @Override public void notifyWarningReached() { }
        @Override public void notifyLimitReached() { }
        @Override public void unregister() { }
    }

    /** a session of NetworkStatsService with nothing recorded (no BPF programs), keeping its permission checks */
    static final class NetstatsSession extends android.net.INetworkStatsSession.Stub {
        private static final long NET_BUCKET = 3600_000L, UID_BUCKET = 2 * 3600_000L;
        private final String pkg;
        NetstatsSession(String pkg) { this.pkg = pkg; }
        private void check(android.net.NetworkTemplate t) {
            if (t.getWifiNetworkKeys().isEmpty() || t.getMatchRule() == android.net.NetworkTemplate.MATCH_TEST) return;
            int u = getCallingUid();   // LocationPermissionChecker.checkCallersLocationPermission: the permission, then the app op
            if (SystemServices.ctx.checkPermission(android.Manifest.permission.ACCESS_FINE_LOCATION, -1, u) != android.content.pm.PackageManager.PERMISSION_GRANTED
                    || SystemServices.ctx.getSystemService(android.app.AppOpsManager.class).noteOpNoThrow(android.app.AppOpsManager.OPSTR_FINE_LOCATION, u, pkg, null, null) != android.app.AppOpsManager.MODE_ALLOWED)
                throw new SecurityException("Access fine location is required when querying with wifi network keys, make sure the app has the necessary permissions and the location toggle is on.");
        }
        private static android.net.NetworkStats network(long start, long end) {
            android.net.NetworkStats s = new android.net.NetworkStats(end - start, 1);
            return s.insertEntry(new android.net.NetworkStats.Entry(android.net.NetworkStats.IFACE_ALL, android.net.NetworkStats.UID_ALL,
                    android.net.NetworkStats.SET_ALL, android.net.NetworkStats.TAG_NONE, android.net.NetworkStats.METERED_ALL,
                    android.net.NetworkStats.ROAMING_ALL, android.net.NetworkStats.DEFAULT_NETWORK_ALL, 0, 0, 0, 0, 0));
        }
        @Override public android.net.NetworkStats getDeviceSummaryForNetwork(android.net.NetworkTemplate t, long start, long end) { check(t); return network(start, end); }
        @Override public android.net.NetworkStats getSummaryForNetwork(android.net.NetworkTemplate t, long start, long end) { check(t); return network(start, end); }
        @Override public android.net.NetworkStatsHistory getHistoryForNetwork(android.net.NetworkTemplate t, int fields) { check(t); return new android.net.NetworkStatsHistory(NET_BUCKET, 0, fields); }
        @Override public android.net.NetworkStatsHistory getHistoryIntervalForNetwork(android.net.NetworkTemplate t, int fields, long start, long end) { check(t); return new android.net.NetworkStatsHistory(NET_BUCKET, 0, fields); }
        @Override public android.net.NetworkStats getSummaryForAllUid(android.net.NetworkTemplate t, long start, long end, boolean tags) { check(t); return new android.net.NetworkStats(end - start, 0); }
        @Override public android.net.NetworkStats getTaggedSummaryForAllUid(android.net.NetworkTemplate t, long start, long end) { check(t); return new android.net.NetworkStats(end - start, 0); }
        @Override public android.net.NetworkStatsHistory getHistoryForUid(android.net.NetworkTemplate t, int u, int set, int tag, int fields) { check(t); return new android.net.NetworkStatsHistory(UID_BUCKET, 0, fields); }
        @Override public android.net.NetworkStatsHistory getHistoryIntervalForUid(android.net.NetworkTemplate t, int u, int set, int tag, int fields, long start, long end) {
            check(t);
            if (tag != android.net.NetworkStats.TAG_NONE && u != getCallingUid())
                throw new SecurityException("Calling package " + pkg + " cannot access tag information from a different uid");
            return new android.net.NetworkStatsHistory(UID_BUCKET, 0, fields);
        }
        @Override public int[] getRelevantUids() { return new int[0]; }
        @Override public void close() { }
    }

    /** installd as far as the services need it, app data without chown. An app's data of user 0 lives in AHL_APPS/PKG, which its
     *  sandbox binds as /data/user/0/PKG; here those paths are links to it, so that the services see the app's data. Every other
     *  call as a stand-in */
    static final class Installd extends StandIn {
        Installd(java.util.Set<String> zero) { super("installd", "android.os.IInstalld", zero); }
        @Override protected boolean onTransact(int code, android.os.Parcel data, android.os.Parcel reply, int flags) throws android.os.RemoteException {
            String m = method("android.os.IInstalld", code);
            try {
                switch (m) {
                    case "createAppData": case "createAppDataBatched": createAppData(m, data, reply); return true;
                    case "destroyAppData": {
                        data.enforceInterface("android.os.IInstalld");
                        data.readString();   // uuid: the internal volume only
                        String pkg = data.readString();
                        int user = data.readInt(), fl = data.readInt();
                        if ((fl & 1) != 0) remove(user, pkg, false);   // FLAG_STORAGE_DE
                        // with DE: its profiles, unless FLAG_CLEAR_APP_DATA_KEEP_ART_PROFILES
                        if ((fl & 1) != 0 && (fl & 0x20000) == 0) removeProfiles(user, pkg);
                        if ((fl & 2) != 0) remove(user, pkg, true);    // FLAG_STORAGE_CE
                        if ((fl & 4) != 0) for (String t : new String[] {"data", "media", "obb"}) deleteExternal(external(user, t, pkg));   // FLAG_STORAGE_EXTERNAL
                        // all of user 0's data: the app's place goes with it, also the root of its sandbox's /data
                        if (user == 0 && (fl & 3) == 3) {
                            HeldDir.deleteLinked(java.nio.file.Paths.get(System.getenv("AHL_APPS"), pkg));
                        }
                        D.log("stand-in: installd destroyAppData " + pkg + " user " + user + " flags " + fl);
                        reply.writeNoException();
                        return true;
                    }
                    case "clearAppData": {
                        data.enforceInterface("android.os.IInstalld");
                        data.readString();   // uuid: the internal volume only
                        String pkg = data.readString();
                        int user = data.readInt(), fl = data.readInt();
                        // as InstalldNativeService::clearAppData; in the shared storage Android/data/PKG's and Android/media/PKG's, not obb
                        String sub = (fl & 0x10) != 0 ? "cache" : (fl & 0x20) != 0 ? "code_cache" : null;
                        if ((fl & 4) != 0 && (fl & 0x20) == 0) for (String t : sub == null ? new String[] {"data", "media"} : new String[] {"data"}) {
                            deleteContents(external(user, t, pkg), sub);
                        }
                        for (boolean ce : new boolean[] {true, false}) {
                            if ((fl & (ce ? 2 : 1)) == 0) continue;
                            java.nio.file.Path d = user == 0 ? shared(pkg, ce) : dir(user, pkg, ce);
                            deleteContents(d, sub);
                            if (sub == null) caches(d);   // an app cleared has them again at once
                        }
                        D.log("stand-in: installd clearAppData " + pkg + " user " + user + " flags " + fl);
                        reply.writeNoException();
                        return true;
                    }
                    case "rmPackageDir": {
                        data.enforceInterface("android.os.IInstalld");
                        String pkg = data.readString();
                        java.nio.file.Path d = java.nio.file.Paths.get(data.readString());
                        // a package's directory or a staged session's
                        if (!d.isAbsolute() || !d.normalize().equals(d) || !d.startsWith("/data/app") && !d.startsWith("/data/app-staging") || d.getNameCount() < 3) {
                            reply.writeException(new IllegalArgumentException("not a package directory: " + d));
                            return true;
                        }
                        HeldDir.deleteTree(d);
                        D.log("stand-in: installd rmPackageDir " + pkg + " " + d);
                        reply.writeNoException();
                        return true;
                    }
                    case "createOatDirs": {
                        // as InstalldNativeService::createOatDirs, without chown (the sandbox maps one uid)
                        data.enforceInterface("android.os.IInstalld");
                        String pkg = data.readString(), oat = data.readString();
                        java.util.List<String> subs = data.createStringArrayList();
                        if (!apkPath(oat, 2)) { reply.writeException(new android.os.ServiceSpecificException(0, "Invalid path " + oat)); return true; }
                        java.nio.file.Path d = java.nio.file.Paths.get(oat);
                        prepareDir(d);
                        for (String sub : subs) {
                            java.nio.file.Path s = java.nio.file.Paths.get(sub);
                            if (s.isAbsolute()) { reply.writeException(new android.os.ServiceSpecificException(0, "Invalid oat sub directory " + sub)); return true; }
                            java.nio.file.Path c = d;
                            for (java.nio.file.Path part : s) {
                                if (part.toString().equals("..")) { reply.writeException(new android.os.ServiceSpecificException(0, "Invalid oat sub directory " + sub)); return true; }
                                prepareDir(c = c.resolve(part));
                            }
                        }
                        D.log("stand-in: installd createOatDirs " + pkg + " " + oat + " " + subs);
                        reply.writeNoException();
                        return true;
                    }
                    case "linkFile": {
                        // as InstalldNativeService::linkFile
                        data.enforceInterface("android.os.IInstalld");
                        String pkg = data.readString(), rel = data.readString(), from = data.readString() + "/" + rel, to = data.readString() + "/" + rel;
                        if (!apkPath(from, 4) || !apkPath(to, 4)) { reply.writeException(new android.os.ServiceSpecificException(0, "Invalid path " + (apkPath(from, 4) ? to : from))); return true; }
                        try { java.nio.file.Files.createLink(java.nio.file.Paths.get(to), java.nio.file.Paths.get(from)); }
                        catch (java.io.IOException e) { reply.writeException(new android.os.ServiceSpecificException(0, "Failed to link from " + from + " to " + to + ": " + e)); return true; }
                        if (SEEN.add("installd/linkFile")) D.log("stand-in: installd linkFile " + pkg + " " + rel);
                        reply.writeNoException();
                        return true;
                    }
                    case "copyAppDataPath": case "moveAppDataPath": {
                        // FileService's only operation: into the Private Compute Core, which has no data here; oneway, so the callback tells it
                        data.enforceInterface("android.os.IInstalld");
                        data.readString(); data.readString(); data.readString(); data.readInt(); data.readInt(); data.readString(); data.readInt(); data.readInt();
                        android.os.IInstalld.IAppDataOperationCallback.Stub.asInterface(data.readStrongBinder()).onStatusChanged(
                                android.os.IInstalld.IAppDataOperationCallback.STATUS_FAILURE, "no data of the Private Compute Core", null);
                        return true;
                    }
                    case "getAppSize": getAppSize(data, reply); return true;
                    case "getUserSize": getUserSize(data, reply); return true;
                    case "getExternalSize": getExternalSize(data, reply); return true;
                    default: return super.onTransact(code, data, reply, flags);
                }
            } catch (ReflectiveOperationException | java.io.IOException e) { throw new IllegalStateException(e); }
        }

        private void createAppData(String m, android.os.Parcel data, android.os.Parcel reply) throws ReflectiveOperationException, java.io.IOException {
            data.enforceInterface("android.os.IInstalld");
            Class<?> a = Class.forName("android.os.CreateAppDataArgs"), r = Class.forName("android.os.CreateAppDataResult");
            android.os.Parcelable.Creator<?> c = (android.os.Parcelable.Creator<?>) a.getField("CREATOR").get(null);
            Object[] args = m.equals("createAppData") ? new Object[] {data.readTypedObject(c)} : data.createTypedArray(c);
            android.os.Parcelable[] res = new android.os.Parcelable[args.length];
            for (int i = 0; i < args.length; i++) {
                String pkg = (String) a.getField("packageName").get(args[i]);
                int user = a.getField("userId").getInt(args[i]), fl = a.getField("flags").getInt(args[i]);
                res[i] = (android.os.Parcelable) r.getConstructor().newInstance();
                // PackageManager keeps the inodes: a package uninstalled with DELETE_KEEP_DATA has data while one is not 0
                if ((fl & 1) != 0) r.getField("deDataInode").setLong(res[i], make(user, pkg, false));   // FLAG_STORAGE_DE
                if ((fl & 1) != 0) profiles(user, pkg);   // with DE, as installd's prepare_app_profile_dir
                if ((fl & 2) != 0) r.getField("ceDataInode").setLong(res[i], make(user, pkg, true));    // FLAG_STORAGE_CE
            }
            if (SEEN.add("installd/" + m)) D.log("stand-in: installd " + m + " (" + args.length + " packages)");
            reply.writeNoException();
            if (m.equals("createAppData")) reply.writeTypedObject(res[0], 0); else reply.writeTypedArray(res, 0);
        }

        /** installd's validate_apk_path and validate_apk_path_subdirs */
        private static boolean apkPath(String p, int maxSubdirs) {
            for (String dir : new String[] {"/data/app/", "/data/app-staging/", "/data/app-private/", "/data/app-ephemeral/"}) {
                if (!p.startsWith(dir)) continue;
                String[] w = p.substring(dir.length()).split("/", -1);
                int n = 0;
                for (int i = 0; i < w.length; i++) {
                    if (w[i].equals("..")) return false;
                    if (i < w.length - 1 && !w[i].isEmpty()) n++;
                }
                return n <= maxSubdirs;
            }
            return false;
        }

        private static void prepareDir(java.nio.file.Path d) throws java.io.IOException {
            if (!java.nio.file.Files.isDirectory(d, java.nio.file.LinkOption.NOFOLLOW_LINKS)) java.nio.file.Files.createDirectory(d);
            java.nio.file.Files.setPosixFilePermissions(d, java.nio.file.attribute.PosixFilePermissions.fromString("rwxrwx--x"));
        }

        // sizes as InstalldNativeService measures them without quotas; code, data, cache of the internal storage, then of the shared one
        private static final int CODE = 0, DATA = 1, CACHE = 2, EXTERNAL = 3;

        /** collectManualStats: what is in an app's directory is data, its cache directories are cache too */
        private static void measure(java.nio.file.Path p, long[] st, int at) throws java.io.IOException {
            try (HeldDir d = HeldDir.at(p)) {
                if (d == null) return;
                st[at + DATA] += d.size();
                for (String f : d.list()) {
                    if (f.equals("lib") && d.isLink(f)) continue;
                    long n = d.size(f);
                    st[at + DATA] += n;
                    if ((f.equals("cache") || f.equals("code_cache")) && !d.isLink(f)) st[at + CACHE] += n;
                }
            }
        }

        private static long total(java.nio.file.Path p) throws java.io.IOException {
            try (HeldDir d = HeldDir.at(p)) { return d == null ? 0 : d.total(); }
        }

        private static void measure(int user, String pkg, long[] st) throws java.io.IOException {
            for (boolean ce : new boolean[] {true, false}) measure(user == 0 ? shared(pkg, ce) : dir(user, pkg, ce), st, 0);
            st[DATA] += total(curProfiles(user, pkg));
            st[CODE] += total(java.nio.file.Paths.get("/data/misc/profiles/ref", pkg));
            measure(external(user, "data", pkg), st, EXTERNAL);
            st[EXTERNAL + DATA] += total(external(user, "media", pkg));
            st[EXTERNAL + CODE] += total(external(user, "obb", pkg));
        }

        private void getAppSize(android.os.Parcel data, android.os.Parcel reply) throws java.io.IOException {
            data.enforceInterface("android.os.IInstalld");
            data.readString();   // uuid: the internal volume only
            String[] pkgs = data.createStringArray();
            int user = data.readInt();
            data.readInt(); data.readInt(); data.readInt();   // flags (no quota here), appId, pccId
            data.createLongArray();           // ceDataInodes
            long[] st = new long[6];
            for (String c : data.createStringArray()) st[CODE] += HeldDir.size(java.nio.file.Paths.get(c));
            for (String pkg : pkgs) measure(user, pkg, st);
            reply.writeNoException();
            reply.writeLongArray(st);
        }

        private void getUserSize(android.os.Parcel data, android.os.Parcel reply) throws java.io.IOException {
            data.enforceInterface("android.os.IInstalld");
            data.readString();
            int user = data.readInt();   // then flags, appIds, pccIds
            long[] st = new long[6];
            java.util.Set<String> pkgs = new java.util.TreeSet<>();
            for (String d : new String[] {"/data/user/", "/data/user_de/"}) {
                String[] l = new java.io.File(d + user).list();
                if (l != null) pkgs.addAll(java.util.Arrays.asList(l));
            }
            for (String pkg : pkgs) measure(user, pkg, st);
            st[CODE] += total(java.nio.file.Paths.get("/data/app")) + total(java.nio.file.Paths.get("/data/dalvik-cache"));
            // the shared storage as a whole: also files of no app
            long[] x = shared(user);
            st[EXTERNAL + CODE] = x[5];
            st[EXTERNAL + DATA] = x[0];
            reply.writeNoException();
            reply.writeLongArray(st);
        }

        private void getExternalSize(android.os.Parcel data, android.os.Parcel reply) throws java.io.IOException {
            data.enforceInterface("android.os.IInstalld");
            data.readString();
            long[] st = shared(data.readInt());
            reply.writeNoException();
            reply.writeLongArray(st);
        }

        /** a user's shared storage with the desktop's folders it shows: total without obb, audio, video, images, the apps' own, obb */
        private static long[] shared(int user) throws java.io.IOException {
            long[] st = new long[6];
            try (HeldDir top = HeldDir.at(java.nio.file.Paths.get("/data/media/" + user))) {
                if (top == null) return st;
                st[0] = top.size();
                for (String n : top.list()) {
                    if (n.equals("Android")) continue;
                    String desktop = user == 0 && top.isLink(n) ? DesktopFolders.shown().get(n) : null;
                    if (desktop == null) media(top, n, st);
                    else try (HeldDir d = HeldDir.at(java.nio.file.Paths.get(desktop))) {
                        if (d == null) continue;
                        st[0] += d.size();
                        for (String f : d.list()) media(d, f, st);
                    }
                }
                try (HeldDir a = top.dir("Android")) {
                    if (a == null) return st;
                    st[4] = a.total();
                    st[5] = a.size("obb");
                    // ahl sandbox's directory of a uid: its packages' data, media and obb
                    for (String u : a.list()) if (u.startsWith(".uid-")) try (HeldDir uid = a.dir(u)) { if (uid != null) st[5] += uid.size("obb"); }
                    st[4] -= st[5];
                }
            }
            st[0] += st[4];
            return st;
        }

        private static void media(HeldDir in, String name, long[] st) {
            in.walk(name, (file, stat) -> {
                long n = stat.st_blocks * 512;
                st[0] += n;
                String type = android.system.OsConstants.S_ISREG(stat.st_mode) ? android.media.MediaFile.getMimeTypeForFile(file) : "";
                if (type.startsWith("audio/")) st[1] += n; else if (type.startsWith("video/")) st[2] += n; else if (type.startsWith("image/")) st[3] += n;
            });
        }

        private static java.nio.file.Path external(int user, String type, String pkg) {
            return java.nio.file.Paths.get("/data/media/" + user + "/Android/" + type + "/" + pkg);
        }

        private static java.nio.file.Path dir(int user, String pkg, boolean ce) {
            return java.nio.file.Paths.get("/data/" + (ce ? "user/" : "user_de/") + user + "/" + pkg);
        }

        /** the app's data directory; for user 0 the one its sandbox sees, with a link to it at dir */
        private static long make(int user, String pkg, boolean ce) throws java.io.IOException {
            java.nio.file.Path d = dir(user, pkg, ce);
            if (user != 0) { java.nio.file.Files.createDirectories(d); caches(d); return inode(d); }
            java.nio.file.Path real = shared(pkg, ce);
            directory(real);
            caches(real);
            if (!java.nio.file.Files.isSymbolicLink(d)) {
                if (java.nio.file.Files.isDirectory(d)) HeldDir.deleteTree(d);   // an empty double of an earlier stand-in: the app never saw it
                // /data/user/0 is a link to /data/data, which createDirectories takes for a file
                if (!java.nio.file.Files.isDirectory(d.getParent())) java.nio.file.Files.createDirectories(d.getParent());
                java.nio.file.Files.createSymbolicLink(d, real);
            }
            return inode(real);
        }
        /** its cache directories, as installd's createAppDataDirs (02771; their group has no counterpart: the world's processes are one user's) */
        private static void caches(java.nio.file.Path d) throws java.io.IOException {
            if (java.nio.file.Files.isDirectory(d.resolve("cache")) && java.nio.file.Files.isDirectory(d.resolve("code_cache"))) return;
            try (HeldDir h = HeldDir.at(d)) {
                if (h != null) for (String n : new String[] {"cache", "code_cache"}) try (HeldDir c = h.make(n)) { if (c != null) c.chmod(02771); }
            }
        }
        private static long inode(java.nio.file.Path p) throws java.io.IOException {
            try { return android.system.Os.stat(p.toString()).st_ino; } catch (android.system.ErrnoException e) { throw new java.io.IOException(p + ": " + e); }
        }

        private static java.nio.file.Path shared(String pkg, boolean ce) {
            return java.nio.file.Paths.get(System.getenv("AHL_APPS"), pkg, ce ? "ce" : "de");
        }

        /** An app's profile directories as installd's prepare_app_profile_dir; for user 0 the current ones are AHL_APPS/PKG/prof
         *  where the sandbox has them, with a link here because artd reads them by the device's path */
        private static void profiles(int user, String pkg) throws java.io.IOException {
            java.nio.file.Path cur = curProfiles(user, pkg);
            if (user != 0) prepare(cur, 0700);
            else {
                java.nio.file.Path real = java.nio.file.Paths.get(System.getenv("AHL_APPS"), pkg, "prof");
                prepare(real, 0700);
                if (!java.nio.file.Files.isSymbolicLink(cur)) {
                    if (java.nio.file.Files.isDirectory(cur)) HeldDir.deleteTree(cur);   // no app wrote to one here
                    java.nio.file.Files.createDirectories(cur.getParent());
                    java.nio.file.Files.createSymbolicLink(cur, real);
                }
            }
            prepare(java.nio.file.Paths.get("/data/misc/profiles/ref", pkg), 0770);
        }
        private static java.nio.file.Path curProfiles(int user, String pkg) {
            return java.nio.file.Paths.get("/data/misc/profiles/cur/" + user + "/" + pkg);
        }
        private static void prepare(java.nio.file.Path d, int mode) throws java.io.IOException {
            directory(d);
            try (HeldDir h = HeldDir.at(d)) { if (h != null) h.chmod(mode); }
        }
        private static void directory(java.nio.file.Path d) throws java.io.IOException {
            if (!java.nio.file.Files.isDirectory(d)) java.nio.file.Files.createDirectories(d);
        }
        private static void removeProfiles(int user, String pkg) throws java.io.IOException {
            if (user == 0) HeldDir.deleteLinked(java.nio.file.Paths.get(System.getenv("AHL_APPS"), pkg, "prof"));
            HeldDir.deleteLinked(curProfiles(user, pkg));
            HeldDir.deleteTree(java.nio.file.Paths.get("/data/misc/profiles/ref", pkg));
        }

        private static void remove(int user, String pkg, boolean ce) throws java.io.IOException {
            java.nio.file.Path d = dir(user, pkg, ce);
            if (java.nio.file.Files.isSymbolicLink(d)) java.nio.file.Files.delete(d); else HeldDir.deleteTree(d);
            if (user == 0) HeldDir.deleteLinked(shared(pkg, ce));
        }
    }

    /** an app's directory of the shared storage: of user 0 a link to a hidden directory of the app's uid (ahl sandbox appzygote), which
     *  rmdir of a link refuses (ENOTDIR), so the hidden ones go too */
    static void deleteExternal(java.nio.file.Path p) throws java.io.IOException {
        String type = p.getParent().getFileName().toString();
        try (HeldDir android = HeldDir.at(p.getParent().getParent())) {
            if (android == null) return;
            for (String u : android.list()) if (u.startsWith(".uid-"))
                try (HeldDir uid = android.dir(u); HeldDir t = uid == null ? null : uid.dir(type)) { if (t != null) t.remove(p.getFileName().toString()); }
            try (HeldDir t = android.dir(type)) { if (t != null) t.remove(p.getFileName().toString()); }
        }
    }

    /** what is in an app's directory d (its own place or ahl sandbox's link), or in its directory sub */
    private static void deleteContents(java.nio.file.Path d, String sub) throws java.io.IOException {
        try (HeldDir h = HeldDir.at(d); HeldDir s = h == null || sub == null ? null : h.dir(sub)) {
            HeldDir x = sub == null ? h : s;
            if (x != null) x.clear();
        }
    }
}

package ahl;

/**
 * Stand-ins of the device-ART broker (AHL draft 7.2 §4: named gaps, no silent second boot) for native services and HAL
 * instances below AOSP's system services that AHL does not run yet (data/system-services.txt names each and why). A
 * stand-in answers the methods its line names (zero:M,N,... or zero:* for all) without an exception and with zero values;
 * every other method fails with EX_UNSUPPORTED_OPERATION (draft 7.2 §4: what is not implemented fails), so that the caller
 * sees the gap instead of a silent success. Each method is logged once. Installd, Vold, Netstats and Netd answer the calls the
 * services depend on.
 */
final class StandIns {
    private static final java.util.Set<String> SEEN = java.util.concurrent.ConcurrentHashMap.newKeySet();

    /** the stand-in for the service name with the AIDL interface descriptor; zero: the methods it answers with zero values
     *  (null: all of them) */
    static android.os.IBinder of(String name, String descriptor, java.util.Set<String> zero) {
        switch (name) {
            case "installd": return new Installd(zero);
            case "vold": return new Vold(zero);
            case "netstats": return new Netstats(descriptor, zero);
            case "netd": return new Netd(descriptor, zero);
            default: return new StandIn(name, descriptor, zero);
        }
    }

    /** the methods of a list line's word zero:M,N,... (zero:* all, null) */
    static java.util.Set<String> zero(String word) {
        if (!word.startsWith("zero:")) throw new IllegalArgumentException("stand-in without zero:METHODS: " + word);
        String l = word.substring(5);
        return l.equals("*") ? null : new java.util.HashSet<>(java.util.Arrays.asList(l.split(",")));
    }

    /** a stand-in for a native service or HAL instance: the methods of zero answered without an exception and with zero/null
     *  values, every other one with EX_UNSUPPORTED_OPERATION */
    static class StandIn extends android.os.Binder {
        private final String name;
        private final java.util.Set<String> zero;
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
            if (SEEN.add(name + "/" + code)) D.log("stand-in: " + name + " " + m + " from uid " + getCallingUid() + (answered ? "" : ": unsupported"));
            if (reply == null) return true;   // oneway
            if (!answered) {
                reply.writeException(new UnsupportedOperationException("AHL stand-in " + name + ": " + m + " is not implemented"));
                return true;
            }
            // zero values: 8 zero bytes read as 0, false, null, an empty array or 0L (Java proxies read zeros past the end
            // anyway; native ones fail there)
            reply.writeNoException(); reply.writeLong(0);
            return true;
        }
    }

    /** names of the transaction codes of an AIDL interface (its Stub's TRANSACTION_ fields), for the log */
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

    /** vold as far as the services need it (AHL draft 7.1 §4: vold is a stand-in): AHL's /data has no per-user file-based
     *  encryption (named limit). As vold after a boot, it knows of no unlocked CE storage (getUnlockedUsers: none,
     *  StorageManagerService.restoreCeUnlockedUsers): LockSettingsService unlocks it, as on a device without file-based
     *  encryption (StorageManagerService.unlockCeStorage): an unsecured user at its boot with the synthetic password, a
     *  secured one once its credential is verified; until then the user is locked (direct boot). prepareUserStorage makes the user's directories of the
     *  internal volume as vold's fscrypt_prepare_user_storage does (FsCrypt.cpp, without key policy and chown).
     *  The shared storage is vold's emulated volume of /data/media (VolumeManager::createEmulatedVolumesForUser), told to the
     *  listener as vold tells it: created when a user starts ("emulated;USER"), mounted on StorageManagerService's mount
     *  (EmulatedVolume::doMount: internal path /data/media, path /storage/emulated, then mounted), unmounted, destroyed when
     *  the user stops; reset forgets them. There is no /dev/fuse and no mount in a sandbox: mount hands the callback
     *  (onVolumeChecking) one end of a socket pair as the FUSE device, and StorageManagerService starts MediaProvider's FUSE
     *  daemon on it (AHL 8.3 §15, packages-providers-MediaProvider-0001); the other end is the kernel's. The sandboxes show
     *  the directory itself (device-world.sh, box.sh appzygote). setupAppDir makes an app's directory in it. getStorageSize
     *  is the size of /data's file system. Every other
     *  call as a stand-in */
    static final class Vold extends StandIn {
        Vold(java.util.Set<String> zero) { super("vold", "android.os.IVold", zero); }
        private android.os.IVoldListener listener;
        private final java.util.Set<Integer> users = new java.util.HashSet<>();   // whose emulated volume exists
        private final java.util.Map<String, java.io.FileDescriptor> sessions = new java.util.HashMap<>();   // volume: the kernel's end of its FUSE session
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
                    if (reply != null) reply.writeException(new IllegalArgumentException("AHL stand-in vold: " + m + " of no emulated volume"));
                    return true;
                default: break;
            }
            if (m.equals("getUnlockedUsers")) {
                data.enforceInterface("android.os.IVold");
                reply.writeNoException();
                reply.writeIntArray(new int[0]);
                return true;
            }
            if (m.equals("getStorageSize")) {
                // vold's GetStorageSize is the size of the block device /data is on, which no sandbox reads: the size of
                // /data's file system (StorageStatsService.getTotalBytes asks for it where that is above 512 GB)
                data.enforceInterface("android.os.IVold");
                reply.writeNoException();
                reply.writeLong(new java.io.File("/data").getTotalSpace());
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

        /** as EmulatedVolume::doMount: checking, the FUSE session through the callback, mounted (else unmountable, EIO) */
        private void mount(String id, android.os.IVoldMountCallback cb, android.os.Parcel reply) {
            final int u = user(id);
            synchronized (this) {
                if (!users.contains(u)) {
                    reply.writeException(new IllegalArgumentException("AHL stand-in vold: mount of no emulated volume"));
                    return;
                }
            }
            tell(l -> l.onVolumeStateChanged(id, android.os.IVold.VOLUME_STATE_CHECKING, u));
            tell(l -> l.onVolumeInternalPathChanged(id, "/data/media"));
            tell(l -> l.onVolumePathChanged(id, "/storage/emulated"));
            final boolean ok = cb == null || session(id, cb);   // not under the lock: the daemon's start may call vold
            tell(l -> l.onVolumeStateChanged(id, ok ? android.os.IVold.VOLUME_STATE_MOUNTED : android.os.IVold.VOLUME_STATE_UNMOUNTABLE, u));
            D.log("stand-in: vold mount " + id + (ok ? "" : ": unmountable"));
            if (ok) reply.writeNoException();
            else reply.writeException(new android.os.ServiceSpecificException(android.system.OsConstants.EIO, "AHL stand-in vold: no FUSE session of " + id));
        }

        /** AHL 8.3 §15: a socket pair instead of /dev/fuse, one end to the daemon, the kernel's kept until the unmount */
        private boolean session(String id, android.os.IVoldMountCallback cb) {
            final java.io.FileDescriptor k = new java.io.FileDescriptor(), d = new java.io.FileDescriptor();
            final String test = System.getenv("AHL_TEST_FUSE");
            try {
                android.system.Os.socketpair(android.system.OsConstants.AF_UNIX, android.system.OsConstants.SOCK_SEQPACKET | android.system.OsConstants.SOCK_CLOEXEC, 0, k, d);
                if (test != null) handOver(test, id, k);   // a test's FUSE client (tests/smoke/fuse.sh), never set otherwise; it sends INIT
                else android.system.Os.write(k, INIT, 0, INIT.length);   // as the mount does
                if (!cb.onVolumeChecking(d, "/storage/emulated", "/data/media")) throw new java.io.IOException("StorageManagerService started no session");
                if (test == null) D.log("stand-in: vold " + id + ": FUSE session, " + initReply(k));
                synchronized (this) { close(sessions.put(id, k)); }
                return true;
            } catch (Exception e) {
                D.warn("stand-in: vold " + id + ": no FUSE session: " + e);
                close(k);
                return false;
            } finally {
                close(d);
            }
        }

        /** FUSE_INIT 7.39: async reads, O_TRUNC with the open, READDIRPLUS, parallel lookups; no passthrough while no one takes
         *  the descriptors (with it MediaProvider opens every file through /mnt/user, which its sandbox has not) */
        private static final byte[] INIT = java.nio.ByteBuffer.allocate(104).order(java.nio.ByteOrder.LITTLE_ENDIAN)
                .putInt(104).putInt(26).putLong(1).putLong(0).putInt(0).putInt(0).putInt(0).putInt(0)
                .putInt(7).putInt(39).putInt(0).putInt(1 | 1 << 3 | 1 << 13 | 1 << 18).array();

        /** the daemon's answer to INIT, for the log; an error or none within 5 s fails the session */
        private static String initReply(java.io.FileDescriptor k) throws Exception {
            final android.system.StructPollfd p = new android.system.StructPollfd();
            p.fd = k; p.events = (short) android.system.OsConstants.POLLIN;
            if (android.system.Os.poll(new android.system.StructPollfd[] {p}, 5000) != 1) throw new java.io.IOException("no answer to INIT");
            final byte[] b = new byte[256];
            final int n = android.system.Os.read(k, b, 0, b.length);
            final java.nio.ByteBuffer r = java.nio.ByteBuffer.wrap(b, 0, n).order(java.nio.ByteOrder.LITTLE_ENDIAN);
            if (n < 40 || r.getInt(4) != 0 || r.getLong(8) != 1) throw new java.io.IOException("INIT answered with " + n + " bytes, error " + (n >= 8 ? r.getInt(4) : 0));
            return "MediaProvider's daemon " + r.getInt(16) + "." + r.getInt(20) + ", flags 0x" + Integer.toHexString(r.getInt(28)) + ", max_write " + r.getInt(36);
        }

        /** k with the volume's id to the socket at path (SCM_RIGHTS) */
        private static void handOver(String path, String id, java.io.FileDescriptor k) throws java.io.IOException {
            try (android.net.LocalSocket s = new android.net.LocalSocket(android.net.LocalSocket.SOCKET_STREAM)) {
                s.connect(new android.net.LocalSocketAddress(path, android.net.LocalSocketAddress.Namespace.FILESYSTEM));
                s.setFileDescriptorsForSend(new java.io.FileDescriptor[] {k});
                s.getOutputStream().write((id + "\n").getBytes(java.nio.charset.StandardCharsets.UTF_8));
            }
        }

        private static void close(java.io.FileDescriptor f) {
            if (f != null && f.valid()) try { android.system.Os.close(f); } catch (android.system.ErrnoException e) { }
        }

        /** the emulated volumes' calls (above); false: not one of an emulated volume */
        private synchronized boolean volume(String m, android.os.Parcel data) {
            switch (m) {
                case "setListener":
                    listener = android.os.IVoldListener.Stub.asInterface(data.readStrongBinder());
                    return true;
                case "reset":
                    users.clear();
                    for (java.io.FileDescriptor k : sessions.values()) close(k);
                    sessions.clear();
                    return true;
                case "onUserStarted": {
                    final int u = data.readInt();
                    if (!users.add(u)) return true;
                    new java.io.File("/data/media/" + u).mkdirs();
                    D.log("stand-in: vold emulated;" + u + " created (/data/media/" + u + ")");
                    tell(l -> l.onVolumeCreated("emulated;" + u, android.os.IVold.VOLUME_TYPE_EMULATED, null, null, u));
                    tell(l -> l.onVolumeStateChanged("emulated;" + u, android.os.IVold.VOLUME_STATE_UNMOUNTED, u));
                    return true;
                }
                case "onUserStopped": {
                    final int u = data.readInt();
                    close(sessions.remove("emulated;" + u));
                    if (users.remove(u)) tell(l -> l.onVolumeDestroyed("emulated;" + u));
                    return true;
                }
                case "unmount": {
                    final String id = data.readString();
                    final int u = user(id);
                    if (!users.contains(u)) return false;
                    tell(l -> l.onVolumeStateChanged(id, android.os.IVold.VOLUME_STATE_EJECTING, u));
                    close(sessions.remove(id));   // the daemon's session ends, as with the unmount of its FUSE file system
                    tell(l -> l.onVolumeStateChanged(id, android.os.IVold.VOLUME_STATE_UNMOUNTED, u));
                    D.log("stand-in: vold " + m + " " + id);
                    return true;
                }
                case "setupAppDir": {
                    // as VolumeManager::setupAppDir: an app's directory below Android/ of an emulated volume, made (no
                    // owner here: the sandbox maps one uid); the path names the user's /storage/emulated/USER and ends with
                    // a slash (StorageManagerService.mkdirs)
                    String path = data.readString();
                    if (path.endsWith("/")) path = path.substring(0, path.length() - 1);
                    java.nio.file.Path p = java.nio.file.Paths.get(path).normalize();
                    if (!p.toString().equals(path) || !p.startsWith("/storage/emulated") || p.getNameCount() < 6 || !p.getName(3).toString().equals("Android")) return false;
                    new java.io.File(path).mkdirs();
                    return true;
                }
                default: return false;
            }
        }
    }

    /** netstats (NetworkStatsService lives in service-connectivity, whose native library needs BPF: C1) as far as TrafficStats
     *  needs it: getRateLimitCacheConfig a config with the cache off (its defaults), get*Stats a StatsResult of
     *  TrafficStats.UNSUPPORTED (-1, no traffic accounting without BPF), getUidStatsForTransport an empty NetworkStats (no
     *  traffic counted: BatteryStats asks for the Wi-Fi uids' traffic when the device has Wi-Fi), incrementOperationCount
     *  with NetworkStatsService's checks and nothing counted (DownloadProvider's DownloadThread counts each download: the
     *  counts would only show in the stats, which there are none of), openSession and openSessionForUsageStats a session
     *  over no recorded traffic (NetstatsSession). Every other call as a stand-in */
    /** the networks ConnectivityService gives netd, before it tells anyone of them, for ahl_resolv (resolv_device.c):
     *  /data/misc/net/networks, "default NETID" if there is one, then "NETID IFINDEX" (0: no interface here) per network */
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
                default: return super.onTransact(code, data, reply, flags);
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

    static final class Netstats extends StandIn {
        private final String descriptor;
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
            if (!m.equals("getRateLimitCacheConfig") && !m.equals("getUidStatsForTransport") && !(m.startsWith("get") && m.endsWith("Stats") && !m.equals("getDataLayerSnapshotForUid")))
                return super.onTransact(code, data, reply, flags);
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
                Object o = c.newInstance(a);
                if (SEEN.add("netstats/" + m)) D.log("stand-in: netstats " + m + ": " + o);
                reply.writeNoException();
                reply.writeTypedObject((android.os.Parcelable) o, 0);
                return true;
            } catch (ReflectiveOperationException e) { throw new IllegalStateException(e); }
        }
    }

    /** a session of NetworkStatsService with nothing recorded (no counting without its BPF programs, AHL 8.3 §9): its
     *  answers before the first poll, with its checks (enforceTemplatePermissions, tags of another uid) */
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

    /** installd as far as the services need it (AHL draft 7.2 §4: IInstalld minimal answer, app data without chown). An app's
     *  data of user 0 has one place: AHL_APPS/PKG/ce and de, which its sandbox binds as /data/user/0/PKG and
     *  /data/user_de/0/PKG (box.sh zygote); here those two paths are links to them, so that the services see the app's own
     *  data. createAppData and createAppDataBatched make the directories (and answer their inodes), destroyAppData removes
     *  them (all of user 0's: AHL_APPS/PKG), clearAppData empties them, rmPackageDir removes a package's code directory
     *  under /data/app (installd's checks: validate_apk_path), createOatDirs and linkFile prepare a session that inherits
     *  an installed package's files (install -p); other users' data stays under
     *  /data, which no app sees. Every other call as a stand-in */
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
                        // with DE: its profiles, as installd's destroy_app_current_profiles and destroy_app_reference_profile,
                        // unless FLAG_CLEAR_APP_DATA_KEEP_ART_PROFILES
                        if ((fl & 1) != 0 && (fl & 0x20000) == 0) removeProfiles(user, pkg);
                        if ((fl & 2) != 0) remove(user, pkg, true);    // FLAG_STORAGE_CE
                        if ((fl & 4) != 0) for (String t : new String[] {"data", "media", "obb"}) deleteExternal(external(user, t, pkg));   // FLAG_STORAGE_EXTERNAL
                        // all of user 0's data: the app's place goes with it, the root of its sandbox's /data too (box.sh appzygote)
                        if (user == 0 && (fl & 3) == 3) {
                            deleteLinked(java.nio.file.Paths.get(System.getenv("AHL_APPS"), pkg));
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
                        // as InstalldNativeService::clearAppData: the contents of CE and DE, or only their cache or code_cache
                        // (FLAG_CLEAR_CACHE_ONLY 0x10, FLAG_CLEAR_CODE_CACHE_ONLY 0x20); in the shared storage
                        // (FLAG_STORAGE_EXTERNAL) Android/data/PKG's contents or only its cache, and Android/media/PKG's (not obb)
                        String sub = (fl & 0x10) != 0 ? "cache" : (fl & 0x20) != 0 ? "code_cache" : null;
                        if ((fl & 4) != 0 && (fl & 0x20) == 0) for (String t : sub == null ? new String[] {"data", "media"} : new String[] {"data"}) {
                            java.io.File[] l = (sub == null ? external(user, t, pkg) : external(user, t, pkg).resolve(sub)).toFile().listFiles();
                            if (l != null) for (java.io.File f : l) deleteTree(f.toPath());
                        }
                        for (boolean ce : new boolean[] {true, false}) {
                            if ((fl & (ce ? 2 : 1)) == 0) continue;
                            java.nio.file.Path d = user == 0 ? shared(pkg, ce) : dir(user, pkg, ce);
                            if (sub != null) d = d.resolve(sub);
                            java.io.File[] l = d.toFile().listFiles();
                            if (l != null) for (java.io.File f : l) deleteTree(f.toPath());
                        }
                        D.log("stand-in: installd clearAppData " + pkg + " user " + user + " flags " + fl);
                        reply.writeNoException();
                        return true;
                    }
                    case "rmPackageDir": {
                        data.enforceInterface("android.os.IInstalld");
                        String pkg = data.readString();
                        java.nio.file.Path d = java.nio.file.Paths.get(data.readString());
                        java.nio.file.Path app = java.nio.file.Paths.get("/data/app");
                        if (!d.isAbsolute() || !d.normalize().equals(d) || !d.startsWith(app) || d.getNameCount() < 3) {
                            reply.writeException(new IllegalArgumentException("not a package directory: " + d));
                            return true;
                        }
                        deleteTree(d);
                        D.log("stand-in: installd rmPackageDir " + pkg + " " + d);
                        reply.writeNoException();
                        return true;
                    }
                    case "createOatDirs": {
                        // as InstalldNativeService::createOatDirs (a session that inherits an installed package's compiled
                        // code links it into its staging directory): the oat directory and its sub-directories, mode 0771;
                        // no chown, the sandbox maps one uid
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
                        // as InstalldNativeService::linkFile: a hard link of an inherited file into the session's directory
                        data.enforceInterface("android.os.IInstalld");
                        String pkg = data.readString(), rel = data.readString(), from = data.readString() + "/" + rel, to = data.readString() + "/" + rel;
                        if (!apkPath(from, 4) || !apkPath(to, 4)) { reply.writeException(new android.os.ServiceSpecificException(0, "Invalid path " + (apkPath(from, 4) ? to : from))); return true; }
                        try { java.nio.file.Files.createLink(java.nio.file.Paths.get(to), java.nio.file.Paths.get(from)); }
                        catch (java.io.IOException e) { reply.writeException(new android.os.ServiceSpecificException(0, "Failed to link from " + from + " to " + to + ": " + e)); return true; }
                        if (SEEN.add("installd/linkFile")) D.log("stand-in: installd linkFile " + pkg + " " + rel);
                        reply.writeNoException();
                        return true;
                    }
                    case "getAppSize": getAppSize(data, reply); return true;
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
                // the inodes of the directories, as installd answers: PackageManager keeps them (a package uninstalled
                // with DELETE_KEEP_DATA has data while one is not 0, PackageUserState.dataExists)
                if ((fl & 1) != 0) r.getField("deDataInode").setLong(res[i], make(user, pkg, false));   // FLAG_STORAGE_DE
                if ((fl & 1) != 0) profiles(user, pkg);   // with DE, as installd's prepare_app_profile_dir
                if ((fl & 2) != 0) r.getField("ceDataInode").setLong(res[i], make(user, pkg, true));    // FLAG_STORAGE_CE
            }
            if (SEEN.add("installd/" + m)) D.log("stand-in: installd " + m + " (" + args.length + " packages)");
            reply.writeNoException();
            if (m.equals("createAppData")) reply.writeTypedObject(res[0], 0); else reply.writeTypedArray(res, 0);
        }

        /** installd's validate_apk_path (maxSubdirs 2) and validate_apk_path_subdirs (4): under one of the APK directories
         *  of /data, no "..", at most maxSubdirs directories below it */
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

        /** fs_prepare_dir with mode 0771 (S_IRWXU | S_IRWXG | S_IXOTH), without the owner */
        private static void prepareDir(java.nio.file.Path d) throws java.io.IOException {
            if (!java.nio.file.Files.isDirectory(d, java.nio.file.LinkOption.NOFOLLOW_LINKS)) java.nio.file.Files.createDirectory(d);
            java.nio.file.Files.setPosixFilePermissions(d, java.nio.file.attribute.PosixFilePermissions.fromString("rwxrwx--x"));
        }

        /** As InstalldNativeService::getAppSize without quotas (the internal volume, user 0's data where the app's sandbox
         *  has it): code = its code paths, data = its CE and DE directories, cache = their cache and code_cache; the
         *  external sizes are 0 (the shared storage is the desktop's folders). Sizes in allocated blocks as installd counts. */
        private void getAppSize(android.os.Parcel data, android.os.Parcel reply) {
            data.enforceInterface("android.os.IInstalld");
            data.readString();   // uuid: the internal volume only
            String[] pkgs = data.createStringArray();
            int user = data.readInt();
            data.readInt(); data.readInt();   // flags (no quota here), appId
            data.createLongArray();           // ceDataInodes
            String[] code = data.createStringArray();
            long[] st = new long[6];          // code, data, cache; external code, data, cache
            for (String c : code) st[0] += treeSize(java.nio.file.Paths.get(c));
            for (String pkg : pkgs) for (boolean ce : new boolean[] {true, false}) {
                java.nio.file.Path d = user == 0 ? shared(pkg, ce) : dir(user, pkg, ce);
                java.io.File[] l = d.toFile().listFiles();
                if (l == null) continue;
                st[1] += blocks(d);
                for (java.io.File f : l) {
                    // installd: the legacy lib link is not the app's
                    if (f.getName().equals("lib") && java.nio.file.Files.isSymbolicLink(f.toPath())) continue;
                    long n = treeSize(f.toPath());
                    st[1] += n;
                    if (f.isDirectory() && (f.getName().equals("cache") || f.getName().equals("code_cache"))) st[2] += n;
                }
            }
            reply.writeNoException();
            reply.writeLongArray(st);
        }

        /** calculate_tree_size: the allocated size of a file or a tree, without following links */
        private static long treeSize(java.nio.file.Path p) {
            long[] n = {0};
            try {
                java.nio.file.Files.walkFileTree(p, new java.nio.file.SimpleFileVisitor<java.nio.file.Path>() {
                    @Override public java.nio.file.FileVisitResult preVisitDirectory(java.nio.file.Path f, java.nio.file.attribute.BasicFileAttributes x) { n[0] += blocks(f); return java.nio.file.FileVisitResult.CONTINUE; }
                    @Override public java.nio.file.FileVisitResult visitFile(java.nio.file.Path f, java.nio.file.attribute.BasicFileAttributes x) { n[0] += blocks(f); return java.nio.file.FileVisitResult.CONTINUE; }
                    @Override public java.nio.file.FileVisitResult visitFileFailed(java.nio.file.Path f, java.io.IOException e) { return java.nio.file.FileVisitResult.CONTINUE; }
                });
            } catch (java.io.IOException e) { /* gone meanwhile */ }
            return n[0];
        }
        private static long blocks(java.nio.file.Path p) {
            try { return android.system.Os.lstat(p.toString()).st_blocks * 512; } catch (android.system.ErrnoException e) { return 0; }
        }

        /** an app's directory of the shared storage: Android/data, media or obb of the user's (/data/media/USER) */
        private static java.nio.file.Path external(int user, String type, String pkg) {
            return java.nio.file.Paths.get("/data/media/" + user + "/Android/" + type + "/" + pkg);
        }

        /** the path the services use for an app's CE or DE data */
        private static java.nio.file.Path dir(int user, String pkg, boolean ce) {
            return java.nio.file.Paths.get("/data/" + (ce ? "user/" : "user_de/") + user + "/" + pkg);
        }

        /** the app's data directory: for user 0 the one its sandbox sees (AHL_APPS/PKG/ce or de) with a link to it at dir;
         *  its inode */
        private static long make(int user, String pkg, boolean ce) throws java.io.IOException {
            java.nio.file.Path d = dir(user, pkg, ce);
            if (user != 0) { java.nio.file.Files.createDirectories(d); return inode(d); }
            java.nio.file.Path real = shared(pkg, ce);
            directory(real);
            if (!java.nio.file.Files.isSymbolicLink(d)) {
                if (java.nio.file.Files.isDirectory(d)) deleteTree(d);   // an empty double of an earlier stand-in: the app never saw it
                // /data/user/0 is a link to /data/data (device-world.sh), which createDirectories takes for a file
                if (!java.nio.file.Files.isDirectory(d.getParent())) java.nio.file.Files.createDirectories(d.getParent());
                java.nio.file.Files.createSymbolicLink(d, real);
            }
            return inode(real);
        }
        private static long inode(java.nio.file.Path p) throws java.io.IOException {
            try { return android.system.Os.stat(p.toString()).st_ino; } catch (android.system.ErrnoException e) { throw new java.io.IOException(p + ": " + e); }
        }

        /** the directory of an app's data of user 0 that its sandbox sees (layout.sh: AHL_APPS; in a Flatpak a link to it in
         *  its sandbox' root, box.sh appzygote) */
        private static java.nio.file.Path shared(String pkg, boolean ce) {
            return java.nio.file.Paths.get(System.getenv("AHL_APPS"), pkg, ce ? "ce" : "de");
        }

        /** An app's profile directories, as installd's prepare_app_profile_dir: its current profiles
         *  /data/misc/profiles/cur/USER/PKG (0700, the app's: ART's ProfileSaver in its processes writes primary.prof
         *  there) and its reference profiles /data/misc/profiles/ref/PKG (0770, artd's: its merge of the current ones,
         *  from which the background dexopt compiles speed-profile). For user 0 the current one is where the app's
         *  sandbox has it, AHL_APPS/PKG/prof (box.sh appzygote: /data/misc/profiles/cur/0/PKG there), with a link to it
         *  here, as the app's data (make): artd reads it by the device's path. */
        private static void profiles(int user, String pkg) throws java.io.IOException {
            java.nio.file.Path cur = curProfiles(user, pkg);
            if (user != 0) prepare(cur, "rwx------");
            else {
                java.nio.file.Path real = java.nio.file.Paths.get(System.getenv("AHL_APPS"), pkg, "prof");
                prepare(real, "rwx------");
                if (!java.nio.file.Files.isSymbolicLink(cur)) {
                    if (java.nio.file.Files.isDirectory(cur)) deleteTree(cur);   // no app wrote to one here
                    java.nio.file.Files.createDirectories(cur.getParent());
                    java.nio.file.Files.createSymbolicLink(cur, real);
                }
            }
            prepare(java.nio.file.Paths.get("/data/misc/profiles/ref", pkg), "rwxrwx---");
        }
        private static java.nio.file.Path curProfiles(int user, String pkg) {
            return java.nio.file.Paths.get("/data/misc/profiles/cur/" + user + "/" + pkg);
        }
        private static void prepare(java.nio.file.Path d, String mode) throws java.io.IOException {
            directory(d);
            java.nio.file.Files.setPosixFilePermissions(d, java.nio.file.attribute.PosixFilePermissions.fromString(mode));
        }
        /** a directory made where it is not one (a link to one is: box.sh appzygote) */
        private static void directory(java.nio.file.Path d) throws java.io.IOException {
            if (!java.nio.file.Files.isDirectory(d)) java.nio.file.Files.createDirectories(d);
        }
        /** an app's current profiles of USER (for user 0 the link and the directory it names) and its reference ones */
        private static void removeProfiles(int user, String pkg) throws java.io.IOException {
            if (user == 0) deleteLinked(java.nio.file.Paths.get(System.getenv("AHL_APPS"), pkg, "prof"));
            deleteLinked(curProfiles(user, pkg));
            deleteTree(java.nio.file.Paths.get("/data/misc/profiles/ref", pkg));
        }

        /** an app's data directory and, for user 0, the link to it */
        private static void remove(int user, String pkg, boolean ce) throws java.io.IOException {
            java.nio.file.Path d = dir(user, pkg, ce);
            if (java.nio.file.Files.isSymbolicLink(d)) java.nio.file.Files.delete(d); else deleteTree(d);
            if (user == 0) deleteLinked(shared(pkg, ce));
        }
    }

    /** an app's directory of the shared storage, Android/TYPE/PKG: of user 0 a link to a hidden directory of the app's uid
     *  (Android/.uid-UID/TYPE/PKG, box.sh appzygote), which libahl_d_path.so shows to this process as the directory it is on a
     *  device: removed as a directory, it is not removed (rmdir of a link: ENOTDIR). So the hidden ones of the package go, and
     *  the link or the directory itself */
    static void deleteExternal(java.nio.file.Path p) throws java.io.IOException {
        java.nio.file.Path type = p.getParent();
        java.io.File[] uids = type.getParent().toFile().listFiles((d, n) -> n.startsWith(".uid-"));
        if (uids != null) for (java.io.File u : uids) deleteTree(u.toPath().resolve(type.getFileName()).resolve(p.getFileName()));
        try { android.system.Os.remove(p.toString()); }
        catch (android.system.ErrnoException e) {
            if (e.errno == android.system.OsConstants.ENOTEMPTY) deleteTree(p);
            else if (e.errno != android.system.OsConstants.ENOENT) throw new java.io.IOException(p + ": " + e.getMessage());
        }
    }

    /** a directory with what is in it; where it is a link (box.sh appzygote: the data and the shared storage directories of
     *  several packages in one directory, the system's, a shared user id's), the link and the directory it names */
    static void deleteLinked(java.nio.file.Path d) throws java.io.IOException {
        if (!java.nio.file.Files.isSymbolicLink(d)) { deleteTree(d); return; }
        if (java.nio.file.Files.exists(d)) deleteTree(d.toRealPath());
        java.nio.file.Files.delete(d);
    }

    /** a directory with what is in it, without following links. A directory its owner may not list or change (an app's
     *  /data/data in a portal sub-sandbox while it runs, box.sh appzygote; one an app made so) is its owner's again first, or
     *  while an entry of it goes: installd removes it as root on a device */
    static void deleteTree(java.nio.file.Path d) throws java.io.IOException {
        if (!java.nio.file.Files.exists(d, java.nio.file.LinkOption.NOFOLLOW_LINKS)) return;
        java.nio.file.Files.walkFileTree(d, new java.nio.file.SimpleFileVisitor<java.nio.file.Path>() {
            @Override public java.nio.file.FileVisitResult visitFile(java.nio.file.Path f, java.nio.file.attribute.BasicFileAttributes x) throws java.io.IOException {
                deleteEntry(f);
                return java.nio.file.FileVisitResult.CONTINUE;
            }
            @Override public java.nio.file.FileVisitResult visitFileFailed(java.nio.file.Path f, java.io.IOException e) throws java.io.IOException {
                if (!(e instanceof java.nio.file.AccessDeniedException)) throw e;
                try {
                    android.system.StructStat s = android.system.Os.lstat(f.toString());
                    if (!android.system.OsConstants.S_ISDIR(s.st_mode) || (s.st_mode & 0700) == 0700) throw e;
                    android.system.Os.chmod(f.toString(), 0700);
                } catch (android.system.ErrnoException x) { throw e; }
                deleteTree(f);
                return java.nio.file.FileVisitResult.CONTINUE;
            }
            @Override public java.nio.file.FileVisitResult postVisitDirectory(java.nio.file.Path f, java.io.IOException e) throws java.io.IOException {
                if (e != null) throw e;
                deleteEntry(f);
                return java.nio.file.FileVisitResult.CONTINUE;
            }
        });
    }
    /** an entry of a directory its owner may not change for the moment: as it was again after */
    private static void deleteEntry(java.nio.file.Path f) throws java.io.IOException {
        try {
            java.nio.file.Files.delete(f);
        } catch (java.nio.file.AccessDeniedException e) {
            String dir = f.toAbsolutePath().getParent().toString();
            try {
                int mode = android.system.Os.stat(dir).st_mode & 07777;
                if ((mode & 0300) == 0300) throw e;
                android.system.Os.chmod(dir, mode | 0300);
                try { java.nio.file.Files.delete(f); } finally { android.system.Os.chmod(dir, mode); }
            } catch (android.system.ErrnoException x) { throw e; }
        }
    }
}

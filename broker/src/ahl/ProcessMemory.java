package ahl;

/**
 * The memory of the processes the system zygote forks, as ActivityManagerService measures it (AHL draft 8.3 §6.4, RAM over
 * PSS): Debug.getMemoryInfo and Debug.getPss read /proc/PID/smaps. In a Flatpak the kernel refuses this process that file
 * of an app's process (not dumpable, in a portal sub-sandbox whose user namespace is no child of this one's); the app's
 * processes are not made dumpable for it (§6.3). Instead each process hands over a descriptor of its own /proc/self/smaps
 * (libahl_d_appzygote, at the zygote's specialization, before any code of the app) on /dev/socket/ahl_smaps, which box.sh
 * appzygote gives every app sandbox: one byte with the descriptor. Rpc.smaps keeps it with the record of the process' fork,
 * Debug reads it there (frameworks-base-0026); natively the same way. A descriptor reads the memory of its own process only,
 * nothing after the process ended, and never leaves this process.
 */
final class ProcessMemory {
    static final String SOCKET = "/dev/socket/ahl_smaps";
    private static android.net.LocalSocket listening;   // kept: its descriptor is the listening socket's

    /** Takes the hand-overs, one connection after another, from before the first app's process on. */
    static void serve() throws java.io.IOException {
        android.net.LocalSocket l = listening = new android.net.LocalSocket(android.net.LocalSocket.SOCKET_STREAM);
        l.bind(new android.net.LocalSocketAddress(SOCKET, android.net.LocalSocketAddress.Namespace.FILESYSTEM));
        android.net.LocalServerSocket srv = new android.net.LocalServerSocket(l.getFileDescriptor());
        Thread t = new Thread(() -> {
            for (;;) {
                android.net.LocalSocket c;
                try { c = srv.accept(); } catch (java.io.IOException e) { D.log("process memory: accept: " + e); return; }
                try (android.net.LocalSocket cc = c) { take(cc); }
                catch (java.io.IOException | RuntimeException e) { D.log("process memory: " + e); }
            }
        }, "process-memory");
        t.setDaemon(true);
        t.start();
    }

    /** One hand-over: the peer's pid (SO_PEERCRED, as seen here) and the one descriptor that came with its byte. */
    private static void take(android.net.LocalSocket c) throws java.io.IOException {
        c.setSoTimeout(1000);   // the byte is sent with the connection
        int pid = c.getPeerCredentials().getPid();
        int b = c.getInputStream().read();
        java.io.FileDescriptor[] fds = c.getAncillaryFileDescriptors();
        String why;
        try {
            why = b < 0 || fds == null || fds.length != 1 ? "not one descriptor"
                    : Rpc.smaps(pid, android.os.ParcelFileDescriptor.dup(fds[0]).detachFd());   // it owns the duplicate
        } finally {
            for (java.io.FileDescriptor f : fds == null ? new java.io.FileDescriptor[0] : fds) {
                try { android.system.Os.close(f); } catch (android.system.ErrnoException e) { /* closed */ }
            }
        }
        D.log("process memory: pid " + pid + ": its smaps " + (why == null ? "kept" : "refused: " + why));
    }

    /** The self-test's report of what Debug.MemoryInfo can tell with this kernel, ro.ahl.memory_heaps, set once at boot: the
     *  Dalvik and native heaps are the anonymous mappings ART and the allocator name (prctl PR_SET_VMA_ANON_NAME), which a
     *  kernel without CONFIG_ANON_VMA_NAME does not keep (a limit of the target system): their memory then counts as
     *  unknown. Seen in this process' own mappings. */
    static void reportHeaps() {
        boolean named = false;
        try (java.io.BufferedReader r = new java.io.BufferedReader(new java.io.FileReader("/proc/self/maps"))) {
            for (String l; !named && (l = r.readLine()) != null;) named = l.contains("[anon:");
        } catch (java.io.IOException e) { D.log("process memory: /proc/self/maps: " + e); }
        String p = named ? "full: the kernel keeps the names of anonymous mappings (Dalvik and native heaps)"
                : "reduced: the kernel keeps no names of anonymous mappings (CONFIG_ANON_VMA_NAME): Debug.MemoryInfo has no"
                        + " Dalvik and native heaps, their memory counts as unknown";
        android.os.SystemProperties.set("ro.ahl.memory_heaps", p);
        D.log("process memory: " + p);
    }
}

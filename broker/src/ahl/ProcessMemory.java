package ahl;

/**
 * The memory of the processes the system zygote forks, as ActivityManagerService measures it (AHL draft 8.3 §6.4, RAM over
 * PSS): Debug.getMemoryInfo and Debug.getPss read /proc/PID/smaps. In a Flatpak the kernel refuses this process that file
 * of an app's process (not dumpable, in a portal sub-sandbox whose user namespace is no child of this one's); the app's
 * processes are not made dumpable for it (§6.3). Instead each process hands over a descriptor of its own /proc/self/smaps
 * (libahl_d_appzygote, at the zygote's specialization, before any code of the app) as one datagram on its sandbox's own
 * socket, /dev/socket/ahl_smaps there (box.sh appzygote: AHL_APP_SMAPS), sent without waiting. Rpc.serveSmaps keeps it with
 * the record of the process' fork, Debug reads it there (frameworks-base-0026); natively the same way. One socket per
 * sandbox: an app that sends without end fills its own queue only, and the broker takes one message of each sandbox in
 * turn. A descriptor reads the memory of its own process only, nothing after the process ended, and never leaves this
 * process. Where a hand-over is lost (a full queue), ActivityManagerService measures that process as 0, as before.
 */
final class ProcessMemory {
    /** The socket of the sandbox NAME (its uid, or the shared sandbox' name) in the broker's socket directory, served when
     *  this returns; null if it cannot be (the sandbox then has none: its processes are measured as 0). */
    static String serve(String name) {
        String path = Broker.sockDir + "/" + name + ".smaps";
        if (Rpc.serveSmaps(path)) return path;
        D.log("process memory: no socket " + path);
        return null;
    }

    static void stop(String path) { if (path != null) Rpc.stopSmaps(path); }

    /** The self-test's report of what Debug.MemoryInfo can tell with this kernel, ro.ahl.memory_heaps, set once at boot: the
     *  Dalvik and native heaps are the anonymous mappings ART and the allocator name (prctl PR_SET_VMA_ANON_NAME), which a
     *  kernel without CONFIG_ANON_VMA_NAME does not keep (a limit of the target system): their memory then counts as
     *  unknown. Seen in this process' own mappings. */
    static void reportHeaps() {
        boolean named = false;
        try (java.io.BufferedReader r = new java.io.BufferedReader(new java.io.FileReader("/proc/self/maps"))) {
            for (String l; !named && (l = r.readLine()) != null;) named = l.contains("[anon:");
        } catch (java.io.IOException e) { D.warn("process memory: /proc/self/maps: " + e); }
        String p = named ? "full: the kernel keeps the names of anonymous mappings (Dalvik and native heaps)"
                : "reduced: the kernel keeps no names of anonymous mappings (CONFIG_ANON_VMA_NAME): Debug.MemoryInfo has no"
                        + " Dalvik and native heaps, their memory counts as unknown";
        android.os.SystemProperties.set("ro.ahl.memory_heaps", p);
        D.log("process memory: " + p);
    }
}

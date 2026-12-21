package ahl;

/** The memory of the processes the system zygote forks, as ActivityManagerService measures it (AHL draft 8.3 §6.4): Debug.getMemoryInfo and getPss read /proc/PID/smaps, which a Flatpak's kernel refuses this process, so each sandbox's processes hand over a descriptor of their own smaps on a socket served here. */
final class ProcessMemory {
    static String serve(String name) {
        String path = Broker.sockDir + "/" + name + ".smaps";
        if (Rpc.serveSmaps(path)) return path;
        D.log("process memory: no socket " + path);
        return null;
    }

    static void stop(String path) { if (path != null) Rpc.stopSmaps(path); }

    /** The self-test's report of what Debug.MemoryInfo can tell with this kernel, ro.ahl.memory_heaps, set once at boot (the heaps are the anonymous mappings ART and the allocator name with PR_SET_VMA_ANON_NAME). */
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

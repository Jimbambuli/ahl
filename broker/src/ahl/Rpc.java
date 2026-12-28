package ahl;

/** RPC binder (libbinder RpcSession/RpcServer over a Unix socket), natives in libahl_d_rt. */
final class Rpc {
    /** Connects to the broker socket; returns the broker's root object (its IServiceManager). Calls from the broker (IApplicationThread) arrive with Binder.getCallingUid() == peerUid; the session has the connections of the kernel's binder in both directions. */
    static native android.os.IBinder connect(String socketPath, int peerUid, boolean threadPool);
    /** Serves root on the socket, each session with the connections its client makes; listens when it returns (false: it cannot). Every caller has Binder.getCallingUid() == uid and getCallingPid() == its pid as seen here (SO_PEERCRED); services that ask for the caller's SELinux context get context (null: none). */
    static native boolean serve(String socketPath, android.os.IBinder root, int uid, int sandbox, String context);
    /** The sockets of sandbox serve only a process forked for their uid (forked) and its descendants (the shared sandbox holds several uids). Before its first socket. */
    static native void checked(int sandbox);
    /** The system zygote asks an app's zygote for a fork: until forkEnded, a process without a record that connects to a checked sandbox's socket waits, as it may be that fork; else it is refused at once. */
    static native long forking();
    /** The system zygote forked pid (as seen here) for uid; uid -1: the process ended. A pid names the recorded process only while its start time matches (pid reuse). */
    static native void forked(int pid, int uid);
    static native void forkEnded(long number);
    /** A connection (packets: SOCK_SEQPACKET, else a stream) to the Unix socket at path that the process peer (0: any) listens on, whose reads, writes and connecting take at most ms: its descriptor or -errno (EPERM: another process', EAGAIN: the time). */
    static native int connectTo(String path, int peer, boolean packets, int ms);
    /** The uid the system zygote forked pid or its nearest forked ancestor for, -1 if none: Process.getUidForPid here (frameworks/base uid-of-a-pid-as-started). */
    static native int uidOf(int pid);
    static native void setServiceManager(android.os.IBinder sm);
    static native void serviceAdded(String n, android.os.IBinder b);
    /** A native reference to binder b that no Java object stands for (ClientCallbacks); died runs when b's process dies. The handle; 0: b is dead already. */
    static native long hold(android.os.IBinder b, Runnable died);
    static native android.os.IBinder held(long handle);
    /** The strong references this process has to the reference's binder: its Java proxy, its forwarder while another session holds it, native code. */
    static native int heldReferences(long handle);
    static native void release(long handle);
    static native void stop(String socketPath);
    /** Ends the sessions of socketPath (null: every socket) whose peer is pid, also those whose descriptors another process holds. */
    static native void endSessions(String socketPath, int pid);
    static native int innerPid(int pid);
    /** The reader's read-only descriptor of the file fd at path (as fdFilter's), or -errno. */
    /** The datagram socket at path on which an app sandbox's processes hand over a descriptor of their /proc/self/smaps (ProcessMemory): kept for Debug.getMemoryInfo and getPss while the fork record (forked) names that process. */
    static native boolean serveSmaps(String path);
    static native void stopSmaps(String path);
    /** An app sandbox's /dev/socket/dnsproxyd at path: the connections of the processes forked for a uid that is not isolated go to the resolver (jni/resolv_device.c), the others close. */
    static native boolean serveDns(String path);
    static native void stopDns(String path);
    /** Thread priority (Priority): thread tid of process pid to niceness prio; what happened, "error ..." (no such thread), or null (jni/prio_device.c not preloaded). */
    static native String raise(int pid, int tid, int prio);
    /** servicemanager's Access::canFind for a caller of SELinux context ctx: the context of service name (service_contexts) against AOSP's compiled policy (AHL_SELINUX_POLICY). */
    static native boolean mayFind(String ctx, String name);
    static native boolean mayAdd(String ctx, String name);
    /** init's SELinux domain of a service started from executable path without a seclabel: the policy's transition from init's domain on the path's label (file_contexts; an APEX's program: its image's); null where there is none. */
    static native String execDomain(String path);
}

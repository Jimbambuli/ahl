package ahl;

/** RPC binder (libbinder RpcSession/RpcServer over a Unix socket), natives in libahl_d_rt. */
final class Rpc {
    /**
     * Connects to the broker socket; returns the broker's root object (its IServiceManager) as BinderProxy. Calls from
     * the broker (e.g. IApplicationThread) arrive with Binder.getCallingUid() == peerUid. The session has the connections
     * of a process of the kernel's binder in both directions (libbinder RpcSession::kConnections, patch frameworks/native
     * 0023): no process names a number of its own. threadPool false: a process the broker never calls, without threads for
     * calls into it (as one that does not start ProcessState's thread pool); it gets no death notices either.
     */
    static native android.os.IBinder connect(String socketPath, int peerUid, boolean threadPool);
    /**
     * Serves root (a Java Binder) on the socket, each session with the connections its client makes (connect); listens when it returns (false:
     * it cannot). Every caller on this socket has Binder.getCallingUid() == uid and Binder.getCallingPid() == its pid as
     * this process sees it (SO_PEERCRED), never the one it has in its sandbox's own pid namespace. sandbox: the same
     * non-zero number for all sockets of one app sandbox (one pid namespace), 0 for none (a native service's): calls
     * forwarded between processes of one app sandbox carry the caller's pid of that namespace, calls forwarded to a native
     * service the caller's pid as this process sees it (never the service's own pid in its namespace: 0 then), others pid 0.
     */
    static native boolean serve(String socketPath, android.os.IBinder root, int uid, int sandbox);
    /** The sockets of sandbox serve only a process forked for their uid (forked) and its descendants (ahl.SystemZygote:
     *  every app sandbox; the one of the system's packages holds processes of several uids). Before its first socket. */
    static native void checked(int sandbox);
    /** The system zygote asks an app's zygote for a fork: until forkEnded with the number returned, a process without a
     *  record (forked) that connects to a socket of a checked sandbox waits for it, as it may be that fork. Without such a
     *  fork a process without a record is refused at once. */
    static native long forking();
    /** The system zygote forked pid (as this process sees it) for uid; uid -1: the process ended. A pid names the
     *  recorded process only while its start time is the recorded one (pid reuse). */
    static native void forked(int pid, int uid);
    /** The fork asked for with number (forking) is recorded (forked), or failed. */
    static native void forkEnded(long number);
    /** The uid the system zygote forked pid (as this process sees it) or its nearest forked ancestor for, -1 if none
     *  (forked): Process.getUidForPid in this process (frameworks-base-0022). */
    static native int uidOf(int pid);
    /** sm as defaultServiceManager() of this process' native code (the broker's own service manager). */
    static native void setServiceManager(android.os.IBinder sm);
    /** The service manager has added service n: the callbacks of this process' native code waiting for it. */
    static native void serviceAdded(String n, android.os.IBinder b);
    /** A reference of this process' native code to binder b, which no Java object stands for (ClientCallbacks: the service
     *  manager's own to a service); died runs when b's process dies. The reference's handle; 0: b is dead already. */
    static native long hold(android.os.IBinder b, Runnable died);
    /** The binder of the reference: its Java proxy, the one of this process while it lives. */
    static native android.os.IBinder held(long handle);
    /** The strong references this process has to the reference's binder, this one included: one for its Java proxy
     *  while that lives, one for its forwarder while a process of another session holds it, those of native code. */
    static native int heldReferences(long handle);
    /** Ends the reference: died does not run any more. */
    static native void release(long handle);
    /** Ends serving: the socket is gone when it returns, its sessions end. */
    static native void stop(String socketPath);
    /** Ends the sessions of socketPath (null: of every socket) whose peer is pid (as this process sees it), also those
     *  whose descriptors another process holds. */
    static native void endSessions(String socketPath, int pid);
    /** The pid that process pid (as seen here, Binder.getCallingPid()) has in its own pid namespace (Process.myPid() there). */
    static native int innerPid(int pid);
    /** The reader's read-only descriptor of the file fd at path (RpcLoader's fdFilter, box.sh reader), or -errno. */
    static native int readerView(int fd, String path);
    /** The datagram socket at path (ProcessMemory) on which the processes of one app sandbox hand over a descriptor of
     *  their own /proc/self/smaps, served from now on (false: it cannot be): each one kept for Debug.getMemoryInfo and
     *  Debug.getPss of this process while the record of its fork (forked) names that process, closed when it ends; refused
     *  (logged) when it is not the sender's own smaps or the sender handed one over already. The sender is the kernel's
     *  credentials of the message. A socket of the same path served before is replaced. */
    static native boolean serveSmaps(String path);
    /** Ends serving that socket (its sandbox ended); the descriptors kept stay with their processes. */
    static native void stopSmaps(String path);
    /** Thread priority (Priority): thread tid of process pid (both as seen here) to niceness prio; what happened, "error ..."
     *  (no such thread), or null (jni/prio.c not preloaded). */
    static native String raise(int pid, int tid, int prio);
    /** servicemanager's Access::canFind for a caller of SELinux context ctx: the context of service name (service_contexts)
     *  and AOSP's compiled policy (the broker's AHL_SELINUX_POLICY, external-selinux-0001). */
    static native boolean mayFind(String ctx, String name);
    /** servicemanager's Access::canAdd for a caller of SELinux context ctx, as mayFind. */
    static native boolean mayAdd(String ctx, String name);
    /** init's SELinux domain of a service started from executable path without a seclabel: the policy's transition from init's
     *  domain on the path's label (file_contexts; an APEX's program: its image's label, /apex/apex_file_contexts); null where
     *  there is none. */
    static native String execDomain(String path);
}

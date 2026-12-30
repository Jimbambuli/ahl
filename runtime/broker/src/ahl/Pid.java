package ahl;

/** A process that is held by a pidfd: once it has ended its number may be another's, which gets nothing of what is meant for this one. */
final class Pid {
    final int number;
    private int fd;
    private Pid(int number, int fd) { this.number = number; this.fd = fd; }

    /** The process that has the number now; whose that is, is to be asked after this. null: none */
    static Pid of(int number) {
        int fd = nOpen(number);
        return fd < 0 ? null : new Pid(number, fd);
    }
    synchronized boolean runs() { return fd >= 0 && nRuns(fd); }
    synchronized void kill() { if (fd >= 0) nKill(fd); }
    synchronized void close() { if (fd >= 0) nClose(fd); fd = -1; }

    // (jni/lock_device.c)
    private static native int nOpen(int pid);
    private static native boolean nRuns(int fd);
    private static native void nKill(int fd);
    private static native void nClose(int fd);
}

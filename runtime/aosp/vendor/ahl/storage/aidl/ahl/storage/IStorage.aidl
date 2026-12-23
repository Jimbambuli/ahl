package ahl.storage;

import ahl.storage.Entry;
import ahl.storage.Stat;
import ahl.storage.StatFs;

/**
 * The service ahl.storage (AHL 8.3 §15): the shared storage by path, as the kernel's FUSE mount gives it on a device.
 * Every call goes to MediaProvider's FUSE daemon with the caller's uid and pid from its session; the daemon decides.
 * Paths are absolute below /storage/emulated. Errors are a ServiceSpecificException with the errno.
 */
interface IStorage {
    /** lstat(2). */
    Stat stat(@utf8InCpp String path);
    /** access(2): mode as F_OK, R_OK, W_OK, X_OK. */
    void access(@utf8InCpp String path, int mode);
    /** The directory's entries. */
    Entry[] list(@utf8InCpp String path);
    /**
     * open(2): a real descriptor; O_CREAT creates the file. tid counts for MediaProvider's own calls alone (its
     * openWithFuse names the thread it waits on), else the caller's pid goes to the daemon.
     */
    ParcelFileDescriptor open(@utf8InCpp String path, int flags, int mode, int tid);
    /** mkdir(2). */
    void mkdir(@utf8InCpp String path, int mode);
    /** unlink(2). */
    void unlink(@utf8InCpp String path);
    /** rmdir(2). */
    void rmdir(@utf8InCpp String path);
    /** renameat2(2) with flags. */
    void rename(@utf8InCpp String from, @utf8InCpp String to, int flags);
    /** truncate(2). */
    void truncate(@utf8InCpp String path, long size);
    /** utimensat(2) without a directory: nanoseconds UTIME_NOW and UTIME_OMIT as there. */
    void utimens(@utf8InCpp String path, long atime, int atimeNsec, long mtime, int mtimeNsec);
    /** statfs(2). */
    StatFs statfs(@utf8InCpp String path);
    /** chmod(2): the daemon checks the write access and keeps the mode, as for the kernel's SETATTR (version 2). */
    void chmod(@utf8InCpp String path, int mode);
}

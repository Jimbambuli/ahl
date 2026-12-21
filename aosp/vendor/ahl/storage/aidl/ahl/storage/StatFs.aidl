package ahl.storage;

/** The volume's statfs (struct fuse_kstatfs). */
parcelable StatFs {
    long blocks;
    long bfree;
    long bavail;
    long files;
    long ffree;
    int bsize;
    int namelen;
    int frsize;
}

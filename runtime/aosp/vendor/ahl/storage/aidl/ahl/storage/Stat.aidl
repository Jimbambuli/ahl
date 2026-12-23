package ahl.storage;

/** A file's attributes as MediaProvider's FUSE daemon reports them (struct fuse_attr). */
parcelable Stat {
    long ino;
    long size;
    long blocks;
    long atime;
    long mtime;
    long ctime;
    int atimeNsec;
    int mtimeNsec;
    int ctimeNsec;
    int mode;
    int nlink;
    int uid;
    int gid;
    int rdev;
    int blksize;
}

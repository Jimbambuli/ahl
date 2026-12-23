///////////////////////////////////////////////////////////////////////////////
// THIS FILE IS IMMUTABLE. DO NOT EDIT IN ANY CASE.                          //
///////////////////////////////////////////////////////////////////////////////

// This file is a snapshot of an AIDL file. Do not edit it manually. There are
// two cases:
// 1). this is a frozen version file - do not edit this in any case.
// 2). this is a 'current' file. If you make a backwards compatible change to
//     the interface (from the latest frozen version), the build system will
//     prompt you to update this file with `m <name>-update-api`.
//
// You must not make a backward incompatible change to any AIDL file built
// with the aidl_interface module type with versions property set. The module
// type is used to build AIDL files in a way that they can be used across
// independently updatable components of the system. If a device is shipped
// with such a backward incompatible change, it has a high risk of breaking
// later when a module using the interface is updated, e.g., Mainline modules.

package ahl.storage;
interface IStorage {
  ahl.storage.Stat stat(@utf8InCpp String path);
  void access(@utf8InCpp String path, int mode);
  ahl.storage.Entry[] list(@utf8InCpp String path);
  ParcelFileDescriptor open(@utf8InCpp String path, int flags, int mode, int tid);
  void mkdir(@utf8InCpp String path, int mode);
  void unlink(@utf8InCpp String path);
  void rmdir(@utf8InCpp String path);
  void rename(@utf8InCpp String from, @utf8InCpp String to, int flags);
  void truncate(@utf8InCpp String path, long size);
  void utimens(@utf8InCpp String path, long atime, int atimeNsec, long mtime, int mtimeNsec);
  ahl.storage.StatFs statfs(@utf8InCpp String path);
  void chmod(@utf8InCpp String path, int mode);
}

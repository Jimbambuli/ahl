//! The calls of the kernel for which rustix has no safe form that fits: the crate's only unsafe code.
#![allow(unsafe_code)]

use rustix::ioctl::{ioctl, opcode, Getter, Ioctl, IoctlOutput, Opcode};
use rustix::thread::{unshare_unsafe, UnshareFlags};
use std::ffi::{c_char, c_long, c_void};
use std::io;
use std::os::fd::{AsFd, AsRawFd, FromRawFd, OwnedFd};

/// The lower file an open one is; zeros if what is read is not that file's content (MediaProvider changes it).
#[repr(C)]
#[derive(Clone, Copy, PartialEq, Eq, Debug, Default)]
pub struct LowerFile {
    pub dev: u64,
    pub ino: u64,
}

/// The ioctl of a file open at a storage mount that tells its LowerFile. aosp/vendor/ahl/rpc has these too.
pub const LOWER_FILE: Opcode = opcode::read::<LowerFile>(b'A', 0xf5);

/// Fails for a file that is not open at a storage mount.
pub fn lower_file(file: impl AsFd) -> io::Result<LowerFile> {
    // SAFETY: a driver that knows the number writes a LowerFile, whose every bit pattern is one
    Ok(unsafe { ioctl(file, Getter::<LOWER_FILE, LowerFile>::new()) }?)
}

/// A user, mount and UTS namespace of this process' own.
pub fn own_namespaces() -> io::Result<()> {
    // SAFETY: unsafe is only a table of descriptors that threads no longer share (FILES)
    Ok(unsafe { unshare_unsafe(UnshareFlags::NEWUSER | UnshareFlags::NEWNS | UnshareFlags::NEWUTS) }?)
}

/// A user namespace of this process' own, below the one it is in.
pub fn own_user_namespace() -> io::Result<()> {
    // SAFETY: as above
    Ok(unsafe { unshare_unsafe(UnshareFlags::NEWUSER) }?)
}

/// NS_GET_USERNS: the user namespace whose capabilities rule a namespace.
struct OwnerOf;
// SAFETY: the call takes nothing and its result is a new descriptor
unsafe impl Ioctl for OwnerOf {
    type Output = OwnedFd;
    const IS_MUTATING: bool = false;
    fn opcode(&self) -> Opcode {
        opcode::none(0xb7, 1)
    }
    fn as_ptr(&mut self) -> *mut c_void {
        std::ptr::null_mut()
    }
    unsafe fn output_from_ptr(fd: IoctlOutput, _: *mut c_void) -> rustix::io::Result<OwnedFd> {
        Ok(OwnedFd::from_raw_fd(fd as _))
    }
}

/// Fails for one that belongs to no user namespace below this process'.
pub fn owner(namespace: impl AsFd) -> io::Result<OwnedFd> {
    // SAFETY: OwnerOf
    Ok(unsafe { ioctl(namespace, OwnerOf) }?)
}

/// RUN in a child process, which ends with it: its number. The condition, which the kernel does not check: the caller has one thread (storagemount starts none), else a lock
/// another one holds stays held in the child.
pub fn forked(run: impl FnOnce() -> io::Result<()>) -> io::Result<i32> {
    // SAFETY: no other thread holds a lock that the child would wait for; it leaves without the parent's clean-up
    match unsafe { fork() } {
        -1 => Err(io::Error::last_os_error()),
        0 => {
            let failed = run().inspect_err(|e| eprintln!("storagemount: {e}")).is_err();
            unsafe { _exit(failed.into()) }
        }
        pid => Ok(pid),
    }
}

#[repr(C)]
struct MountAttributes {
    set: u64,
    clear: u64,
    propagation: u64,
    user_namespace: u64,
}

/// A mount and all below it: no set-user-id programs and no devices, as bwrap's; READ_ONLY too.
pub fn restrict(tree: impl AsFd, read_only: bool) -> io::Result<()> {
    const MOUNT_SETATTR: c_long = 442; // (on every architecture)
    const EMPTY_PATH: i32 = 0x1000;
    const RECURSIVE: i32 = 0x8000;
    let a = MountAttributes { set: 2 | 4 | u64::from(read_only), clear: 0, propagation: 0, user_namespace: 0 };
    // SAFETY: the kernel reads the empty path and A, which has the size it is told
    let r = unsafe { syscall(MOUNT_SETATTR, tree.as_fd().as_raw_fd(), c"".as_ptr(), EMPTY_PATH | RECURSIVE, &a, size_of::<MountAttributes>()) };
    if r == 0 {
        Ok(())
    } else {
        Err(io::Error::last_os_error())
    }
}

#[repr(C)]
#[derive(Default)]
struct Credentials {
    pid: i32,
    uid: u32,
    gid: u32,
}

extern "C" {
    fn fork() -> i32;
    fn _exit(status: i32) -> !;
    fn syscall(number: c_long, directory: i32, path: *const c_char, flags: i32, attributes: *const MountAttributes, size: usize) -> c_long;
    fn getsockopt(socket: i32, level: i32, name: i32, value: *mut Credentials, length: *mut u32) -> i32;
}
const SOL_SOCKET: i32 = 1;
const SO_PEERCRED: i32 = 17;

/// The process that connected; none: one of another pid namespace, which has no number here (rustix' own type cannot say that).
pub fn peer(socket: impl AsFd) -> io::Result<Option<i32>> {
    let (mut of, mut length) = (Credentials::default(), size_of::<Credentials>() as u32);
    // SAFETY: the kernel writes at most LENGTH bytes, numbers all
    if unsafe { getsockopt(socket.as_fd().as_raw_fd(), SOL_SOCKET, SO_PEERCRED, &mut of, &mut length) } != 0 {
        return Err(io::Error::last_os_error());
    }
    Ok((of.pid > 0).then_some(of.pid))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn numbers_and_refusals() {
        assert_eq!(LOWER_FILE, 0x8010_41f5);
        assert!(lower_file(std::fs::File::open("/dev/null").unwrap()).is_err());
        let (a, _b) = std::os::unix::net::UnixStream::pair().unwrap();
        assert_eq!(peer(&a).unwrap(), Some(std::process::id() as i32));
        assert!(peer(std::fs::File::open("/dev/null").unwrap()).is_err());
    }
}

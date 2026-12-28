//! The calls of the kernel for which rustix has no safe form that fits: the crate's only unsafe code.
#![allow(unsafe_code)]

use rustix::ioctl::{ioctl, opcode, Getter, Opcode};
use rustix::thread::{unshare_unsafe, UnshareFlags};
use std::io;
use std::os::fd::{AsFd, AsRawFd};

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

#[repr(C)]
#[derive(Default)]
struct Credentials {
    pid: i32,
    uid: u32,
    gid: u32,
}

extern "C" {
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

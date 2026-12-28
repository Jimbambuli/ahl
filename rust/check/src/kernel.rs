//! What the kernel has, by calls that rustix has not.

#![allow(unsafe_code)]

use std::io::Write;
use std::mem::size_of;
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};

/// linux/userfaultfd.h: struct uffdio_api, its call, its version; faults of the user's code alone; a fault may be a signal
#[repr(C)]
struct Api {
    api: u64,
    features: u64,
    ioctls: u64,
}
const UFFDIO_API: libc::c_ulong = (3 << 30) | ((size_of::<Api>() as libc::c_ulong) << 16) | (0xAA << 8) | 0x3F;
const UFFD_API: u64 = 0xAA;
const UFFD_FEATURE_SIGBUS: u64 = 1 << 7;
const UFFD_USER_MODE_ONLY: i32 = 1;
/// linux/landlock.h
const LANDLOCK_CREATE_RULESET_VERSION: u32 = 1;

pub fn told() -> String {
    format!("userfaultfd {}\nlandlock {}\n", if userfaultfd() { "yes" } else { "no" }, landlock())
}

fn userfaultfd() -> bool {
    // SAFETY: only flags
    let fd = unsafe { libc::syscall(libc::SYS_userfaultfd, libc::O_CLOEXEC | libc::O_NONBLOCK | UFFD_USER_MODE_ONLY) };
    let Ok(fd @ 0..) = i32::try_from(fd) else { return false };
    // SAFETY: a new descriptor of this function's
    let fd = unsafe { OwnedFd::from_raw_fd(fd) };
    let mut api = Api { api: UFFD_API, features: UFFD_FEATURE_SIGBUS, ioctls: 0 };
    // SAFETY: the call reads and writes one struct uffdio_api
    unsafe { libc::ioctl(fd.as_raw_fd(), UFFDIO_API as _, &mut api) == 0 }
}

/// The version of landlock's ABI.
fn landlock() -> i64 {
    // SAFETY: with this flag the kernel takes no attributes
    unsafe { libc::syscall(libc::SYS_landlock_create_ruleset, std::ptr::null::<u8>(), 0usize, LANDLOCK_CREATE_RULESET_VERSION) }.max(0)
}

/// Ends the program without the clean-up of a graphics driver.
pub fn end(status: u8) -> ! {
    let _ = std::io::stdout().flush();
    // SAFETY: nothing of this program is left to do
    unsafe { libc::_exit(status.into()) }
}

#[cfg(test)]
mod tests {
    #[test]
    fn the_calls_number() {
        assert_eq!(super::UFFDIO_API, 0xC018_AA3F); // linux/userfaultfd.h: _IOWR(0xAA, 0x3F, struct uffdio_api)
    }
}

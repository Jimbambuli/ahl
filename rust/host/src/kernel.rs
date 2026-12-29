//! What has no safe form in rustix: this crate's only unsafe code.
#![allow(unsafe_code)]

use std::os::unix::process::CommandExt;
use std::process::Command;

extern "C" {
    fn signal(number: i32, handler: usize) -> usize;
    #[cfg(target_env = "gnu")]
    fn gnu_get_libc_version() -> *const std::ffi::c_char;
}
const SIGTERM: i32 = 15;
const SIG_IGN: usize = 1;

/// SIGTERM goes to all processes at a session's end; COMMAND's goes on.
pub fn goes_on(command: &mut Command) -> &mut Command {
    // SAFETY: between fork and exec: signal(2) alone, which is async-signal-safe
    unsafe {
        command.pre_exec(|| {
            signal(SIGTERM, SIG_IGN);
            Ok(())
        })
    }
}

/// The system's glibc; none: another C library.
pub fn glibc() -> Option<(u32, u32)> {
    #[cfg(target_env = "gnu")]
    {
        // SAFETY: a constant text of the library
        let version = unsafe { std::ffi::CStr::from_ptr(gnu_get_libc_version()) };
        let mut parts = version.to_str().ok()?.split('.').map(|n| n.parse().ok());
        Some((parts.next()??, parts.next()??))
    }
    #[cfg(not(target_env = "gnu"))]
    None
}

//! What has no safe form in rustix: this crate's only unsafe code.
#![allow(unsafe_code)]

use std::os::unix::process::CommandExt;
use std::process::Command;

extern "C" {
    fn signal(number: i32, handler: usize) -> usize;
    fn fcntl(fd: i32, command: i32, ...) -> i32;
    #[cfg(target_env = "gnu")]
    fn gnu_get_libc_version() -> *const std::ffi::c_char;
}
const SIGTERM: i32 = 15;
const SIG_IGN: usize = 1;
const F_SETFD: i32 = 2;
const FD_CLOEXEC: i32 = 1;

/// What this process inherited beside its input, output and errors it keeps to itself: the world has numbers of its own (world/src/broker.rs). An
/// AppImage's mount lasts while one of them is open, a pipe of its runtime.
pub fn keep_inherited() {
    let all: Vec<i32> = std::fs::read_dir("/proc/self/fd").into_iter().flatten().flatten().filter_map(|e| e.file_name().to_str()?.parse().ok()).collect();
    for fd in all.into_iter().filter(|fd| *fd > 2) {
        // SAFETY: a flag of a descriptor, open or not; whoever has it here goes on with it
        unsafe { fcntl(fd, F_SETFD, FD_CLOEXEC) };
    }
}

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

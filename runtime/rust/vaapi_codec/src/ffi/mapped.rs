//! A buffer of the HAL's as the processor sees it.

use super::raw::ioctl;
use rustix::io::Errno;
use rustix::mm::{mmap, munmap, MapFlags, ProtFlags};
use std::os::fd::{AsRawFd, OwnedFd};
use std::ptr::null_mut;

const DMA_BUF_IOCTL_SYNC: u64 = 0x4008_6200;
const BOTH: u64 = 3;
const END: u64 = 4;

pub struct Mapped<'a> {
    fd: &'a OwnedFd,
    at: *mut u8,
    size: usize,
}

impl<'a> Mapped<'a> {
    /// SIZE: the buffer's.
    pub fn new(fd: &'a OwnedFd, size: u64) -> Result<Mapped<'a>, Errno> {
        let size = usize::try_from(size).map_err(|_| Errno::INVAL)?;
        // SAFETY: a new mapping.
        let at = unsafe { mmap(null_mut(), size, ProtFlags::READ | ProtFlags::WRITE, MapFlags::SHARED, fd, 0)? };
        let m = Mapped { fd, at: at.cast(), size };
        m.sync(BOTH);
        Ok(m)
    }

    pub fn bytes(&mut self) -> &mut [u8] {
        // SAFETY: mapped as long as SELF lives. (What the HAL's side writes meanwhile are bytes too: nothing is decided by them)
        unsafe { std::slice::from_raw_parts_mut(self.at, self.size) }
    }

    /// (a memfd knows no such call)
    fn sync(&self, flags: u64) {
        // SAFETY: struct dma_buf_sync is these flags.
        unsafe { ioctl(self.fd.as_raw_fd(), DMA_BUF_IOCTL_SYNC, &raw const flags) };
    }
}

impl Drop for Mapped<'_> {
    fn drop(&mut self) {
        self.sync(BOTH | END);
        // SAFETY: made by new().
        let _ = unsafe { munmap(self.at.cast(), self.size) };
    }
}

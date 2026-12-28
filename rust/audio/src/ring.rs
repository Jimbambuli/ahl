//! A stream's ring in shared memory (struct ahl_audio_shared and the data behind it); the HAL has the other end. The sound server's real-time thread
//! moves the data, the thread that serves the HAL flushes and tells states: all by atomics, nothing waits. What the HAL writes is not trusted: an
//! index of its that cannot be is an empty (or full) ring.
#![allow(unsafe_code)]

use rustix::fs::{fcntl_add_seals, ftruncate, memfd_create, MemfdFlags, SealFlags};
use rustix::io;
use rustix::mm::{mmap, munmap, MapFlags, ProtFlags};
use rustix::thread::futex;
use std::ffi::c_void;
use std::os::fd::{AsFd, BorrowedFd, OwnedFd};
use std::ptr::{copy_nonoverlapping, null_mut, write_bytes};
use std::sync::atomic::{fence, AtomicI64, AtomicU32, Ordering::*};

/// Where the ring begins (AHL_AUDIO_DATA).
const DATA: usize = 4096;

#[repr(C, align(64))]
struct Line<T>(T);

/// struct ahl_audio_shared
#[repr(C)]
struct Shared {
    write: Line<AtomicU32>,
    read: Line<AtomicU32>,
    wake: Line<[AtomicU32; 3]>, // wake, waiting, state
    cycle: Line<Cycle>,
}
#[repr(C)]
struct Cycle {
    seq: AtomicU32,
    index: AtomicU32,
    now_ns: AtomicI64,
    delay: AtomicI64,
    queued: AtomicI64,
}
const _: () = assert!(size_of::<Shared>() == 256 && std::mem::offset_of!(Shared, cycle) == 192 && std::mem::offset_of!(Cycle, queued) == 24);

/// What the HAL's worker does with the stream (enum ahl_audio_state).
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum State {
    Ok = 0,
    /// capture: the sound server has no source for it, the HAL records silence in time
    Quiet = 1,
    /// the stream failed or the sound server ended
    Broken = 2,
}

pub struct Ring {
    shared: *mut c_void,
    memfd: OwnedFd,
    /// bytes of the ring, a power of two
    size: u32,
    /// bytes per frame
    stride: u32,
    /// the helper's own index, of which the shared one is a copy: a flush moves it, too
    index: AtomicU32,
    input: bool,
}
// SAFETY: the mapping is there as long as the Ring; everything in it is reached by atomics, or, the data, by the one thread that moves it
unsafe impl Send for Ring {}
unsafe impl Sync for Ring {}

impl Ring {
    /// Room for two buffers of FRAMES, so a write of the HAL's never waits longer than the graph's next cycle.
    pub fn new(input: bool, stride: u32, frames: u32) -> io::Result<Ring> {
        let want = u64::from(frames) * 2 * u64::from(stride);
        let size = u32::try_from(want.next_power_of_two().max(4096)).ok().filter(|_| stride > 0).ok_or(io::Errno::INVAL)?;
        // sealed: the HAL cannot shrink it below the sound server's thread
        let memfd = memfd_create("ahl-audio", MemfdFlags::CLOEXEC | MemfdFlags::ALLOW_SEALING)?;
        ftruncate(&memfd, DATA as u64 + u64::from(size))?;
        fcntl_add_seals(&memfd, SealFlags::SHRINK | SealFlags::GROW | SealFlags::SEAL)?;
        // SAFETY: a new mapping, of a file that keeps its size
        let shared = unsafe { mmap(null_mut(), DATA + size as usize, ProtFlags::READ | ProtFlags::WRITE, MapFlags::SHARED, &memfd, 0)? };
        Ok(Ring { shared, memfd, size, stride, index: AtomicU32::new(0), input })
    }

    fn shared(&self) -> &Shared {
        // SAFETY: mapped, zeros at first, atomics only
        unsafe { &*self.shared.cast() }
    }

    /// Where the byte at INDEX is, and how many follow it until the ring's end.
    fn at(&self, index: u32) -> (*mut u8, u32) {
        let at = index & (self.size - 1);
        // SAFETY: within the mapping
        (unsafe { self.shared.cast::<u8>().add(DATA + at as usize) }, self.size - at)
    }

    pub fn size(&self) -> u32 {
        self.size
    }
    pub fn stride(&self) -> u32 {
        self.stride
    }
    pub fn is_input(&self) -> bool {
        self.input
    }

    /// The HAL's worker looks at the ring again.
    pub fn wake(&self) {
        let [wake, waiting, _] = &self.shared().wake.0;
        wake.fetch_add(1, SeqCst);
        if waiting.swap(0, SeqCst) != 0 {
            let _ = futex::wake(wake, futex::Flags::empty(), i32::MAX as u32);
        }
    }

    pub fn tell(&self, state: State) {
        if self.shared().wake.0[2].swap(state as u32, AcqRel) != state as u32 {
            self.wake();
        }
    }

    /// The server's cycle, with the ring's index at its end: its time (CLOCK_MONOTONIC, ns), and the frames between the graph and the device and
    /// between the ring and the graph.
    pub fn cycle(&self, now_ns: i64, delay: i64, queued: i64) {
        let c = &self.shared().cycle.0;
        let seq = c.seq.load(Relaxed) | 1;
        c.seq.store(seq, Relaxed);
        fence(Release);
        c.index.store(self.index.load(Relaxed), Relaxed);
        c.now_ns.store(now_ns, Relaxed);
        c.delay.store(delay, Relaxed);
        c.queued.store(queued, Relaxed);
        c.seq.store(seq.wrapping_add(1), Release);
    }

    fn moved(&self, mine: u32, n: u32) {
        let _ = self.index.compare_exchange(mine, mine.wrapping_add(n), AcqRel, Acquire); // (not if a flush moved it)
        let s = self.shared();
        if self.input { &s.write.0 } else { &s.read.0 }.store(self.index.load(Acquire), Release);
    }

    fn whole(&self, n: u32) -> u32 {
        n - n % self.stride
    }

    /// Capture: whole frames of N bytes, F writes them at (place, from the N's byte, bytes); what does not fit is dropped.
    fn put(&self, n: usize, f: impl Fn(*mut u8, usize, usize)) -> u32 {
        let mine = self.index.load(Acquire);
        let filled = mine.wrapping_sub(self.shared().read.0.load(Acquire));
        let n = self.whole(u32::try_from(n).unwrap_or(u32::MAX).min(self.size.saturating_sub(filled)));
        let (to, end) = self.at(mine);
        let first = n.min(end);
        f(to, 0, first as usize);
        f(self.at(0).0, first as usize, (n - first) as usize);
        self.moved(mine, n);
        n
    }

    /// Capture: what has come; what does not fit is dropped (an overrun). The bytes that fit.
    pub fn put_data(&self, from: &[u8]) -> u32 {
        // SAFETY: put stays within the ring and within FROM
        self.put(from.len(), |to, at, n| unsafe { copy_nonoverlapping(from.as_ptr().add(at), to, n) })
    }

    /// Capture: N bytes of silence, where the server says it lost some.
    pub fn put_silence(&self, n: usize) -> u32 {
        // SAFETY: put stays within the ring
        self.put(n, |to, _, n| unsafe { write_bytes(to, 0, n) })
    }

    /// Playback: into TO whole frames of what the HAL has written; the bytes there were.
    pub fn take(&self, to: &mut [u8]) -> usize {
        let mine = self.index.load(Acquire);
        let there = self.shared().write.0.load(Acquire).wrapping_sub(mine);
        let there = if there > self.size { 0 } else { there };
        let n = self.whole(there.min(u32::try_from(to.len()).unwrap_or(u32::MAX)));
        let (from, end) = self.at(mine);
        let first = n.min(end) as usize;
        // SAFETY: both parts are within the ring and TO
        unsafe {
            copy_nonoverlapping(from, to.as_mut_ptr(), first);
            copy_nonoverlapping(self.at(0).0, to.as_mut_ptr().add(first), n as usize - first);
        }
        self.moved(mine, n);
        n as usize
    }

    /// Playback: what the HAL wrote is dropped.
    pub fn flush(&self) {
        let s = self.shared();
        let written = s.write.0.load(Acquire);
        self.index.store(written, Release);
        s.read.0.store(written, Release);
    }
}

impl AsFd for Ring {
    fn as_fd(&self) -> BorrowedFd<'_> {
        self.memfd.as_fd()
    }
}

impl Drop for Ring {
    fn drop(&mut self) {
        // SAFETY: the mapping of new()
        let _ = unsafe { munmap(self.shared, DATA + self.size as usize) };
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    impl Ring {
        /// In the HAL's place: WRITE and READ as it leaves them, and the ring's bytes.
        fn hal(&self) -> (&AtomicU32, &AtomicU32, &mut [u8]) {
            let s = self.shared();
            (&s.write.0, &s.read.0, unsafe { std::slice::from_raw_parts_mut(self.at(0).0, self.size as usize) })
        }
    }

    #[test]
    fn played() {
        let r = Ring::new(false, 4, 960).unwrap();
        assert_eq!(r.size(), 8192);
        let (write, read, data) = r.hal();
        for (i, b) in data.iter_mut().enumerate() {
            *b = (i / 4) as u8;
        }
        let mut to = [0xee; 6000];
        assert_eq!(r.take(&mut to), 0);
        write.store(6000, Release);
        assert_eq!((r.take(&mut to[..5001]), read.load(Acquire)), (5000, 5000)); // whole frames
        write.store(5000 + 8192, Release);
        assert_eq!(r.take(&mut to), 6000); // over the ring's end
        assert_eq!((to[0], to[3192], to[5999]), ((5000 / 4) as u8, 0, ((5000 + 5999 - 8192) / 4) as u8));
        write.store(11000 + 8193, Release); // more than there can be
        assert_eq!(r.take(&mut to), 0);
        r.flush();
        assert_eq!((read.load(Acquire), r.take(&mut to)), (19193, 0));
    }

    #[test]
    fn captured() {
        let r = Ring::new(true, 2, 1).unwrap();
        let (write, read, data) = r.hal();
        assert_eq!(r.size(), 4096);
        assert_eq!((r.put_data(&[7; 4000]), r.put_data(&[8; 4000])), (4000, 96)); // the rest is dropped
        assert_eq!((write.load(Acquire), data[3999], data[4000]), (4096, 7, 8));
        read.store(4000, Release);
        assert_eq!((r.put_silence(9000), data[0], data[3999]), (4000, 0, 0));
        read.store(9000, Release); // more than there was
        assert_eq!(r.put_data(&[1; 2]), 0);
    }

    #[test]
    fn indices_wrap() {
        let r = Ring::new(false, 4, 960).unwrap();
        let (write, _, _) = r.hal();
        write.store(u32::MAX - 3, Release);
        r.flush();
        write.store(4, Release);
        assert_eq!(r.take(&mut [0; 100]), 8);
    }

    #[test]
    fn what_cannot_be() {
        assert!(Ring::new(false, 0, 960).is_err());
        assert!(Ring::new(false, 256, 1 << 24).is_err());
        assert_eq!(Ring::new(false, 256, 1 << 20).unwrap().size(), 1 << 29);
    }

    #[test]
    fn states_wake() {
        let r = Ring::new(true, 2, 1).unwrap();
        let wake = || r.shared().wake.0[0].load(Acquire);
        r.tell(State::Ok);
        assert_eq!(wake(), 0);
        r.tell(State::Quiet);
        r.tell(State::Quiet);
        assert_eq!(wake(), 1);
        r.cycle(5, 6, 7);
        let c = &r.shared().cycle.0;
        assert_eq!((c.seq.load(Acquire), c.now_ns.load(Acquire), c.queued.load(Acquire)), (2, 5, 7));
    }
}

//! Messages (MIDI) from the program's thread (put) to the real-time thread (next): u32 length and the bytes, in a ring. Neither waits.
#![forbid(unsafe_code)]

use std::sync::atomic::{AtomicU32, AtomicU8, Ordering::*};

const SIZE: u32 = 1 << 16;

pub struct Ring {
    data: Box<[AtomicU8]>,
    /// count bytes, wrap at 2^32
    written: AtomicU32,
    read: AtomicU32,
}

impl Default for Ring {
    fn default() -> Ring {
        Ring::new()
    }
}

impl Ring {
    pub fn new() -> Ring {
        Ring { data: (0..SIZE).map(|_| AtomicU8::new(0)).collect(), written: AtomicU32::new(0), read: AtomicU32::new(0) }
    }

    fn at(&self, index: u32) -> &AtomicU8 {
        &self.data[(index % SIZE) as usize]
    }

    /// false: it does not fit, nothing is written.
    pub fn put(&self, message: &[u8]) -> bool {
        let w = self.written.load(Relaxed);
        let free = SIZE - w.wrapping_sub(self.read.load(Acquire));
        let Some(length) = u32::try_from(message.len()).ok().filter(|n| *n < free && *n + 4 <= free) else { return false };
        for (i, b) in length.to_le_bytes().iter().chain(message).enumerate() {
            self.at(w.wrapping_add(i as u32)).store(*b, Relaxed);
        }
        self.written.store(w.wrapping_add(4 + length), Release);
        true
    }

    /// The next message, if TAKE has room for its bytes (Some); one it has none for stays the next.
    pub fn next<'a>(&self, take: impl FnOnce(usize) -> Option<&'a mut [u8]>) -> Option<usize> {
        let r = self.read.load(Relaxed);
        if self.written.load(Acquire) == r {
            return None;
        }
        let length = u32::from_le_bytes([0, 1, 2, 3].map(|i| self.at(r.wrapping_add(i)).load(Relaxed)));
        let to = take(length as usize)?;
        for (i, b) in to.iter_mut().enumerate() {
            *b = self.at(r.wrapping_add(4 + i as u32)).load(Relaxed);
        }
        self.read.store(r.wrapping_add(4 + length), Release);
        Some(length as usize)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn there_and_full() {
        let r = Ring::new();
        let mut b = [0; 2000];
        assert_eq!(r.next(|_| unreachable!()), None);
        for i in 0..200u32 {
            let m = vec![i as u8; 1 + (i as usize * 37) % 1500];
            assert!(r.put(&m));
            assert_eq!(r.next(|_| None), None); // no room: it stays
            assert_eq!(r.next(|n| Some(&mut b[..n])), Some(m.len()));
            assert_eq!(b[..m.len()], m);
        }
        let n = (0..).take_while(|_| r.put(&[1; 1020])).count();
        assert_eq!(n, 64);
        assert!(!r.put(&[]) && !r.put(&[0; SIZE as usize]));
        assert_eq!((0..).take_while(|_| r.next(|n| Some(&mut b[..n])) == Some(1020)).count(), 64);
    }

    #[test]
    fn two_threads() {
        let r = std::sync::Arc::new(Ring::new());
        let w = r.clone();
        let writer = std::thread::spawn(move || {
            for i in 0..100_000u32 {
                while !w.put(&i.to_le_bytes()[..1 + i as usize % 4]) {
                    std::thread::yield_now();
                }
            }
        });
        let mut b = [0; 4];
        for i in 0..100_000u32 {
            let n = loop {
                match r.next(|n| Some(&mut b[..n])) {
                    Some(n) => break n,
                    None => std::thread::yield_now(),
                }
            };
            assert_eq!(b[..n], i.to_le_bytes()[..1 + i as usize % 4]);
        }
        writer.join().unwrap();
    }
}

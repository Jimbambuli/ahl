//! The messages between the broker and the helper, little endian: u8 type, u8 port, u16 length, u32 device, i64 time (CLOCK_MONOTONIC, ns), then length
//! bytes, written in one piece:
//!   out: 'A' a device came ("USB|VIRTUAL\nNAME\nINPUTS\n" and one line per port, inputs first: what Android sends to), 'R' it went,
//!        'L' the devices there at the start are told, 'D' MIDI from a device's output
//!   in:  'O' open a device, 'C' close it, 'D' one MIDI message for a device's input (a system exclusive in parts: the next begin with F7)
#![forbid(unsafe_code)]

use crate::devices::Device;
use base::{About, Failed, Result};
use rustix::event::{poll, PollFd, PollFlags};
use rustix::io::{read, write, Errno};
use rustix::pipe::PIPE_BUF;
use std::os::fd::BorrowedFd;

const HEAD: usize = 16;
/// Bytes of a message that is written in one piece.
pub const MOST: usize = PIPE_BUF - HEAD;

#[derive(PartialEq, Eq, Debug)]
pub enum Request<'a> {
    Open(u32),
    Close(u32),
    Data(u32, u8, &'a [u8]),
    Unknown,
}

/// The broker's messages, as they come in pieces.
pub struct Requests {
    b: Box<[u8; 2 * PIPE_BUF]>,
    from: usize,
    to: usize,
}

impl Default for Requests {
    fn default() -> Requests {
        Requests { b: Box::new([0; 2 * PIPE_BUF]), from: 0, to: 0 }
    }
}

impl Requests {
    /// What is there; false: the broker has closed its end.
    pub fn read(&mut self, input: BorrowedFd) -> rustix::io::Result<bool> {
        self.b.copy_within(self.from..self.to, 0);
        (self.from, self.to) = (0, self.to - self.from);
        match read(input, &mut self.b[self.to..]) {
            Err(Errno::INTR | Errno::AGAIN) => Ok(true),
            r => r.map(|n| {
                self.to += n;
                n > 0
            }),
        }
    }

    /// The next whole one. Err: what comes is none of the protocol's.
    pub fn next(&mut self) -> Result<Option<Request<'_>>> {
        let Some((head, rest)) = self.b[self.from..self.to].split_at_checked(HEAD) else { return Ok(None) };
        let length = usize::from(u16::from_le_bytes([head[2], head[3]]));
        if length > MOST {
            return Err(Failed::new("the broker: a message that is too long"));
        }
        let Some(data) = rest.get(..length) else { return Ok(None) };
        self.from += HEAD + length;
        let device = u32::from_le_bytes([head[4], head[5], head[6], head[7]]);
        Ok(Some(match head[0] {
            b'O' => Request::Open(device),
            b'C' => Request::Close(device),
            b'D' => Request::Data(device, head[1], data),
            _ => Request::Unknown,
        }))
    }
}

pub enum Tell<'a> {
    Came(u32, &'a Device),
    Gone(u32),
    Listed,
}

fn message<'a>(b: &'a mut [u8; PIPE_BUF], kind: u8, port: u8, device: u32, time: i64, data: &[u8]) -> &'a [u8] {
    let data = &data[..data.len().min(MOST)];
    (b[0], b[1]) = (kind, port);
    b[2..4].copy_from_slice(&(data.len() as u16).to_le_bytes());
    b[4..8].copy_from_slice(&device.to_le_bytes());
    b[8..16].copy_from_slice(&time.to_le_bytes());
    b[HEAD..HEAD + data.len()].copy_from_slice(data);
    &b[..HEAD + data.len()]
}

/// To the broker, waiting for it if need be.
pub fn tell(t: &Tell) -> Result<()> {
    let mut b = [0; PIPE_BUF];
    let m = match t {
        Tell::Came(n, d) => message(&mut b, b'A', 0, *n, 0, d.describe().as_bytes()),
        Tell::Gone(n) => message(&mut b, b'R', 0, *n, 0, &[]),
        Tell::Listed => message(&mut b, b'L', 0, 0, 0, &[]),
    };
    let output = rustix::stdio::stdout();
    loop {
        match write(output, m) {
            Err(Errno::INTR) => {}
            Err(Errno::AGAIN) => {
                let _: rustix::io::Result<usize> = poll(&mut [PollFd::from_borrowed_fd(output, PollFlags::OUT)], None);
            }
            r => return r.map(|_| ()).about("the broker"),
        }
    }
}

/// MIDI of a device's, from the real-time thread: false: the broker does not take it now, it is lost.
pub fn data(device: u32, port: u8, time: i64, data: &[u8]) -> bool {
    let mut b = [0; PIPE_BUF];
    data.chunks(MOST).all(|part| write(rustix::stdio::stdout(), message(&mut b, b'D', port, device, time, part)).is_ok())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::fd::AsFd;

    #[test]
    fn requests_in_pieces() {
        let (from, to) = rustix::pipe::pipe().unwrap();
        let mut b = [0; PIPE_BUF];
        let mut all = message(&mut b, b'D', 3, 7, 5, &[0x90, 60, 64]).to_vec();
        for kind in [b'O', b'C', b'x'] {
            all.extend(message(&mut b, kind, 0, 8, 0, &[]));
        }
        let mut r = Requests::default();
        let mut seen = vec![];
        for part in all.chunks(5) {
            write(&to, part).unwrap();
            assert!(r.read(from.as_fd()).unwrap());
            while let Some(m) = r.next().unwrap() {
                seen.push(format!("{m:?}"));
            }
        }
        assert_eq!(seen, ["Data(7, 3, [144, 60, 64])", "Open(8)", "Close(8)", "Unknown"]);
        // the longest there is, twice in the buffer; a longer one is an error
        let long = message(&mut b, b'D', 0, 1, 0, &[1; MOST]).to_vec();
        for _ in 0..5 {
            write(&to, &long).unwrap();
            write(&to, &long[..100]).unwrap();
            assert!(r.read(from.as_fd()).unwrap());
            assert!(matches!(r.next(), Ok(Some(Request::Data(1, 0, d))) if d.len() == MOST));
            assert_eq!(r.next().unwrap(), None);
            write(&to, &long[100..]).unwrap();
            assert!(r.read(from.as_fd()).unwrap());
            assert!(matches!(r.next(), Ok(Some(Request::Data(..)))));
        }
        write(&to, &[b'D', 0, 0xff, 0xff, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]).unwrap();
        assert!(r.read(from.as_fd()).unwrap() && r.next().is_err());
        drop(to);
        assert!(!r.read(from.as_fd()).unwrap());
    }
}

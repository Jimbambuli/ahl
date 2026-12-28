//! The frames of the broker's socket (ahl.DesktopBridge), each way: u32 length of the body, u32 id, u32 code, u32 descriptors (SCM_RIGHTS with the
//! frame's first byte), the body. Little endian. The broker's operations are answered with the code 0 and their id; signals, owners of names and
//! calls to exported objects come with the id 0. One that ends in the middle of a frame has ended.

use base::wire::Reader;
use base::{About, Failed, Result};
use rustix::io::Errno;
use rustix::net::{recvmsg, sendmsg, RecvAncillaryBuffer, RecvAncillaryMessage, RecvFlags, ReturnFlags, SendAncillaryBuffer, SendAncillaryMessage, SendFlags};
use std::io::{IoSlice, IoSliceMut};
use std::mem::MaybeUninit;
use std::os::fd::{AsFd, BorrowedFd, OwnedFd};

/// The most descriptors of a frame: what one read of the broker's takes (LocalSocket).
pub const MAX_FDS: usize = 64;
/// D-Bus' own limit of a message
const MAX_BODY: u32 = 128 << 20;
const HEAD: usize = 16;

pub struct Frame {
    pub id: u32,
    pub code: u32,
    pub body: Vec<u8>,
    pub fds: Vec<OwnedFd>,
}

/// The next frame of the broker's; none: it has ended.
pub fn receive(socket: impl AsFd) -> Result<Option<Frame>> {
    let (mut head, mut fds) = ([0; HEAD], vec![]);
    if !fill(&socket, &mut head, &mut fds)? {
        return Ok(None);
    }
    let mut r = Reader::new(&head);
    let (length, id, code, number) = (r.u32()?, r.u32()?, r.u32()?, r.u32()?);
    if length > MAX_BODY || number as usize != fds.len() {
        return Err(Failed::new("a broken frame"));
    }
    let mut body = vec![0; length as usize];
    // (descriptors in the middle of a frame belong to none)
    Ok(fill(&socket, &mut body, &mut vec![])?.then_some(Frame { id, code, body, fds }))
}

fn fill(socket: impl AsFd, buffer: &mut [u8], fds: &mut Vec<OwnedFd>) -> Result<bool> {
    let mut at = 0;
    while at < buffer.len() {
        let mut space = [MaybeUninit::uninit(); rustix::cmsg_space!(ScmRights(MAX_FDS))];
        let mut control = RecvAncillaryBuffer::new(&mut space);
        let got = match recvmsg(&socket, &mut [IoSliceMut::new(&mut buffer[at..])], &mut control, RecvFlags::CMSG_CLOEXEC) {
            Err(Errno::INTR) => continue,
            Err(Errno::CONNRESET) => return Ok(false),
            got => got.about("the broker")?,
        };
        for m in control.drain() {
            if let RecvAncillaryMessage::ScmRights(all) = m {
                fds.extend(all);
            }
        }
        if got.flags.contains(ReturnFlags::CTRUNC) {
            return Err(Failed::new("a frame with too many descriptors"));
        }
        if got.bytes == 0 {
            return Ok(false);
        }
        at += got.bytes;
    }
    Ok(true)
}

/// false: the broker has ended.
pub fn send(socket: impl AsFd, f: &Frame) -> Result<bool> {
    let (Ok(length), Ok(number)) = (u32::try_from(f.body.len()), u32::try_from(f.fds.len())) else { return Err(Failed::new("a frame that is too long")) };
    let frame = [&length.to_le_bytes()[..], &f.id.to_le_bytes(), &f.code.to_le_bytes(), &number.to_le_bytes(), &f.body].concat();
    let fds: Vec<BorrowedFd> = f.fds.iter().map(|f| f.as_fd()).collect();
    let mut at = 0;
    while at < frame.len() {
        let mut space = [MaybeUninit::uninit(); rustix::cmsg_space!(ScmRights(MAX_FDS))];
        let mut control = SendAncillaryBuffer::new(&mut space);
        if at == 0 && !fds.is_empty() && !control.push(SendAncillaryMessage::ScmRights(&fds)) {
            return Err(Failed::new("a frame with too many descriptors"));
        }
        match sendmsg(&socket, &[IoSlice::new(&frame[at..])], &mut control, SendFlags::NOSIGNAL) {
            Err(Errno::INTR) => {}
            Err(Errno::PIPE | Errno::CONNRESET) => return Ok(false),
            sent => at += sent.about("the broker")?,
        }
    }
    Ok(true)
}

#[cfg(test)]
mod tests {
    use super::*;
    use rustix::net::{socketpair, AddressFamily, SocketFlags, SocketType};

    fn pair() -> (OwnedFd, OwnedFd) {
        socketpair(AddressFamily::UNIX, SocketType::STREAM, SocketFlags::CLOEXEC, None).unwrap()
    }

    #[test]
    fn frames_one_after_the_other() {
        let (a, b) = pair();
        let fds = |n| (0..n).map(|_| std::fs::File::open("/dev/null").unwrap().into()).collect::<Vec<OwnedFd>>();
        let sender = std::thread::spawn(move || {
            for (id, size, n) in [(1, 0, 0), (2, 3_000_000, MAX_FDS), (3, 5, 1)] {
                assert!(send(&a, &Frame { id, code: 7, body: vec![id as u8; size], fds: fds(n) }).unwrap());
            }
        });
        for (id, size, n) in [(1, 0, 0), (2, 3_000_000, MAX_FDS), (3, 5, 1)] {
            let f = receive(&b).unwrap().unwrap();
            assert_eq!((f.id, f.code, f.body.len(), f.fds.len()), (id, 7, size, n));
            assert!(f.body.iter().all(|x| u32::from(*x) == id));
        }
        sender.join().unwrap();
        assert!(receive(&b).unwrap().is_none());
        assert!(!send(&b, &Frame { id: 1, code: 1, body: vec![], fds: vec![] }).unwrap());
    }

    #[test]
    fn a_broken_frame() {
        for head in [[MAX_BODY + 1, 1, 1, 0], [0, 1, 1, 1]] {
            let (a, b) = pair();
            rustix::io::write(&a, &head.iter().flat_map(|v: &u32| v.to_le_bytes()).collect::<Vec<_>>()).unwrap();
            assert!(receive(&b).is_err());
        }
        let (a, b) = pair();
        rustix::io::write(&a, &[1, 0, 0]).unwrap();
        drop(a);
        assert!(receive(&b).unwrap().is_none());
    }
}

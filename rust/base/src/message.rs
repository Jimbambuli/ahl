//! Messages with descriptors over a socket that keeps their bounds (SOCK_SEQPACKET): how the helpers speak with the world's side. The other
//! side is not trusted: a message is cut or it is whole, never assumed; its descriptors have an owner from the start.

use rustix::net::{recvmsg, sendmsg, RecvAncillaryBuffer, RecvAncillaryMessage, RecvFlags, ReturnFlags, SendAncillaryBuffer, SendAncillaryMessage, SendFlags};
use std::io::{self, IoSlice, IoSliceMut};
use std::mem::MaybeUninit;
use std::os::fd::{AsFd, BorrowedFd, OwnedFd};

/// The most descriptors of one message.
pub const MOST: usize = 8;

/// One message into BUFFER: its length and its descriptors; none: the other side has closed. One that BUFFER or MOST does not hold is an error
/// (InvalidData), and nothing of it is kept.
pub fn receive(socket: impl AsFd, buffer: &mut [u8]) -> io::Result<Option<(usize, Vec<OwnedFd>)>> {
    let mut space = [MaybeUninit::uninit(); rustix::cmsg_space!(ScmRights(MOST))];
    let mut control = RecvAncillaryBuffer::new(&mut space);
    let got = recvmsg(&socket, &mut [IoSliceMut::new(buffer)], &mut control, RecvFlags::CMSG_CLOEXEC)?;
    let mut fds = vec![];
    for m in control.drain() {
        if let RecvAncillaryMessage::ScmRights(all) = m {
            fds.extend(all);
        }
    }
    if fds.len() > MOST || got.flags.intersects(ReturnFlags::TRUNC | ReturnFlags::CTRUNC) {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "a message that is too long"));
    }
    Ok((got.bytes > 0 || !fds.is_empty()).then_some((got.bytes, fds)))
}

/// MESSAGE and copies of FDS as one message.
pub fn send(socket: impl AsFd, message: &[u8], fds: &[BorrowedFd]) -> io::Result<()> {
    let mut space = [MaybeUninit::uninit(); rustix::cmsg_space!(ScmRights(MOST))];
    let mut control = SendAncillaryBuffer::new(&mut space);
    if fds.len() > MOST || (!fds.is_empty() && !control.push(SendAncillaryMessage::ScmRights(fds))) {
        return Err(io::Error::new(io::ErrorKind::InvalidInput, "too many descriptors"));
    }
    sendmsg(&socket, &[IoSlice::new(message)], &mut control, SendFlags::NOSIGNAL)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use rustix::net::{socketpair, AddressFamily, SocketFlags, SocketType};
    use std::io::Read;

    #[test]
    fn whole_or_refused() {
        let (a, b) = socketpair(AddressFamily::UNIX, SocketType::SEQPACKET, SocketFlags::CLOEXEC, None).unwrap();
        let (mut out, end) = {
            let (r, w) = rustix::pipe::pipe().unwrap();
            (std::fs::File::from(r), w)
        };
        send(&a, b"one", &[end.as_fd()]).unwrap();
        drop(end);
        let mut buffer = [0; 4];
        let (n, fds) = receive(&b, &mut buffer).unwrap().unwrap();
        assert_eq!((&buffer[..n], fds.len()), (&b"one"[..], 1));
        std::io::Write::write_all(&mut std::fs::File::from(fds.into_iter().next().unwrap()), b"through").unwrap();
        let mut said = String::new();
        out.read_to_string(&mut said).unwrap();
        assert_eq!(said, "through");
        let null = std::fs::File::open("/dev/null").unwrap();
        send(&a, b"too long", &[null.as_fd()]).unwrap();
        assert_eq!(receive(&b, &mut buffer).unwrap_err().kind(), io::ErrorKind::InvalidData);
        send(&a, b"next", &[]).unwrap();
        assert_eq!(receive(&b, &mut buffer).unwrap().unwrap().0, 4);
        assert!(send(&a, b"x", &[null.as_fd(); MOST + 1]).is_err());
        drop(a);
        assert!(receive(&b, &mut buffer).unwrap().is_none());
    }
}

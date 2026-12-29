//! Connections to PipeWire for a program whose sandbox has not its socket: from `ahl sandbox connect` outside, at the other end of AHL_PIPEWIRE_FD.
#![allow(unsafe_code)]

use rustix::event::{poll, PollFd, PollFlags, Timespec};
use rustix::io::{fcntl_setfd, FdFlags};
use rustix::net::{recvmsg, send, RecvAncillaryBuffer, RecvAncillaryMessage, RecvFlags, SendFlags};
use std::io::{Error, ErrorKind, IoSliceMut, Result};
use std::mem::MaybeUninit;
use std::os::fd::{FromRawFd, OwnedFd};

/// It answers at once: a connection to a local socket.
const LIMIT: Timespec = Timespec { tv_sec: 2, tv_nsec: 0 };

pub struct Connector(OwnedFd);

impl Connector {
    /// None: the start named no PipeWire. Once in a program.
    pub fn of_environment() -> Option<Connector> {
        let fd = std::env::var("AHL_PIPEWIRE_FD").ok()?.parse().ok().filter(|f| *f > 2)?;
        // SAFETY: who started the program made this descriptor for it and names it to nobody else
        let fd = unsafe { OwnedFd::from_raw_fd(fd) };
        fcntl_setfd(&fd, FdFlags::CLOEXEC).is_ok().then_some(Connector(fd))
    }

    /// An error: nobody listens there now.
    pub fn connection(&self) -> Result<OwnedFd> {
        send(&self.0, b"c", SendFlags::NOSIGNAL)?;
        if poll(&mut [PollFd::new(&self.0, PollFlags::IN)], Some(&LIMIT))? == 0 {
            return Err(ErrorKind::TimedOut.into());
        }
        let mut space = [MaybeUninit::uninit(); rustix::cmsg_space!(ScmRights(1))];
        let mut control = RecvAncillaryBuffer::new(&mut space);
        recvmsg(&self.0, &mut [IoSliceMut::new(&mut [0; 1])], &mut control, RecvFlags::CMSG_CLOEXEC)?;
        let connection = control.drain().find_map(|m| if let RecvAncillaryMessage::ScmRights(mut fds) = m { fds.next() } else { None });
        connection.ok_or_else(|| Error::from(ErrorKind::ConnectionRefused))
    }
}

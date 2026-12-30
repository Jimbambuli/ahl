//! How a sandbox gets its door to the program `appnet` (program/main.rs): who makes the sandbox an app's (sandbox/src/app.rs) binds a socket that the sandbox has
//! at /dev/socket/appnet and hands it to the program. Through it the app's zygotes, and nobody after them, bring their system call filter's listener
//! (broker/jni/appnet.h).

#![forbid(unsafe_code)]

use base::{About, Failed, Result};
use rustix::net::{
    bind, connect, listen, recv, sendmsg, socket_with, sockopt, AddressFamily, RecvFlags, SendAncillaryBuffer, SendAncillaryMessage, SendFlags, SocketAddrUnix,
    SocketFlags, SocketType,
};
use std::io::IoSlice;
use std::mem::MaybeUninit;
use std::os::fd::{AsFd, OwnedFd};
use std::path::Path;
use std::time::Duration;

/// An app has two zygotes, the one in ART and the native one; each has a network namespace of its own, so a filter of its own.
pub const ZYGOTES: u8 = 2;
/// The longest name of a sandbox, for the log.
pub const NAME: usize = 255;
/// The program's word that it serves.
pub const SERVED: u8 = b'k';

pub fn seqpacket() -> Result<OwnedFd> {
    socket_with(AddressFamily::UNIX, SocketType::SEQPACKET, SocketFlags::CLOEXEC, None).about("a socket")
}

/// A listening socket at PATH, where an earlier sandbox' may be left.
pub fn listener(path: &Path) -> Result<OwnedFd> {
    match std::fs::remove_file(path) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(Failed::new(format!("{}: {e}", path.display()))),
        _ => {}
    }
    let s = seqpacket()?;
    bind(&s, &SocketAddrUnix::new(path).about(path.display())?).about(path.display())?;
    listen(&s, 64).about(path.display())?;
    Ok(s)
}

/// The program that listens at PROGRAM serves the sandbox NAME at PATH from here on.
pub fn door(program: &Path, name: &str, path: &Path) -> Result<()> {
    let ours = listener(path)?;
    let c = seqpacket()?;
    sockopt::set_socket_timeout(&c, sockopt::Timeout::Recv, Some(Duration::from_secs(10))).about("a socket")?;
    connect(&c, &SocketAddrUnix::new(program).about(program.display())?).about(program.display())?;
    let fds = [ours.as_fd()];
    let mut space = [MaybeUninit::uninit(); rustix::cmsg_space!(ScmRights(1))];
    let mut with = SendAncillaryBuffer::new(&mut space);
    with.push(SendAncillaryMessage::ScmRights(&fds));
    let name = &name.as_bytes()[..name.len().min(NAME)];
    sendmsg(&c, &[IoSlice::new(name)], &mut with, SendFlags::NOSIGNAL).about(program.display())?;
    let mut answer = [0u8; 1];
    match recv(&c, &mut answer, RecvFlags::empty()) {
        Ok((1, _)) if answer[0] == SERVED => Ok(()),
        Ok(_) => Err(Failed::new("the program of the apps' network refused")),
        Err(e) => Err(Failed::new(format!("the program of the apps' network: {e}"))),
    }
}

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
/// The program's word that it serves, or that it has heard.
pub const SERVED: u8 = b'k';

// What else is said at the program's socket: a byte, then numbers of four or eight bytes, little endian.
/// The broker's connection, which stays (ahl.AppNet). On it: ALLOWED, ASKED (is answered), and from the program REFUSED.
pub const BROKER: u8 = b'b';
/// Who may reach the computer's own services, all of them: uids.
pub const ALLOWED: u8 = b'a';
/// Whether the program still turns.
pub const ASKED: u8 = b'?';
/// An app found a service of the computer it may not reach: its uid, the port. Each once.
pub const REFUSED: u8 = b'r';
/// The network's service (jni/resolv_device.c): a socket's cookie, and the uid that whoever made it named as the one it is for (TrafficStats.setThreadStatsUid).
pub const SOCKET_OF: u8 = b's';

/// Each app in a network namespace of its own, its sockets by this program; `AHL_OWN_NETWORK=0` leaves the apps in the computer's network (to compare).
pub fn wanted() -> bool {
    base::env("AHL_OWN_NETWORK").is_none_or(|v| v != "0")
}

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

/// Whose a door is.
pub struct Sandbox<'a> {
    pub uid: u32,
    /// the one that the system's packages share: a socket there may be for an app (a download's), whose uid the network's service names (SOCKET_OF)
    pub shared: bool,
    /// for the log
    pub name: &'a str,
}

/// The program that listens at PROGRAM serves SANDBOX at PATH from here on.
pub fn door(program: &Path, sandbox: &Sandbox, path: &Path) -> Result<()> {
    let ours = listener(path)?;
    let c = seqpacket()?;
    sockopt::set_socket_timeout(&c, sockopt::Timeout::Recv, Some(Duration::from_secs(10))).about("a socket")?;
    connect(&c, &SocketAddrUnix::new(program).about(program.display())?).about(program.display())?;
    let fds = [ours.as_fd()];
    let mut space = [MaybeUninit::uninit(); rustix::cmsg_space!(ScmRights(1))];
    let mut with = SendAncillaryBuffer::new(&mut space);
    with.push(SendAncillaryMessage::ScmRights(&fds));
    let mut said = sandbox.uid.to_le_bytes().to_vec();
    said.push(sandbox.shared.into());
    said.extend(sandbox.name.bytes().take(NAME));
    sendmsg(&c, &[IoSlice::new(&said)], &mut with, SendFlags::NOSIGNAL).about(program.display())?;
    let mut answer = [0u8; 1];
    match recv(&c, &mut answer, RecvFlags::empty()) {
        Ok((1, _)) if answer[0] == SERVED => Ok(()),
        Ok(_) => Err(Failed::new("the program of the apps' network refused")),
        Err(e) => Err(Failed::new(format!("the program of the apps' network: {e}"))),
    }
}

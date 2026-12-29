//! connect SOCKET: beside the sandbox of a helper, whose end of a socket pair is this one's standard input: a connection to SOCKET for each message,
//! or an answer without one. So a sandbox reaches a service of the desktop that was started anew, whose socket is another file then, and has no
//! path to it. Ends with the helper.

use base::{helper, message, About, Result};
use rustix::io::Errno;
use rustix::net::{connect, socket_with, AddressFamily, SocketAddrUnix, SocketFlags, SocketType};
use std::os::fd::{AsFd, OwnedFd};
use std::path::Path;

pub fn run(path: &Path) -> Result<()> {
    let helper = helper::socket()?;
    while let Some((_, fds)) = message::receive(&helper, &mut [0; 1]).about("the helper")? {
        drop(fds);
        let connection = connection(path);
        let fds: Vec<_> = connection.iter().map(|c| c.as_fd()).collect();
        if message::send(&helper, b"c", &fds).is_err() {
            break;
        }
    }
    Ok(())
}

fn connection(path: &Path) -> std::result::Result<OwnedFd, Errno> {
    let s = socket_with(AddressFamily::UNIX, SocketType::STREAM, SocketFlags::CLOEXEC | SocketFlags::NONBLOCK, None)?;
    connect(&s, &SocketAddrUnix::new(path)?)?;
    Ok(s)
}

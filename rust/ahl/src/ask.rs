//! ahl ask SOCKET COMMAND...: a command of the running broker (ahl.Commands): its arguments and AHL_START_* in one packet; the answers' text to
//! the standard output, the command's exit status; 68: no broker took it, 69: it ended meanwhile.
//! AHL_WAIT: the broker is just being started; its socket is waited for until the file AHL_FAILED says that it does not come (1), at most
//! AHL_WAIT seconds.

use base::wait::until_there;
use base::{env, message, About, Failed, Result};
use rustix::io::Errno;
use rustix::net::{connect, socket_with, AddressFamily, SocketAddrUnix, SocketFlags, SocketType};
use std::ffi::OsString;
use std::io::Write;
use std::os::fd::OwnedFd;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

const NO_BROKER: u8 = 68;
const ENDED: u8 = 69;
/// The most one packet has.
const PACKET: usize = 1 << 17;

pub fn run(args: &[OsString]) -> Result<()> {
    let [socket, command @ ..] = args else { return Err(Failed { status: 2, text: "usage: ahl ask SOCKET COMMAND...".into() }) };
    let mut packet = vec![];
    for name in ["AHL_START_SIZE", "AHL_START_DEBUG", "AHL_START_ACTIVATION"] {
        if let Some(value) = env(name) {
            packet.extend([name.as_bytes(), b"=", value.as_bytes(), b"\0"].concat());
        }
    }
    command.iter().for_each(|a| packet.extend([a.as_bytes(), b"\0"].concat()));
    if packet.len() > PACKET {
        return Err(Failed { status: 2, text: "ask: the command is too long".into() });
    }
    let broker = broker(Path::new(socket))?;
    let taken = message::send(&broker, &packet, &[]);
    taken.map_err(|e| Failed { status: NO_BROKER, text: format!("ask: {e}") })?;
    let mut answer = vec![0; PACKET];
    // o TEXT: its output; r STATUS: its end
    while let Ok(Some((n, _))) = message::receive(&broker, &mut answer) {
        match answer[..n].split_first() {
            Some((b'r', status)) => {
                let status = std::str::from_utf8(status).ok().and_then(|s| s.trim_end_matches('\0').parse::<i32>().ok()).unwrap_or(1);
                return if status == 0 { Ok(()) } else { Err(Failed { status: status as u8, text: String::new() }) };
            }
            Some((_, text)) => std::io::stdout().write_all(text).and_then(|_| std::io::stdout().flush()).about("the answer")?,
            None => {}
        }
    }
    Err(Failed { status: ENDED, text: String::new() })
}

fn broker(path: &Path) -> Result<OwnedFd> {
    let none = |e: Errno| Failed { status: NO_BROKER, text: format!("ask: {}: {e}", path.display()) };
    let address = SocketAddrUnix::new(path).map_err(none)?;
    let failed = env("AHL_FAILED").map(PathBuf::from);
    let limit = env("AHL_WAIT").and_then(|s| s.to_str()?.parse().ok()).map_or(Duration::ZERO, Duration::from_secs);
    let end = Instant::now() + limit;
    loop {
        let s = socket_with(AddressFamily::UNIX, SocketType::SEQPACKET, SocketFlags::CLOEXEC, None).map_err(none)?;
        let e = match connect(&s, &address) {
            Ok(()) => return Ok(s),
            Err(e) => e,
        };
        if Instant::now() >= end {
            return Err(none(e));
        }
        if failed.as_ref().is_some_and(|f| f.exists()) {
            return Err(Failed::new("")); // (ahl says why)
        }
        if e == Errno::NOENT && path.parent().is_some_and(Path::is_dir) {
            let paths: Vec<&Path> = std::iter::once(path).chain(failed.as_deref()).collect();
            until_there(&paths, None, end - Instant::now()).about("waiting for the broker")?;
        } else {
            std::thread::sleep(Duration::from_millis(5)); // (an earlier broker's socket, or one that does not listen yet)
        }
    }
}

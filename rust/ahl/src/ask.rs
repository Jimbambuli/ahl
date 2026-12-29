//! A command of the running broker (ahl.Commands): its arguments and what this start has beside them in one packet; the answers' text, then the
//! command's exit status.

use base::{message, About, Failed, Result};
use rustix::io::Errno;
use rustix::net::{connect, socket_with, AddressFamily, SocketAddrUnix, SocketFlags, SocketType};
use std::ffi::OsString;
use std::io::Write;
use std::os::fd::OwnedFd;
use std::os::unix::ffi::OsStrExt;
use std::path::Path;
use std::time::{Duration, Instant};

/// No broker took it: nothing was done (as `ahl sandbox am`, ahl.D).
pub const NO_BROKER: u8 = 68;
/// It ended meanwhile.
pub const ENDED: u8 = 69;
/// The most one packet has.
const PACKET: usize = 1 << 17;

/// What a start has beside its arguments.
#[derive(Default, Clone)]
pub struct With {
    pub size: Option<OsString>,
    pub debug: bool,
    /// the desktop launcher's activation token: the app's window may take the focus (xdg-activation-v1)
    pub activation: Option<OsString>,
}

impl With {
    pub fn variables(&self) -> Vec<(&'static str, OsString)> {
        let debug = self.debug.then(|| "debug".into());
        let all = [("AHL_START_SIZE", self.size.clone()), ("AHL_START_DEBUG", debug), ("AHL_START_ACTIVATION", self.activation.clone())];
        all.into_iter().filter_map(|(n, v)| Some((n, v?))).collect()
    }
}

/// ask SOCKET COMMAND...: the broker of a socket, whichever (tests).
pub fn run(args: &[OsString]) -> Result<()> {
    let [socket, command @ ..] = args else { return Err(Failed { status: 2, text: "usage: ahl ask SOCKET COMMAND...".into() }) };
    let with = With { activation: base::env("XDG_ACTIVATION_TOKEN"), ..With::default() };
    match ask(Path::new(socket), &with, command, &mut std::io::stdout())? {
        0 => Ok(()),
        status => Err(Failed { status, text: String::new() }),
    }
}

/// The command's exit status, or a Failed with one of the two above.
pub fn ask(socket: &Path, with: &With, command: &[OsString], out: &mut dyn Write) -> Result<u8> {
    let mut packet = vec![];
    for (name, value) in with.variables() {
        packet.extend([name.as_bytes(), b"=", value.as_bytes(), b"\0"].concat());
    }
    command.iter().for_each(|a| packet.extend([a.as_bytes(), b"\0"].concat()));
    if packet.len() > PACKET {
        return Err(Failed { status: 2, text: "ask: the command is too long".into() });
    }
    let broker = broker(socket)?;
    message::send(&broker, &packet, &[]).map_err(|e| Failed { status: NO_BROKER, text: format!("ask: {e}") })?;
    let mut answer = vec![0; PACKET];
    // o TEXT: its output; r STATUS: its end
    while let Ok(Some((n, _))) = message::receive(&broker, &mut answer) {
        match answer[..n].split_first() {
            Some((b'r', status)) => {
                let status = std::str::from_utf8(status).ok().and_then(|s| s.trim_end_matches('\0').parse::<i32>().ok());
                return Ok(status.unwrap_or(1) as u8);
            }
            Some((_, text)) => out.write_all(text).and_then(|_| out.flush()).about("the answer")?,
            None => {}
        }
    }
    Err(Failed { status: ENDED, text: String::new() })
}

/// The socket is there a moment before it listens.
fn broker(path: &Path) -> Result<OwnedFd> {
    let none = |e: Errno| Failed { status: NO_BROKER, text: format!("ask: {}: {e}", path.display()) };
    let address = SocketAddrUnix::new(path).map_err(none)?;
    let end = Instant::now() + Duration::from_millis(100);
    loop {
        let s = socket_with(AddressFamily::UNIX, SocketType::SEQPACKET, SocketFlags::CLOEXEC, None).map_err(none)?;
        match connect(&s, &address) {
            Ok(()) => return Ok(s),
            Err(Errno::CONNREFUSED) if Instant::now() < end => std::thread::sleep(Duration::from_millis(2)),
            Err(e) => return Err(none(e)),
        }
    }
}

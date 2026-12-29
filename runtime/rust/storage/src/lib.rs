//! The messages on the socket of the shared storage's program (storage), one datagram each: three numbers (what, a uid, a process), then
//! names, each with its NUL. The answer: an errno (0: done), then a text. The broker has them too (StorageProgram.java).

pub mod kernel;

use rustix::io::Errno;
use std::os::fd::OwnedFd;

const SESSION: u32 = 1;
const MOUNT: u32 = 2;
const PROCESS: u32 = 3;
const STATE: u32 = 4;
const RECEIVER: u32 = 5;
const HOLD: u32 = 6;
const BY_PROCESS: u32 = 0xffff_ffff;
const HEAD: usize = 12;

/// The longest message.
pub const MESSAGE_MAX: usize = 65536;
/// The longest answer.
pub const ANSWER_MAX: usize = 4100;

/// Whose a mount's calls are.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Owner {
    /// an app's: this Android uid's, all of them
    App(u32),
    /// the system's packages', which share a sandbox: the calling process' uid, if the broker has named it
    Processes,
}

/// A process the broker names.
#[derive(Debug)]
pub struct Named {
    pub pid: i32,
    pub uid: u32,
    /// has no path at the mounts of Owner::Processes: a file there which it was handed open it may open again, if MediaProvider lets its uid
    pub receiver: bool,
    /// its number in its own pid namespace, by which a number that is another process' meanwhile is refused
    pub inner: Option<u32>,
    pub pidfd: Option<OwnedFd>,
}

#[derive(Debug)]
pub enum Message {
    /// MediaProvider's session, a socket, for the volume of this user. Answered when it serves; the connection ends with the session, and the
    /// session with it
    Session { user: Vec<u8>, end: OwnedFd },
    /// /dev/fuse's descriptor of a new mount; OWN: the packages with directories of their own mounted within
    /// SANDBOX: the process whose sandbox it is; 0: the sender, which becomes its bwrap
    Mount { owner: Owner, device: OwnedFd, sandbox: i32, own: Vec<Vec<u8>> },
    /// its calls at the mounts of Owner::Processes are its uid's; an isolated one's are refused at every mount
    Process(Named),
    /// asks for a text: what there is
    State,
    /// The machine is about to sleep: every process of the apps' sandboxes stops until this connection ends, or for some seconds. Answered when
    /// none is in a call any more, or after 2 s (EBUSY; they stay stopped); the text: how many
    Hold,
}

fn number(b: &[u8], at: usize) -> u32 {
    b.get(at..at + 4).and_then(|x| x.try_into().ok()).map_or(0, u32::from_ne_bytes)
}

impl Message {
    /// None: not one of these messages at all. An error is for its sender.
    pub fn read(b: &[u8], fds: Vec<OwnedFd>) -> Option<Result<Message, Errno>> {
        (b.len() >= HEAD).then(|| Self::parse(b, fds))
    }

    fn parse(b: &[u8], mut fds: Vec<OwnedFd>) -> Result<Message, Errno> {
        let (what, uid, pid, names) = (number(b, 0), number(b, 4), number(b, 8) as i32, &b[HEAD..]);
        let names: Vec<Vec<u8>> = match names.split_last() {
            None => vec![],
            Some((0, all)) => all.split(|c| *c == 0).map(<[u8]>::to_vec).collect(),
            Some(_) => return Err(Errno::INVAL),
        };
        let fd = fds.pop();
        if !fds.is_empty() {
            return Err(Errno::INVAL);
        }
        match (what, fd, &names[..]) {
            (SESSION, Some(end), [user]) if !user.is_empty() && user.len() < 16 && user.iter().all(u8::is_ascii_digit) => {
                Ok(Message::Session { user: user.clone(), end })
            }
            (MOUNT, Some(device), _) if pid >= 0 => {
                let owner = if uid == BY_PROCESS { Owner::Processes } else { Owner::App(uid) };
                Ok(Message::Mount { owner, device, sandbox: pid, own: names })
            }
            (PROCESS | RECEIVER, pidfd, _) if pid > 0 => {
                let inner = match &names[..] {
                    [] => None,
                    [n] => Some(std::str::from_utf8(n).ok().and_then(|n| n.parse().ok()).ok_or(Errno::INVAL)?),
                    _ => return Err(Errno::INVAL),
                };
                Ok(Message::Process(Named { pid, uid, receiver: what == RECEIVER, inner, pidfd }))
            }
            (STATE, None, _) => Ok(Message::State),
            (HOLD, None, []) => Ok(Message::Hold),
            _ => Err(Errno::INVAL),
        }
    }

    /// The bytes of a Message::Mount; its descriptor goes beside them.
    pub fn mount(owner: Owner, sandbox: i32, own: &[&[u8]]) -> Vec<u8> {
        let uid = match owner {
            Owner::App(uid) => uid,
            Owner::Processes => BY_PROCESS,
        };
        let mut b: Vec<u8> = [MOUNT, uid, sandbox as u32].iter().flat_map(|n| n.to_ne_bytes()).collect();
        for name in own {
            b.extend_from_slice(name);
            b.push(0);
        }
        b
    }
}

/// An answer's bytes.
pub fn answer(result: Result<&str, (Errno, &str)>) -> Vec<u8> {
    let (e, text) = match result {
        Ok(text) => (0, text),
        Err((e, text)) => (e.raw_os_error(), text),
    };
    let mut b = e.to_ne_bytes().to_vec();
    b.extend_from_slice(&text.as_bytes()[..text.len().min(ANSWER_MAX - 4)]);
    b
}

/// What an answer says.
pub fn answered(b: &[u8]) -> Result<(), Errno> {
    match number(b, 0) as i32 {
        0 if b.len() >= 4 => Ok(()),
        e @ 1..=4095 => Err(Errno::from_raw_os_error(e)),
        _ => Err(Errno::PROTO),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fd() -> OwnedFd {
        std::fs::File::open("/dev/null").unwrap().into()
    }
    fn bytes(what: u32, uid: u32, pid: i32, names: &[u8]) -> Vec<u8> {
        [&what.to_ne_bytes()[..], &uid.to_ne_bytes(), &pid.to_ne_bytes(), names].concat()
    }
    fn refused(b: &[u8], fds: Vec<OwnedFd>) -> bool {
        matches!(Message::read(b, fds), Some(Err(Errno::INVAL)))
    }

    #[test]
    fn what_a_mount_sends_is_read() {
        let b = Message::mount(Owner::App(10101), 7, &[b"a.b", b"c"]);
        let Some(Ok(Message::Mount { owner, sandbox: 7, own, .. })) = Message::read(&b, vec![fd()]) else { panic!() };
        assert_eq!((owner, own), (Owner::App(10101), vec![b"a.b".to_vec(), b"c".to_vec()]));
        let b = Message::mount(Owner::Processes, 0, &[]);
        let Some(Ok(Message::Mount { owner: Owner::Processes, own, .. })) = Message::read(&b, vec![fd()]) else { panic!() };
        assert!(own.is_empty());
    }

    #[test]
    fn nonsense_is_refused() {
        assert!(Message::read(b"short", vec![]).is_none() && Message::read(b"", vec![fd()]).is_none());
        for what in [0, 1, 2, 7, u32::MAX] {
            assert!(refused(&bytes(what, 0, 0, b""), vec![]), "{what}");
        }
        for user in [&b""[..], b"\0", b"0", b"../x\0", b"0\x000\0", b"1234567890123456\0"] {
            assert!(refused(&bytes(SESSION, 0, 0, user), vec![fd()]), "{user:?}");
        }
        assert!(refused(&bytes(MOUNT, 1, 0, b"no end"), vec![fd()]) && refused(&bytes(MOUNT, 1, 0, b""), vec![fd(), fd()]));
        for (pid, inner) in [(0, &b""[..]), (-1, b""), (5, b"x\0"), (5, b"1\x002\0")] {
            assert!(refused(&bytes(PROCESS, 1000, pid, inner), vec![]), "{pid} {inner:?}");
        }
        assert!(refused(&bytes(HOLD, 0, 0, b""), vec![fd()]));
    }

    #[test]
    fn processes() {
        let Some(Ok(Message::Process(p))) = Message::read(&bytes(RECEIVER, 10105, 77, b"3\0"), vec![]) else { panic!() };
        assert!(p.receiver && (p.pid, p.uid, p.inner) == (77, 10105, Some(3)) && p.pidfd.is_none());
    }

    #[test]
    fn answers() {
        assert_eq!(answered(&answer(Ok("ready"))), Ok(()));
        assert_eq!(answered(&answer(Err((Errno::MFILE, "")))), Err(Errno::MFILE));
        assert!(answered(b"").is_err() && answered(&(-5i32).to_ne_bytes()).is_err());
        assert_eq!(answer(Ok(&"x".repeat(9999))).len(), ANSWER_MAX);
    }
}

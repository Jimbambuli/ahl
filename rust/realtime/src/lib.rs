//! ahl_realtime: asks the desktop for real time for a thread of a sandboxed helper (ahl sandbox helper). The helper, at the other end of the standard
//! input, has no bus and a process namespace of its own; this has the bus and sees both numbers. A message is a thread's number (i32) as the helper
//! knows it, the answer "granted" or why not (pw::realtime). Only a thread of the process that asks gets it: the kernel says which that is. Ends with the helper.
#![forbid(unsafe_code)]

use base::bus::{body, Bus, Call, CallError, Which};
use base::{helper, About, Result};
use rustix::net::{recvmsg, send, sockopt, RecvAncillaryBuffer, RecvAncillaryMessage, RecvFlags, SendFlags};
use rustix::process::Pid;
use std::io::IoSliceMut;
use std::mem::MaybeUninit;
use std::time::Duration;

const PORTAL: &str = "org.freedesktop.portal.Desktop";
const PATH: &str = "/org/freedesktop/portal/desktop";
const REALTIME: &str = "org.freedesktop.portal.Realtime";
const LIMIT: Duration = Duration::from_secs(5);
/// What a program of the desktop's asks for (PipeWire's module-rt has more, which rtkit cuts).
const PRIORITY: i32 = 20;

pub fn main() -> std::process::ExitCode {
    base::ended("ahl_realtime", run())
}

fn run() -> Result<()> {
    let socket = helper::socket()?;
    sockopt::set_socket_passcred(&socket, true).about("the socket")?;
    loop {
        let mut b = [0; 4];
        let mut space = [MaybeUninit::uninit(); rustix::cmsg_space!(ScmCredentials(1))];
        let mut control = RecvAncillaryBuffer::new(&mut space);
        let got = match recvmsg(&socket, &mut [IoSliceMut::new(&mut b)], &mut control, RecvFlags::empty()) {
            Err(rustix::io::Errno::INTR) => continue,
            r => r.about("the socket")?,
        };
        if got.bytes == 0 {
            return Ok(());
        }
        let from = control.drain().find_map(|m| if let RecvAncillaryMessage::ScmCredentials(c) = m { Some(c.pid) } else { None });
        let answer = match from.filter(|_| got.bytes == b.len()).and_then(|p| Some((p, thread_of(p, i32::from_ne_bytes(b))?))) {
            None => "no thread of the helper's".into(),
            Some((process, thread)) => match ask(process, thread) {
                Ok(()) => "granted".into(),
                Err(e) => e.to_string(),
            },
        };
        let end = answer.char_indices().map(|(at, c)| at + c.len_utf8()).take_while(|e| *e <= 150).last().unwrap_or(0);
        if send(&socket, &answer.as_bytes()[..end], SendFlags::NOSIGNAL).is_err() {
            return Ok(());
        }
    }
}

/// The number here of PROCESS's thread that has the number INNER in its own namespace.
fn thread_of(process: Pid, inner: i32) -> Option<i32> {
    let tasks = std::fs::read_dir(format!("/proc/{}/task", process.as_raw_nonzero())).ok()?;
    tasks.flatten().find_map(|t| {
        let (here, there) = numbers(&std::fs::read_to_string(t.path().join("status")).ok()?)?;
        (there == inner).then_some(here)
    })
}

/// A thread's number here and in its innermost namespace, of its /proc status.
fn numbers(status: &str) -> Option<(i32, i32)> {
    let line = status.lines().find_map(|l| l.strip_prefix("NSpid:"))?;
    let all: Vec<i32> = line.split_whitespace().map(str::parse).collect::<std::result::Result<_, _>>().ok()?;
    Some((*all.first()?, *all.last()?))
}

fn ask(process: Pid, thread: i32) -> std::result::Result<(), CallError> {
    // (a connection for the question alone: there is one in a world's life, or a few)
    let mut bus: Bus<()> = Bus::open(Which::Session, LIMIT).map_err(|e| CallError::Refused { name: "no bus".into(), text: e.text })?;
    let portal = |interface, method| Call::new(PORTAL, PATH, interface, method).within(LIMIT);
    let most = bus.ask(portal("org.freedesktop.DBus.Properties", "Get"), &(REALTIME, "MaxRealtimePriority"))?;
    let most: base::bus::zvariant::OwnedValue = body(&most)?;
    let priority = i32::try_from(&*most).unwrap_or(1).clamp(1, PRIORITY) as u32;
    let process = process.as_raw_nonzero().get() as u64;
    bus.ask(portal(REALTIME, "MakeThreadRealtimeWithPID"), &(process, thread as u64, priority)).map(|_| ())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn whose_threads() {
        assert_eq!(numbers("Name:\tx\nNSpid:\t120\t7\t3\nx"), Some((120, 3)));
        assert_eq!(numbers("NSpid:\t120\n"), Some((120, 120)));
        assert_eq!((numbers("Name:\tNSpid"), numbers("NSpid:\t1 x"), numbers("NSpid:")), (None, None, None));
        let (me, t) = (rustix::process::getpid(), rustix::thread::gettid().as_raw_nonzero().get());
        assert_eq!(thread_of(me, t), Some(t));
        assert_eq!(thread_of(me, 1), None);
    }
}

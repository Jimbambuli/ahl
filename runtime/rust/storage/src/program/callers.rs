//! Whose a call is. The mount says it: one app's, or the system's packages', whose processes the broker names. What a process may not do at a
//! mount that is not its own is refused here; everything else MediaProvider decides.

use crate::fuse::{Caller, Op};
use crate::mount::{Mount, Sandbox};
use crate::proc;
use rustix::io::Errno;
use std::collections::HashMap;
use std::os::fd::OwnedFd;
use storage::{Named, Owner};

const PROCESSES_MAX: usize = 4096;

struct Known {
    uid: u32,
    receiver: bool,
    pidfd: OwnedFd,
}

/// The processes the broker has named, by their numbers.
#[derive(Default)]
pub struct Processes(HashMap<i32, Known>);

#[derive(PartialEq, Eq, Debug)]
pub enum Who {
    /// the mount's own caller
    Own(Caller),
    /// a process that has no path here, by its own right: only a file handed to it
    Other(Caller),
    Nobody,
}

/// AOSP's Process.FIRST_APP_ZYGOTE_ISOLATED_UID: such a process has no shared storage.
fn is_isolated(uid: u32) -> bool {
    uid % 100_000 >= 90_000
}

impl Processes {
    pub fn len(&self) -> usize {
        self.0.len()
    }

    /// Its pidfd is the one to wait for, then to call ended().
    pub fn add(&mut self, p: Named) -> Result<&OwnedFd, Errno> {
        let pidfd = p.pidfd.map_or_else(|| proc::pidfd(p.pid), Ok)?;
        // the number may be another process' by now: the pidfd holds the one that has it, whose own number tells
        if let Some(inner) = p.inner {
            let t = proc::thread(p.pid as u32).ok_or(Errno::SRCH)?;
            if t.process != p.pid || t.inner != inner || proc::gone(&pidfd) {
                return Err(Errno::SRCH);
            }
        }
        if self.0.len() >= PROCESSES_MAX && !self.0.contains_key(&p.pid) {
            return Err(Errno::MFILE);
        }
        Ok(&self.0.entry(p.pid).insert_entry(Known { uid: p.uid, receiver: p.receiver, pidfd }).into_mut().pidfd)
    }

    /// The process of a number has ended, unless another is named by it meanwhile.
    pub fn ended(&mut self, pid: i32) {
        if self.0.get(&pid).is_some_and(|k| proc::gone(&k.pidfd)) {
            self.0.remove(&pid);
        }
    }

    /// (asked anew each time: the number may be a later process')
    fn known(&self, pid: i32) -> Option<&Known> {
        self.0.get(&pid).filter(|k| !proc::gone(&k.pidfd))
    }

    /// Whose the call OP of a thread is, which waits in this very call, so its number is its own.
    pub fn who(&self, mount: &Mount, op: Op, thread: u32) -> Who {
        let Owner::App(uid) = mount.owner else { return self.by_process(thread) };
        let of = |uid: u32| Caller { uid, thread: 0 };
        if self.0.values().any(|k| is_isolated(k.uid)) && proc::thread(thread).is_some_and(|t| self.of_isolated(t.process)) {
            return Who::Nobody;
        }
        // any process may have been handed a file open here: what it does without that open file (opens it again, sets its times) it does by its own
        // right, never the app's
        match &mount.sandbox {
            Some(s) if matches!(op, Op::Open | Op::SetAttr) => match self.inside(s, uid, thread) {
                Ok(()) => Who::Own(of(uid)),
                Err(Some(other)) => Who::Other(of(other)),
                Err(None) => Who::Nobody,
            },
            // (its threads have no numbers here: such a mount's files are not handed on, see the ioctl LOWER_FILE)
            _ => Who::Own(of(uid)),
        }
    }

    fn by_process(&self, thread: u32) -> Who {
        let Some(t) = proc::thread(thread) else { return Who::Nobody };
        match self.known(t.process) {
            Some(k) if !is_isolated(k.uid) => {
                let caller = Caller { uid: k.uid, thread: t.inner };
                if k.receiver {
                    Who::Other(caller)
                } else {
                    Who::Own(caller)
                }
            }
            _ => Who::Nobody,
        }
    }

    /// Whether a thread is of the sandbox the mount was made for, below its bwrap; else whose it is, if that is known.
    fn inside(&self, sandbox: &Sandbox, owner: u32, thread: u32) -> Result<(), Option<u32>> {
        let t = proc::thread(thread).ok_or(None)?;
        if let Some(k) = self.known(t.process) {
            return if k.uid == owner { Ok(()) } else { Err(Some(k.uid).filter(|u| *u != 0)) };
        }
        if !sandbox.lives() {
            return Err(None);
        }
        let mut p = t.process;
        for _ in 0..64 {
            if p == sandbox.pid {
                return Ok(());
            }
            p = proc::thread(p as u32).ok_or(None)?.parent;
            if p <= 1 {
                break;
            }
        }
        Err(None)
    }

    /// Whether a process is an isolated one or comes from one: what it forked has no entry of its own. An orphan (init's child, but not its first, the
    /// zygote) counts as one where its sandbox has any.
    fn of_isolated(&self, process: i32) -> bool {
        match self.origin(process, true) {
            Origin::Known(uid) => is_isolated(uid),
            Origin::Init { init, first } if first != 2 => {
                let isolated = self.0.iter().filter(|(_, k)| is_isolated(k.uid) && !proc::gone(&k.pidfd));
                isolated.into_iter().any(|(p, _)| matches!(self.origin(*p, false), Origin::Init { init: i, .. } if i == init))
            }
            _ => false,
        }
    }

    /// Where a process comes from: the next one above that the broker has named, if KNOWN is asked for, or the init of its sandbox (bwrap's, number 1
    /// in it).
    fn origin(&self, process: i32, known: bool) -> Origin {
        let (mut p, mut first) = (process, 0);
        for _ in 0..256 {
            if p <= 1 {
                break;
            }
            if let Some(k) = self.known(p).filter(|_| known) {
                return Origin::Known(k.uid);
            }
            let Some(t) = proc::thread(p as u32) else { break };
            if t.inner == 1 {
                return Origin::Init { init: p, first };
            }
            (first, p) = (t.inner, t.parent);
        }
        Origin::Elsewhere
    }
}

enum Origin {
    Known(u32),
    /// FIRST: the number there of the process below it that this one comes from
    Init {
        init: i32,
        first: u32,
    },
    Elsewhere,
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::process::{Child, Command};

    fn mount(owner: Owner, sandbox: Option<i32>) -> Mount {
        let sandbox = sandbox.map(|pid| Sandbox { pid, pidfd: proc::pidfd(pid).unwrap() });
        Mount::new(std::fs::File::open("/dev/null").unwrap().into(), owner, sandbox, vec![])
    }
    fn named(pid: i32, uid: u32, receiver: bool) -> Named {
        Named { pid, uid, receiver, inner: None, pidfd: None }
    }
    fn sleeper() -> (Child, i32) {
        let c = Command::new("sleep").arg("60").spawn().unwrap();
        let pid = c.id() as i32;
        (c, pid)
    }
    const APP: Owner = Owner::App(10101);
    fn uid(w: &Who) -> Option<u32> {
        match w {
            Who::Own(c) => Some(c.uid),
            _ => None,
        }
    }

    #[test]
    fn a_process_of_the_systems_packages() {
        let (mut child, pid) = sleeper();
        let (mut all, m) = (Processes::default(), mount(Owner::Processes, None));
        assert_eq!(all.who(&m, Op::Lookup, pid as u32), Who::Nobody);
        assert_eq!(all.who(&m, Op::Lookup, 0), Who::Nobody);
        all.add(named(pid, 1000, false)).unwrap();
        assert_eq!(uid(&all.who(&m, Op::Lookup, pid as u32)), Some(1000));
        all.add(named(pid, 10105, true)).unwrap();
        assert!(matches!(all.who(&m, Op::Open, pid as u32), Who::Other(c) if c.uid == 10105));
        all.add(named(pid, 99_001, true)).unwrap();
        assert_eq!(all.who(&m, Op::Open, pid as u32), Who::Nobody);
        assert!(all.add(Named { inner: Some(1), ..named(pid, 1, false) }).is_err() && all.add(named(i32::MAX, 1, false)).is_err());
        all.ended(pid);
        assert_eq!(all.len(), 1);
        child.kill().unwrap();
        child.wait().unwrap();
        // before the program has heard of its end too
        assert_eq!(all.who(&m, Op::Open, pid as u32), Who::Nobody);
        all.ended(pid);
        assert_eq!(all.len(), 0);
    }

    #[test]
    fn an_apps_mount() {
        let (mut child, pid) = sleeper();
        let me = std::process::id() as i32;
        let mut all = Processes::default();
        let (inside, elsewhere) = (mount(APP, Some(me)), mount(APP, Some(pid)));
        assert_eq!(uid(&all.who(&inside, Op::Open, pid as u32)), Some(10101));
        // one that is not of that sandbox: with an open file, but never by the app's right
        assert_eq!(uid(&all.who(&elsewhere, Op::Lookup, me as u32)), Some(10101));
        assert_eq!(all.who(&elsewhere, Op::Open, me as u32), Who::Nobody);
        assert_eq!(all.who(&elsewhere, Op::SetAttr, 0), Who::Nobody);
        all.add(named(me, 10105, true)).unwrap();
        assert!(matches!(all.who(&elsewhere, Op::Open, me as u32), Who::Other(c) if c.uid == 10105));
        // what comes from an isolated process has no storage, whatever it calls
        all.add(named(me, 99_001, true)).unwrap();
        for op in [Op::Lookup, Op::Open, Op::GetAttr] {
            assert_eq!(all.who(&inside, op, pid as u32), Who::Nobody);
        }
        child.kill().unwrap();
        child.wait().unwrap();
    }
}

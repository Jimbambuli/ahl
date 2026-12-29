//! The apps stopped for the machine's sleep. The kernel cannot freeze a process that waits in a FUSE call, and freezes this program in no particular
//! order: with one app calling, the machine does not go to sleep. So the broker has the apps stopped first.

use crate::proc;
use rustix::process::{pidfd_send_signal, Signal};
use std::collections::HashMap;
use std::os::fd::OwnedFd;
use std::time::{Duration, Instant};

/// Awake: before ActivityManager's 10 s for a broadcast.
const LONGEST: Duration = Duration::from_millis(9000);
/// Of the 5 s logind waits.
const READY: Duration = Duration::from_millis(2000);

pub struct Hold {
    /// the connection it lasts as long as
    pub client: u64,
    since: Instant,
    next: Instant,
    /// how many looks one after the other found nothing left to stop
    quiet: u32,
    told: bool,
    stopped: HashMap<i32, OwnedFd>,
}

/// What a round comes to.
pub enum Round {
    Nothing,
    /// for the client, once: the apps rest, or not all of them in time
    Tell {
        rest: bool,
        text: String,
    },
    TimeIsUp,
}

impl Hold {
    pub fn new(client: u64) -> Hold {
        let now = Instant::now();
        Hold { client, since: now, next: now, quiet: 0, told: false, stopped: HashMap::new() }
    }

    pub fn next(&self) -> Instant {
        self.next
    }

    /// ROOTS: the bwraps of the apps' sandboxes; CALLS: how many calls at the mounts wait.
    pub fn round(&mut self, roots: &[i32], calls: usize) -> Round {
        let past = self.since.elapsed();
        if past > LONGEST {
            return Round::TimeIsUp;
        }
        // (twice: a process may have been forked behind the first look)
        self.quiet = if self.stop(roots) { self.quiet + 1 } else { 0 };
        let rest = self.quiet >= 2 && calls == 0;
        let tell = !self.told && (rest || past >= READY);
        self.told |= tell;
        self.next = Instant::now() + Duration::from_millis(if self.told { 250 } else { 5 });
        if tell {
            Round::Tell { rest, text: format!("{} processes stopped, {calls} calls left, {} ms", self.stopped.len(), self.since.elapsed().as_millis()) }
        } else {
            Round::Nothing
        }
    }

    /// Stops what runs below the sandboxes' bwraps, which themselves go on: they end with the broker. What was stopped before (a debugger's) is not ours
    /// to continue. Whether nothing was left to stop, and no thread is on its way.
    fn stop(&mut self, roots: &[i32]) -> bool {
        let Ok(list) = std::fs::read_dir("/proc") else { return false };
        let pids = list.filter_map(|e| e.ok()?.file_name().to_str()?.parse::<i32>().ok());
        let all: HashMap<i32, (u8, i32)> = pids.filter_map(|p| Some((p, proc::stat(&format!("/proc/{p}/stat"))?))).collect();
        let mut rest = true;
        for (pid, (state, parent)) in all.iter().filter(|(_, (_, parent))| is_below(&all, *parent, roots)) {
            if rests(*state) {
                rest &= threads_rest(*pid);
                continue;
            }
            rest = false;
            if self.stopped.get(pid).is_some_and(|p| !proc::gone(p)) {
                continue; // on its way, or continued by its own kind: not again
            }
            let Ok(pidfd) = proc::pidfd(*pid) else { continue };
            // the number may be another process' by now
            if proc::stat(&format!("/proc/{pid}/stat")).is_some_and(|(_, p)| p == *parent) && pidfd_send_signal(&pidfd, Signal::STOP).is_ok() {
                self.stopped.insert(*pid, pidfd);
            }
        }
        rest
    }

    /// The apps go on; what there is to say of it.
    pub fn end(self, why: &str) -> String {
        for p in self.stopped.values() {
            let _ = pidfd_send_signal(p, Signal::CONT);
        }
        format!("{} processes of apps go on after {} ms: {why}", self.stopped.len(), self.since.elapsed().as_millis())
    }
}

fn is_below(all: &HashMap<i32, (u8, i32)>, parent: i32, roots: &[i32]) -> bool {
    let mut p = parent;
    for _ in 0..64 {
        if roots.contains(&p) {
            return true;
        }
        match all.get(&p) {
            Some((_, up)) => p = *up,
            None => return false,
        }
    }
    false
}

fn rests(state: u8) -> bool {
    b"TtZX".contains(&state)
}

fn threads_rest(pid: i32) -> bool {
    let Ok(list) = std::fs::read_dir(format!("/proc/{pid}/task")) else { return true };
    let mut threads = list.filter_map(|e| e.ok()?.file_name().into_string().ok());
    threads.all(|t| proc::stat(&format!("/proc/{pid}/task/{t}/stat")).is_none_or(|(state, _)| rests(state)))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_is_below() {
        let all = HashMap::from([(1, (b'S', 0)), (5, (b'S', 1)), (6, (b'S', 5)), (7, (b'S', 6)), (8, (b'S', 1)), (9, (b'S', 10)), (10, (b'S', 9))]);
        let below: Vec<i32> = (1..=10).filter(|p| all.get(p).is_some_and(|(_, up)| is_below(&all, *up, &[5]))).collect();
        assert_eq!(below, [6, 7]);
    }

    #[test]
    fn a_process_stops_and_goes_on() {
        let mut child = std::process::Command::new("sleep").arg("60").spawn().unwrap();
        let pid = child.id() as i32;
        let until = |stopped: bool| {
            (0..400).any(|_| {
                proc::is_stopped(pid) == stopped || {
                    std::thread::sleep(Duration::from_millis(5));
                    false
                }
            })
        };
        // (the root is this process: what other tests start meanwhile stops for a moment too)
        let mut hold = Hold::new(1);
        let told = (0..400).find_map(|_| match hold.round(&[std::process::id() as i32], 0) {
            Round::Tell { rest, .. } => Some(rest),
            _ => {
                std::thread::sleep(Duration::from_millis(5));
                None
            }
        });
        assert!(told.is_some() && until(true));
        assert!(hold.end("test").contains("processes of apps go on"));
        assert!(until(false));
        child.kill().unwrap();
        child.wait().unwrap();
    }
}

//! ahl broker: beside the world as long as it runs, in a session of its own. It holds broker.lock and brings the next world where one ends for a restart
//! (sys.powerctl "reboot,ahl-REASON"). broker-next: of an update, once the world of the version before has ended.

use crate::ask::{self, With};
use crate::parts;
use crate::start::{await_serving, World};
use base::dir::held;
use base::{wait, About, Failed, Result};
use host::data::Lock;
use host::message::Message;
use host::world::Outside;
use host::{data, root, Install, Kind, STARTER};
use rustix::fs::FlockOperation;
use rustix::process::Signal;
use std::fs::File;
use std::os::fd::AsFd;
use std::process::{Child, Stdio};
use std::time::{Duration, Instant};

/// In outside/ while a backup or a restore works between two worlds, which takes as long as it takes.
pub const BACKUP: &str = "backup-works";

pub fn run(next: bool) -> Result<()> {
    host::kernel::keep_inherited();
    let _ = rustix::process::setsid(); // (it is one already where it was not started by a command)
    let ahl = crate::find()?;
    crate::commands::prepare(&ahl)?;
    crate::commands::entered(&ahl)?; // (the new one after an update)
    let outside = &ahl.at.outside;
    let earlier = ahl.earlier_runs();
    let mut lock = match next {
        false => free_lock(&ahl)?.ok_or_else(|| Failed::new(""))?,
        true => match next_lock(&ahl)? {
            Some(l) => l,
            None => return Ok(()),
        },
    };
    lock.mine()?;
    // (ahl stop looks for the processes that have it at this number)
    lock.world = data::at_number(lock.world, data::WORLD)?;
    let _ = std::fs::remove_file(outside.join(BACKUP));
    let term = base::signals::arrive(&[Signal::TERM])?;
    if next {
        // stopped meanwhile, or another version is newer; an earlier AHL's world, which the user ended, has removed its own run/update
        let ended = ahl.asked("quit").is_some() || earlier && ahl.data()?.kind("run/update")?.is_none();
        if ended || std::fs::read(outside.join("update")).ok() != Some(ahl.build()) {
            return Ok(());
        }
        new_logs(&ahl)?;
    } else {
        drop(ahl.asked("uninstall"));
        drop(ahl.asked("quit"));
    }
    drop(ahl.asked("restart"));

    let outside = Outside::new(&ahl, lock, term, next);
    let beside = [("update", "update.log"), ("check", "")].map(|(part, log)| beside(&ahl, part, log));
    let last = worlds(&outside);
    for mut child in beside.into_iter().flatten() {
        let _ = rustix::process::kill_process(rustix::process::Pid::from_child(&child), Signal::TERM);
        let _ = child.wait();
    }
    removal(&ahl, outside.lock)?;
    // (without the lock: the next app may start the services while it is shown)
    if let Some(message) = last {
        message.show(&ahl);
    }
    Ok(())
}

/// The lock of a world, where none runs; none: one does.
pub fn free_lock(ahl: &Install) -> Result<Option<Lock>> {
    // (a command that looks whether one runs has the lock for a moment)
    let until = Instant::now() + Duration::from_millis(300);
    loop {
        match ahl.lock_broker(FlockOperation::NonBlockingLockExclusive)? {
            None if Instant::now() < until => std::thread::sleep(Duration::from_millis(5)),
            lock => return Ok(lock),
        }
    }
}

/// One waits for the end of the world before; the others go.
fn next_lock(ahl: &Install) -> Result<Option<Lock>> {
    let Some(_only) = data::lock(&ahl.at.outside.join("next.lock"), FlockOperation::NonBlockingLockExclusive)? else { return Ok(None) };
    ahl.lock_broker(FlockOperation::LockExclusive)
}

/// The parts beside the world, whose sandbox does not see the machine or AHL's file.
fn beside(ahl: &Install, part: &str, log: &str) -> Option<Child> {
    let mut c = ahl.itself_as(part);
    c.arg("serve").stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null());
    if let Some(log) = Some(log).filter(|l| !l.is_empty()).and_then(|l| File::create(ahl.at.said.join(l)).ok()) {
        if let Ok(both) = log.try_clone() {
            c.stdout(both).stderr(log);
        }
    }
    c.spawn().ok()
}

/// This process' own output goes on in the new log.
fn new_logs(ahl: &Install) -> Result<()> {
    data::new_log(&ahl.at)?;
    let log = File::options().append(true).open(ahl.at.said.join("broker.log")).about("broker.log")?;
    rustix::stdio::dup2_stderr(&log).about("broker.log")
}

/// One after the other; what there is to say after the last.
fn worlds(o: &Outside) -> Option<Message> {
    let ahl = o.ahl;
    let mut begun = Instant::now();
    let mut pause = Duration::ZERO;
    let mut ends = vec![];
    world(o);
    while !o.ended() {
        let reason = ahl.asked("restart")?;
        let reason = reason.trim_end();
        let by_itself = reason == "watchdog" || reason == "crash";
        let mut tell = by_itself;
        if reason == "zygote" {
            // SurfaceFlinger ended (ahl.Hals): without a window, as a device comes back; again and again: ever later, as Hals
            if begun.elapsed() >= Duration::from_secs(240) {
                pause = Duration::ZERO;
            }
            tell = pause.is_zero(); // once for ends in a row
            let _ = wait::any(&[o.term.as_fd()], Some(Instant::now() + pause));
            pause = (pause * 2).clamp(Duration::from_secs(5), Duration::from_secs(60));
            if o.ended() {
                return None;
            }
        }
        if by_itself && !again(&mut ends, Instant::now()) {
            eprintln!(
                "ahl: the Android services crashed or stopped answering {ENDS} times within {} minutes: they start with the next app",
                WITHIN.as_secs() / 60
            );
            return Some(Message::off());
        }
        if let Err(e) = new_logs(ahl) {
            eprintln!("ahl: {}", e.text);
        }
        if tell {
            let ahl = ahl.clone();
            std::thread::spawn(move || Message::again().show(&ahl));
        }
        begun = Instant::now();
        if reason == "clear-cache" {
            if let Err(e) = data::clear_caches(&ahl.at) {
                eprintln!("ahl: {}", e.text);
            }
        }
        if reason == "backup" {
            backup(o);
        }
        if reason != "zygote" && !by_itself {
            // asked for in AHL Settings, which is shown again
            let ahl = ahl.clone();
            std::thread::spawn(move || show_starter(&ahl));
        }
        world(o);
    }
    None
}

const ENDS: usize = 3;
const WITHIN: Duration = Duration::from_secs(15 * 60);

/// Whether another world follows one that hung or crashed NOW: not after the third in a short time.
fn again(ends: &mut Vec<Instant>, now: Instant) -> bool {
    ends.retain(|t| now.duration_since(*t) < WITHIN);
    ends.push(now);
    ends.len() < ENDS
}

fn world(o: &Outside) {
    let ahl = o.ahl;
    if ahl.kind == Kind::Package {
        base::settled::settled(&ahl.tree, Some(&o.term));
    }
    let outside = &ahl.at.outside;
    let written = std::fs::write(outside.join("version"), ahl.build()).about("version");
    let _ = std::fs::remove_file(outside.join("update"));
    if let Err(e) = written.and_then(|_| o.run()) {
        eprintln!("ahl: {}", e.text);
    }
}

/// What AHL Settings asked for between two worlds.
fn backup(o: &Outside) {
    let busy = o.ahl.at.outside.join(BACKUP);
    if let Err(e) = std::fs::write(&busy, "").about(busy.display()).and_then(|()| parts::asked(o.ahl, o.term.as_fd())) {
        eprintln!("ahl: {}", e.text);
    }
    let _ = std::fs::remove_file(busy);
}

fn show_starter(ahl: &Install) {
    // (the lock is this process' own: until the world before has gone its sockets are not there)
    if await_serving(ahl) != World::Serves {
        return;
    }
    let watched = wait::until_there(&[&ahl.at.run.join("sock/ahl.sock")], None, Duration::from_secs(180));
    if let Some(socket) = watched.ok().and_then(|_| ahl.socket("ahl.sock")) {
        let _ = ask::ask(&held(&socket), &With::default(), &["start".into(), STARTER.into()], &mut std::io::sink());
    }
}

/// AHL Settings' «Remove AHL» (ahl.AppConfig: quit), once the world has ended.
fn removal(ahl: &Install, lock: Lock) -> Result<()> {
    let Some(how) = ahl.asked("uninstall") else { return Ok(()) };
    let purge = match how.trim_end() {
        "keep" => false,
        "purge" => true,
        _ => return Ok(()),
    };
    let file = root::uninstall(ahl, purge, parts::replaced(ahl))?;
    drop(lock);
    if let Some(file) = file {
        Message::removed(&file).show(ahl);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ends_in_a_row_are_the_last() {
        let (start, mut ends) = (Instant::now(), vec![]);
        let mut at = |minutes: u64| again(&mut ends, start + Duration::from_secs(minutes * 60));
        assert!(at(0) && at(10)); // two within 15 minutes
        assert!(at(20)); // the first is long ago
        assert!(!at(22)); // three
    }
}

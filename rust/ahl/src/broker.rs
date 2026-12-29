//! ahl broker: beside the world as long as it runs, in a session of its own. It holds broker.lock and brings the next world where one ends for a restart
//! (sys.powerctl "reboot,ahl-REASON"). broker-next: of an update, once the world of the version before has ended.

use crate::ask::{self, With};
use crate::parts;
use crate::start::{await_serving, World};
use base::{wait, About, Failed, Result};
use host::window::Answer;
use host::world::{Ended, Outside};
use host::{data, root, window, Install, Kind, STARTER};
use rustix::fs::FlockOperation;
use std::fs::File;
use std::os::fd::{AsFd, OwnedFd};
use std::os::unix::net::UnixStream;
use std::process::{Child, Stdio};
use std::time::{Duration, Instant};

pub fn run(next: bool) -> Result<()> {
    host::kernel::keep_inherited();
    let _ = rustix::process::setsid(); // (it is one already where it was not started by a command)
    let ahl = crate::find()?;
    crate::commands::prepare(&ahl)?;
    let run = &ahl.at.run;
    let lock = match next {
        false => first_lock(&ahl)?,
        true => match next_lock(&ahl)? {
            Some(l) => l,
            None => return Ok(()),
        },
    };
    // (ahl stop looks for the processes that have it at this number)
    let lock = data::at_number(lock, 7)?;
    let (term, write) = UnixStream::pair().about("a socket pair")?;
    signal_hook::low_level::pipe::register(signal_hook::consts::SIGTERM, write).about("SIGTERM")?;
    if next {
        // stopped meanwhile, or another version is newer
        if std::fs::read(run.join("update")).ok() != Some(ahl.build()) {
            return Ok(());
        }
        new_logs(&ahl)?;
    } else {
        let _ = std::fs::remove_file(run.join("uninstall"));
    }
    let _ = std::fs::remove_file(run.join("restart"));

    let outside = Outside::new(&ahl, lock, term.into());
    let beside = [("update", "update.log"), ("check", "")].map(|(part, log)| beside(&ahl, part, log));
    worlds(&outside);
    for mut child in beside.into_iter().flatten() {
        let _ = rustix::process::kill_process(rustix::process::Pid::from_child(&child), rustix::process::Signal::TERM);
        let _ = child.wait();
    }
    removal(&ahl, outside.lock)
}

fn first_lock(ahl: &Install) -> Result<File> {
    // (a command that looks whether one runs has the lock for a moment)
    let until = Instant::now() + Duration::from_millis(300);
    loop {
        match data::lock(&ahl.broker_lock(), FlockOperation::NonBlockingLockExclusive)? {
            Some(l) => return Ok(l),
            None if Instant::now() < until => std::thread::sleep(Duration::from_millis(5)),
            None => return Err(Failed::new("")),
        }
    }
}

/// One waits for the end of the world before; the others go.
fn next_lock(ahl: &Install) -> Result<Option<File>> {
    let Some(_only) = data::lock(&ahl.at.run.join("next.lock"), FlockOperation::NonBlockingLockExclusive)? else { return Ok(None) };
    data::lock(&ahl.broker_lock(), FlockOperation::LockExclusive)
}

/// The parts beside the world, whose sandbox does not see the machine or AHL's file.
fn beside(ahl: &Install, part: &str, log: &str) -> Option<Child> {
    let mut c = ahl.itself_as(part);
    c.arg("serve").stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null());
    if let Some(log) = Some(log).filter(|l| !l.is_empty()).and_then(|l| File::create(ahl.at.log.join(l)).ok()) {
        if let Ok(both) = log.try_clone() {
            c.stdout(both).stderr(log);
        }
    }
    c.spawn().ok()
}

/// This process' own output goes on in the new log.
fn new_logs(ahl: &Install) -> Result<()> {
    data::new_logs(&ahl.at)?;
    let log = File::options().append(true).open(ahl.at.log.join("broker.log")).about("broker.log")?;
    rustix::stdio::dup2_stderr(&log).about("broker.log")
}

fn worlds(o: &Outside) {
    let ahl = o.ahl;
    let restart = ahl.at.run.join("restart");
    let mut begun = Instant::now();
    let mut pause = Duration::ZERO;
    world(o);
    while !o.ended() {
        let Ok(reason) = std::fs::read_to_string(&restart) else { return };
        let _ = std::fs::remove_file(&restart);
        let reason = reason.trim_end();
        if reason == "zygote" {
            // SurfaceFlinger ended (ahl.Hals): without a window, as a device comes back; again and again: ever later, as Hals
            if begun.elapsed() >= Duration::from_secs(240) {
                pause = Duration::ZERO;
            }
            let _ = wait::any(&[o.term.as_fd()], Some(Instant::now() + pause));
            pause = (pause * 2).clamp(Duration::from_secs(5), Duration::from_secs(60));
            if o.ended() {
                return;
            }
        }
        if let Err(e) = new_logs(ahl) {
            eprintln!("ahl: {}", e.text);
        }
        begun = Instant::now();
        if reason == "clear-cache" {
            data::clear_caches(&ahl.at);
        }
        if reason == "backup" {
            backup(o);
        }
        if reason != "zygote" {
            // from AHL Settings: with the starter app shown
            let ahl = ahl.clone();
            std::thread::spawn(move || show_starter(&ahl));
        }
        world(o);
    }
}

fn world(o: &Outside) {
    let ahl = o.ahl;
    if ahl.kind == Kind::Package {
        data::settled(&ahl.tree);
    }
    let run = &ahl.at.run;
    let written = std::fs::write(run.join("version"), ahl.build()).about("run/version");
    let _ = std::fs::remove_file(run.join("update"));
    if let Err(e) = written.and_then(|_| o.run()) {
        eprintln!("ahl: {}", e.text);
    }
}

/// What AHL Settings asked for between two worlds.
fn backup(o: &Outside) {
    let held = || Ok(Ended(o.lock.try_clone().about("broker.lock")?));
    if let Err(e) = parts::backup(o.ahl, &["backup".into(), "asked".into()], &held) {
        eprintln!("ahl: {}", e.text);
    }
    let _ = std::fs::remove_file(o.ahl.at.run.join("backup"));
}

fn show_starter(ahl: &Install) {
    // (the lock is this process' own: until the world before has gone its sockets are not there)
    if await_serving(ahl) != World::Serves {
        return;
    }
    let socket = ahl.at.run.join("sock/ahl.sock");
    let watched = wait::until_there(&[&socket], None, Duration::from_secs(180));
    if watched.is_ok_and(|w| w == wait::Came::There(0)) {
        let _ = ask::ask(&socket, &With::default(), &["start".into(), STARTER.into()], &mut std::io::sink());
    }
}

/// AHL Settings' «Remove AHL» (ahl.AppConfig: quit), once the world has ended.
fn removal(ahl: &Install, lock: OwnedFd) -> Result<()> {
    let asked = ahl.at.run.join("uninstall");
    let Ok(how) = std::fs::read_to_string(&asked) else { return Ok(()) };
    let _ = std::fs::remove_file(asked);
    let purge = match how.trim_end() {
        "keep" => false,
        "purge" => true,
        _ => return Ok(()),
    };
    let file = root::uninstall(ahl, purge, parts::replaced(ahl))?;
    drop(lock); // (AHL has ended, whether the window is still open or not)
    if let Some(file) = file {
        if window::show(ahl, &format!("removed {}", file.display())) == Answer::None {
            ahl.notify(&format!("AHL is removed. You can now delete the file {}", file.display()));
        }
    }
    Ok(())
}

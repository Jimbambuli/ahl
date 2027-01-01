//! From a command to the world that runs: found, or started and waited for, with AHL's splash screen; and its end.

use crate::ask::{self, With, ENDED, NO_BROKER};
use base::dir::{held, Dir};
use base::{wait, About, Failed, Result};
use host::message::{Answer, Message};
use host::need::{self, Lack};
use host::{data, root, view, window, Install, Kind};
use rustix::fs::{inotify, FlockOperation};
use rustix::process::{kill_process, pidfd_open, pidfd_send_signal, Pid, PidfdFlags, Signal};
use std::ffi::OsString;
use std::fs::File;
use std::io::{IsTerminal, Read, Seek, Write};
use std::os::fd::{AsFd, BorrowedFd, OwnedFd};
use std::os::unix::ffi::OsStringExt;
use std::os::unix::fs::MetadataExt;
use std::os::unix::process::CommandExt;
use std::path::PathBuf;
use std::process::{Child, Stdio};
use std::time::{Duration, Instant};

/// How long a start may take while the broker's process lives: a slow machine's first start takes minutes. A command gives up then, the broker goes on.
const START_S: u64 = 180;

/// AHL_START_S: a test's.
fn limit() -> Duration {
    Duration::from_secs(base::env("AHL_START_S").and_then(|s| s.to_str()?.parse().ok()).unwrap_or(START_S))
}
/// Between two looks at what the kernel tells nobody: whether another's lock is free.
const LOOK: Duration = Duration::from_millis(10);
/// How long the app's start waits for the splash screen's answer: one question to the compositor.
const HANDS_ON: Duration = Duration::from_millis(500);

/// Why a command ends.
pub enum End {
    /// what is missing or went wrong: at the terminal, or by a notification to who started AHL from the desktop
    Failed(Lack),
    /// the user has seen it, or it is the exit status of what was run
    Quiet(u8),
    /// wrong usage; short: without the usage
    Wrong { text: String, short: bool },
}

pub type Done<T> = std::result::Result<T, End>;

impl From<Failed> for End {
    fn from(f: Failed) -> End {
        match f.text.is_empty() {
            true => End::Quiet(f.status),
            false => End::Failed(Lack { key: None, text: f.text, status: f.status }),
        }
    }
}

pub fn failed<T>(status: u8, text: impl Into<String>) -> Done<T> {
    Err(End::Failed(Lack { key: None, text: text.into(), status }))
}
pub fn wrong<T>(text: impl Into<String>) -> Done<T> {
    Err(End::Wrong { text: text.into(), short: false })
}

/// What a command's program reads.
pub enum Input {
    /// none, nor the terminal: its output comes by this command
    Nothing,
    /// this command's own
    Own,
    File(File),
    /// these one after the other
    Parts(Vec<File>),
}

pub struct Command<'a> {
    pub ahl: &'a Install,
    args: &'a [OsString],
    /// started from the desktop: what goes wrong is shown there; the splash screen
    pub for_desktop: bool,
    pub with: With,
    /// for the broker this command starts
    pub broker: Vec<(&'static str, OsString)>,
    first: bool,
    splash: Option<Splash>,
    /// the broker does not end while this command runs (ahl.DeviceLife)
    holds: Option<File>,
    /// the world this command has started and that does not serve yet
    starting: Option<Starting>,
}

struct Starting {
    process: OwnedFd,
    until: Instant,
    watch: OwnedFd,
    /// run/sock
    sockets: Dir,
    /// one start at a time
    _lock: File,
}

struct Splash {
    child: Child,
    process: OwnedFd,
    /// each start has its own file run/splash: this one, whatever the world has by that name meanwhile
    file: File,
}

#[derive(PartialEq, Eq, Clone, Copy)]
pub enum World {
    Serves,
    Ended,
    Slow,
}

/// The world that runs serves, or it ended; neither within the limit: it is slow. A backup between two worlds takes as long as it takes.
pub fn await_serving(ahl: &Install) -> World {
    let until = Instant::now() + limit();
    while ahl.running() {
        if ahl.serving() {
            return World::Serves;
        }
        if Instant::now() >= until && !ahl.at.outside.join(crate::broker::BACKUP).exists() {
            return World::Slow;
        }
        std::thread::sleep(LOOK);
    }
    World::Ended
}

fn slow(ahl: &Install) -> String {
    format!("the Android services did not answer within {} s, see {}/broker.log (ahl stop ends them)", limit().as_secs(), ahl.at.said.display())
}

impl<'a> Command<'a> {
    pub fn new(ahl: &'a Install, args: &'a [OsString], first: bool) -> Command<'a> {
        let with = With { activation: base::env("XDG_ACTIVATION_TOKEN"), ..With::default() };
        Command { ahl, args, for_desktop: false, with, broker: vec![], first, splash: None, holds: None, starting: None }
    }

    /// The world runs and is of this version, or it is being started.
    pub fn start(&mut self) -> Done<()> {
        crate::commands::entered(self.ahl)?;
        // a socket's path has at most 107 bytes; the longest the broker serves is run/sock/UID.iso/UID
        let length = self.ahl.at.home.as_os_str().len();
        if length > 78 {
            return failed(
                1,
                format!("the path of the data directory is too long ({length} bytes, at most 78): {} (AHL_HOME names another one)", self.ahl.at.home.display()),
            );
        }
        if !self.ahl.running() {
            need::all(self.ahl).or_else(|l| self.missing(l))?;
        }
        let mut lock = self.start_lock()?;
        self.hold()?;
        // starting, ending (also after a crash), or replaced; one that serves did not fail, though it took longer than its start was waited for
        loop {
            match await_serving(self.ahl) {
                World::Ended => break,
                World::Slow => return failed(1, slow(self.ahl)), // it lives: its sockets stay, no second one
                World::Serves => match self.current(lock)? {
                    None => return Ok(()),
                    Some(again) => lock = again,
                },
            }
        }
        let data = self.ahl.data()?;
        let sockets = data.own("run", 0o777)?.own("sock", 0o777)?;
        // (of a broker that was killed)
        sockets.remove("shell.sock")?;
        sockets.remove("ahl.sock")?;
        data.own("shell", 0o777)?.remove("broker.sock")?;
        self.open_splash()?;
        if self.first {
            self.tell("first");
        }
        data::new_log(&self.ahl.at)?;
        self.twice();
        let watch = inotify::init(inotify::CreateFlags::CLOEXEC | inotify::CreateFlags::NONBLOCK).about("inotify")?;
        inotify::add_watch(&watch, sockets.held(), inotify::WatchFlags::CREATE | inotify::WatchFlags::MOVED_TO).about(sockets.path.display())?;
        self.starting = Some(Starting { process: self.launch("broker")?, until: Instant::now() + limit(), watch, sockets, _lock: lock });
        Ok(())
    }

    fn start_lock(&self) -> Result<File> {
        data::lock(&self.ahl.at.outside.join("start.lock"), FlockOperation::LockExclusive)?.ok_or_else(|| Failed::new("start.lock"))
    }

    /// One that is ending ends first.
    fn hold(&mut self) -> Result<()> {
        self.holds = data::lock(&self.ahl.at.outside.join("cmd.lock"), FlockOperation::LockShared)?;
        Ok(())
    }

    /// The broker is never part of the command that starts it: a session of its own (broker.rs).
    fn launch(&self, part: &str) -> Result<OwnedFd> {
        let log = File::options().append(true).create(true).open(self.ahl.at.said.join("broker.log")).about("broker.log")?;
        let mut c = self.ahl.itself_as(part);
        c.env_remove("XDG_ACTIVATION_TOKEN").envs(self.broker.iter().cloned());
        let child = c.stdin(Stdio::null()).stdout(Stdio::null()).stderr(log).spawn().about("ahl broker")?;
        pidfd_open(Pid::from_child(&child), PidfdFlags::empty()).about("ahl broker")
    }

    /// Until the world this command has started serves, or CHILD ended.
    pub fn await_start(&mut self, child: Option<BorrowedFd>) -> Done<()> {
        loop {
            let Some(s) = &self.starting else { return Ok(()) };
            let serves = || s.sockets.socket("ahl.sock").is_some(); // (the last thing before it says that it serves)
            if serves() {
                self.starting = None;
                self.tell("app");
                self.take_token();
                return Ok(());
            }
            let fds: Vec<BorrowedFd> = [s.watch.as_fd(), s.process.as_fd()].into_iter().chain(child).collect();
            let ready = wait::any(&fds, Some(s.until)).about("waiting for the broker")?;
            let mut events = [0u8; 4096];
            while rustix::io::read(&s.watch, &mut events[..]).is_ok_and(|n| n > 0) {}
            if ready[1].input && !serves() {
                return self.no_world();
            }
            if ready.get(2).is_some_and(|c| c.input) {
                return Ok(());
            }
            if Instant::now() >= s.until {
                self.last_lines();
                return failed(1, slow(self.ahl));
            }
        }
    }

    fn no_world(&self) -> Done<()> {
        self.last_lines();
        let (file, said) = (self.ahl.at.said.join("broker.log"), self.said());
        let why = said.lines().rev().find_map(|l| l.strip_prefix("device-world: ").filter(|l| l.starts_with("no window can show: ")));
        if let Some(closed) = why.filter(|w| w.contains("(none found)")).and_then(|_| crate::parts::closed(self.ahl)) {
            return Err(End::Failed(closed));
        }
        let services = || Lack {
            key: Some(format!("services {}", file.display())),
            text: format!("the Android services did not start, see {}", file.display()),
            status: 1,
        };
        Err(End::Failed(why.map_or_else(services, |w| Lack { key: None, text: w.into(), status: 1 })))
    }

    /// The end of broker.log, which has what the world writes to its standard error.
    fn said(&self) -> String {
        let end = Dir::top(&self.ahl.at.said).ok().and_then(|d| d.end_of("broker.log", 1 << 16));
        base::plain(&end.unwrap_or_default())
    }

    fn last_lines(&self) {
        let said = self.said();
        let lines: Vec<&str> = said.lines().collect();
        lines[lines.len().saturating_sub(5)..].iter().for_each(|l| eprintln!("{l}"));
    }

    /// The running world is of this version: none. An older one ends now if no app has work (run/update), else with the last one, then this version takes over
    /// (broker-next: a boot); a lock: it is gone, start this one.
    fn current(&mut self, lock: File) -> Done<Option<File>> {
        let (ahl, at) = (self.ahl, &self.ahl.at);
        let build = ahl.build();
        if ahl.running_build() == build {
            return Ok(None);
        }
        if !data::is_locked(&at.outside.join("next.lock")) {
            // no broker of this version waits yet
            std::fs::write(at.outside.join("update"), &build).about("update")?;
            if ahl.earlier_runs() {
                ahl.data()?.own("run", 0o777)?.put("update", &build)?; // (where that one looks)
            }
            self.holds = None;
            self.until_ended(Duration::from_secs(15));
            self.hold()?;
            // it ended (no app had work): this version takes over, its services start anew as after a boot
            if !ahl.running() {
                eprintln!("ahl: AHL was updated; the Android services start anew (as after a restart: background work, alarms and jobs too)");
                return Ok(Some(lock));
            }
            self.launch("broker-next")?;
        }
        if ahl.kind == Kind::Package {
            drop(lock);
            return self.replaced(&build).map(Some);
        }
        eprintln!("ahl: AHL was updated; until all apps are closed (or: ahl stop) the previous version goes on");
        Ok(None)
    }

    /// Unlike an AppImage's, a package's files are replaced below the world that runs: its open apps go on, but whatever started in it now would be of two versions.
    /// So nothing does: it restarts if the user says so, else once its last app is closed (broker-next).
    fn replaced(&mut self, build: &[u8]) -> Done<File> {
        const TEXT: &str = "AHL was updated and has to restart before it opens an app: close the open apps, or run: ahl stop";
        self.holds = None; // (nobody waits for the answer)
        if !self.for_desktop || std::io::stderr().is_terminal() {
            if !std::io::stderr().is_terminal() {
                Message::note(TEXT).show(self.ahl);
            }
            return failed(1, TEXT);
        }
        eprintln!("ahl: {TEXT}");
        if Message::updated().show(self.ahl) != Answer::Pressed {
            return Err(End::Quiet(1));
        }
        let lock = self.start_lock()?;
        if self.ahl.running_build() != build {
            no_update(self.ahl);
            end_world(self.ahl)?;
            // (broker-next had waited, and ends)
            let until = Instant::now() + Duration::from_secs(10);
            while Instant::now() < until && (data::is_locked(&self.ahl.at.outside.join("next.lock")) || self.ahl.running()) {
                std::thread::sleep(LOOK);
            }
        }
        self.hold()?;
        Ok(lock)
    }

    fn until_ended(&self, limit: Duration) {
        let until = Instant::now() + limit;
        while self.ahl.running() && Instant::now() < until {
            std::thread::sleep(LOOK);
        }
    }

    /// The system lacks something: said at the terminal, or by a notification, there with the way to allow the sandboxes.
    fn missing(&self, lack: Lack) -> Done<()> {
        if !self.for_desktop || std::io::stderr().is_terminal() {
            return Err(End::Failed(Lack { key: None, ..lack }));
        }
        eprintln!("ahl: {}", lack.text);
        if Message::lack(&lack).show(self.ahl) == Answer::Pressed {
            eprintln!("ahl: {}", root::setup_sandbox(self.ahl)?);
            const ALLOWED: &str = "AHL_ALLOWED";
            if base::env(ALLOWED).is_none() {
                // the profile is a program's from its start on
                let e = std::process::Command::new(self.ahl.itself()).args(self.args).env(ALLOWED, "1").exec();
                return failed(1, format!("{}: {e}", self.ahl.itself().display()));
            }
            return failed(1, lack.text);
        }
        Err(End::Quiet(lack.status))
    }

    /// An AppImage and a package beside each other: said when either starts the world.
    fn twice(&self) {
        let package = base::env("AHL_COMMAND").map_or("/usr/bin/ahl".into(), PathBuf::from);
        let image = host::menu::image_link(self.ahl).canonicalize();
        let (Ok(f), false) = (image, self.ahl.named || self.ahl.kind == Kind::Tree || !package.is_file()) else { return };
        let f = f.display();
        let text = format!("AHL is here twice: as a package of the system and as the AppImage {f}. Both have the same apps and data, and the menu starts the AppImage. To keep only the package: {f} --uninstall (the apps and their data stay), then delete the file. To keep only the AppImage: remove the package.");
        eprintln!("ahl: {text}");
        if !std::io::stderr().is_terminal() {
            Message::note(&text).show(self.ahl);
        }
    }

    // --- the splash screen while the world starts, until the app's first window; not without a display or when it is switched off

    fn open_splash(&mut self) -> Result<()> {
        if !self.for_desktop || self.splash.is_some() || !window::possible() || self.ahl.set("splash off") {
            return Ok(());
        }
        // (the world writes its steps there too: in its directory, and here by the descriptor alone)
        let mut file = self.ahl.data()?.own("run", 0o777)?.create("splash")?;
        file.write_all(b"start\n").about("run/splash")?;
        let read = File::open(held(&file)).about("run/splash")?;
        let log = File::create(self.ahl.at.said.join("splash.log")).about("splash.log")?;
        let times = self.ahl.at.said.join("splash.times");
        if let Ok(child) = window::open(self.ahl, &self.ahl.at.run.join("splash"), read, log.into(), self.with.activation.as_deref(), Some(&times)) {
            let process = pidfd_open(Pid::from_child(&child), PidfdFlags::empty()).about("the splash screen")?;
            self.splash = Some(Splash { child, process, file });
        }
        Ok(())
    }

    fn tell(&self, line: &str) {
        if let Some(s) = &self.splash {
            let _ = writeln!(&s.file, "{line}");
        }
    }

    /// The splash screen has used the launcher's activation token; the app's window gets the one it hands on, none if the user is at another window by now.
    fn take_token(&mut self) {
        let Some(out) = self.splash.as_mut().and_then(|s| s.child.stdout.as_mut()) else { return };
        let (end, mut line) = (Instant::now() + HANDS_ON, vec![]);
        while !line.ends_with(b"\n") {
            let mut some = [0u8; 256];
            match wait::any(&[out.as_fd()], Some(end)) {
                Ok(ready) if ready[0].input => {}
                _ => return, // (it hangs)
            }
            match out.read(&mut some) {
                Ok(n) if n > 0 => line.extend(&some[..n]),
                _ => return, // (no window)
            }
        }
        line.pop();
        self.with.activation = Some(OsString::from_vec(line)).filter(|t| !t.is_empty());
    }

    /// The command ends after its splash screen: at the app's first window; after LIMIT anyway.
    fn end_splash(&mut self, limit: Duration) {
        let Some(mut s) = self.splash.take() else { return };
        let _ = wait::any(&[s.process.as_fd()], Some(Instant::now() + limit));
        let own = s.file.metadata().map(|m| m.ino()).ok();
        if let Ok(Some(run)) = self.ahl.data().and_then(|d| d.below("run")) {
            if own.is_some() && run.stat("splash".as_ref()).map(|f| f.st_ino) == own {
                let _ = run.remove("splash.last").and_then(|()| run.rename("splash", &run, "splash.last"));
            }
        }
        let _ = pidfd_send_signal(&s.process, Signal::TERM);
        let _ = s.child.wait();
    }

    /// The command's end: its exit status.
    pub fn end(mut self, result: Done<()>) -> u8 {
        let result = result.and_then(|_| self.await_start(None));
        let lack = match result {
            Ok(()) => {
                self.end_splash(Duration::from_secs(30));
                return 0;
            }
            Err(End::Quiet(status)) => {
                self.end_splash(Duration::ZERO);
                return status;
            }
            Err(End::Wrong { text, short }) => {
                eprintln!("ahl: {text}");
                if !short {
                    eprint!("{}", crate::commands::USAGE);
                }
                return 2;
            }
            Err(End::Failed(lack)) => lack,
        };
        eprintln!("ahl: {}", lack.text);
        let shows = self.splash.is_some();
        self.end_splash(Duration::ZERO);
        // (the next start does not wait for the message)
        (self.starting, self.holds) = (None, None);
        if self.for_desktop && (shows || !std::io::stderr().is_terminal()) {
            Message::lack(&lack).show(self.ahl);
        }
        lack.status
    }

    // --- commands of the world

    /// COMMAND... in the world: its exit status. Its log, shell-NAME.log, has the last run.
    pub fn run(&mut self, command: &[OsString], input: &mut Input, out: Option<&mut Vec<u8>>) -> Done<u8> {
        let name = command.first().map(|n| n.to_string_lossy().replace('/', "_")).unwrap_or_default();
        let log = self.ahl.at.said.join(format!("shell-{name}.log"));
        let mut kept = vec![];
        let captured = out.is_some();
        for again in [true, true, false] {
            let errors = File::create(&log).about(log.display())?;
            kept.clear();
            let status = match self.direct(command, input) {
                true => self.ask(command, captured.then_some(&mut kept), errors)?,
                false => self.shell(command, input, captured.then_some(&mut kept), errors)?,
            };
            match status {
                // the one found had just ended: this command starts the services anew and runs again
                NO_BROKER if again => {
                    self.await_start(None)?;
                    self.holds = None;
                    std::thread::sleep(Duration::from_millis(200));
                    self.start()?;
                }
                NO_BROKER | ENDED => {
                    self.await_start(None)?;
                    return failed(1, format!("the Android services ended unexpectedly, see {}/broker.log", self.ahl.at.said.display()));
                }
                status => {
                    out.into_iter().for_each(|o| *o = std::mem::take(&mut kept));
                    return Ok(status);
                }
            }
        }
        Err(End::Quiet(1))
    }

    /// The start of an app needs no process of the shell: the broker runs it (ahl.Commands), but one with a file (its standard input), and that of a broker of an earlier
    /// version.
    fn direct(&self, command: &[OsString], input: &Input) -> bool {
        let simple = command.first().is_some_and(|c| c == "start" || c == "shortcut" || c == "screenshot");
        simple && !matches!(input, Input::File(_)) && (self.starting.is_some() || self.takes_commands())
    }

    /// ahl.sock is there; it comes last in a world of this version that has just begun by itself (broker.rs).
    fn takes_commands(&self) -> bool {
        let until = Instant::now() + limit();
        let same = self.ahl.running_build() == self.ahl.build();
        loop {
            match self.ahl.socket("ahl.sock") {
                Some(_) => return true,
                None if !same || !self.ahl.running() || Instant::now() >= until => return false,
                None => std::thread::sleep(LOOK),
            }
        }
    }

    fn ask(&mut self, command: &[OsString], out: Option<&mut Vec<u8>>, mut errors: File) -> Done<u8> {
        self.await_start(None)?;
        let Some(socket) = self.ahl.socket("ahl.sock") else { return Ok(NO_BROKER) };
        let answer = match out {
            Some(out) => ask::ask(&held(&socket), &self.with, command, out),
            None => ask::ask(&held(&socket), &self.with, command, &mut std::io::stdout()),
        };
        Ok(answer.unwrap_or_else(|e| {
            let _ = writeln!(errors, "ahl: {}", e.text);
            e.status
        }))
    }

    /// The shell's client, whose sandbox and VM are made ready while the services still start.
    fn shell(&mut self, command: &[OsString], input: &mut Input, out: Option<&mut Vec<u8>>, errors: File) -> Done<u8> {
        let own = matches!(input, Input::Own);
        let terminal = own && (std::io::stdin().is_terminal() || std::io::stdout().is_terminal());
        let (mut c, held) = view::shell(self.ahl, terminal)?;
        c.args(command).envs(self.with.variables()).stderr(errors);
        if self.starting.is_some() {
            c.env("AHL_WAIT", (limit().as_secs() + 10).to_string());
        }
        c.stdin(match input {
            Input::Nothing => Stdio::null(),
            Input::Own => Stdio::inherit(),
            Input::File(f) => f.try_clone().about("the file")?.into(),
            Input::Parts(_) => Stdio::piped(),
        });
        if out.is_some() || !own {
            c.stdout(Stdio::piped());
        }
        let mut child = c.spawn().about("ahl sandbox")?;
        drop(held);
        if let (Input::Parts(parts), Some(mut to)) = (&*input, child.stdin.take()) {
            let parts = parts.iter().map(File::try_clone).collect::<std::io::Result<Vec<_>>>().about("the app's files")?;
            // (one that ends before it has read all says itself why)
            std::thread::spawn(move || parts.into_iter().try_for_each(|mut p| p.rewind().and_then(|_| std::io::copy(&mut p, &mut to)).map(|_| ())));
        }
        let process = pidfd_open(Pid::from_child(&child), PidfdFlags::empty()).about("ahl sandbox")?;
        if let Err(e) = self.await_start(Some(process.as_fd())) {
            let _ = child.kill();
            let _ = child.wait();
            return Err(e);
        }
        if let Some(mut from) = child.stdout.take() {
            match out {
                Some(out) => from.read_to_end(out).map(drop),
                None => std::io::copy(&mut from, &mut std::io::stdout()).and_then(|_| std::io::stdout().flush()),
            }
            .about("the answer")?;
        }
        let status = child.wait().about("ahl sandbox")?;
        Ok(status.code().unwrap_or(1) as u8)
    }
}

/// Ends the world and its apps; an error: it still runs. Nothing starts meanwhile.
pub fn stop(ahl: &Install) -> Result<()> {
    let _lock = data::lock(&ahl.at.outside.join("start.lock"), FlockOperation::LockExclusive)?;
    no_update(ahl);
    if ahl.running() {
        end_world(ahl)?;
    }
    if ahl.running() {
        return Err(Failed::new("the broker still runs"));
    }
    Ok(())
}

/// No new version takes over: as the world asks for it by run/quit (ahl.DeviceLife).
fn no_update(ahl: &Install) {
    let _ = std::fs::remove_file(ahl.at.outside.join("update"));
    if let Ok(Some(run)) = ahl.data().and_then(|d| d.below("run")) {
        let _ = run.remove("update"); // (an earlier AHL's)
    }
}

/// As a device shuts down (AOSP's ShutdownThread: its broadcast takes up to 10 s); its apps end with it.
fn end_world(ahl: &Install) -> Result<()> {
    let mut shutdown = None;
    if ahl.running_build() == ahl.build() {
        let log = File::create(ahl.at.said.join("shell-shutdown.log")).about("shell-shutdown.log")?;
        let (mut c, _held) = view::shell(ahl, false)?;
        c.arg("shutdown").stdin(Stdio::null()).stdout(Stdio::null()).stderr(log);
        shutdown = c.spawn().ok();
    } else {
        // one of another version does not understand this one's shell: as at the session's end (ahl.SessionEnd)
        let alive = ahl.alive().and_then(|f| f.metadata().ok());
        for p in alive.map_or(vec![], |m| data::holders(6, &m)) {
            let _ = kill_process(p, Signal::TERM);
        }
    }
    let begun = Instant::now();
    let mut killed = false;
    while ahl.running() && begun.elapsed() < Duration::from_secs(25) {
        if !killed && begun.elapsed() > Duration::from_secs(20) {
            killed = true;
            // one that hangs
            let left = ahl.broker_processes();
            if !left.is_empty() {
                eprintln!("ahl: the broker does not answer, killed");
                for p in left {
                    let _ = kill_process(p, Signal::KILL);
                }
            }
        }
        std::thread::sleep(LOOK);
    }
    if let Some(mut c) = shutdown {
        let _ = c.kill();
        let _ = c.wait();
    }
    Ok(())
}

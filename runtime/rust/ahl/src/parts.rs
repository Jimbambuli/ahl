//! The parts of `ahl` that are libraries of their own, called here alone: the data in one file, the updates, the look at the computer.

use base::child::output;
use base::signals::arrive;
use base::{Failed, Result};
use checks::{Checks, Host};
use host::data::Lock;
use host::message::Message;
use host::need::{self, Lack};
use host::{data, gpu, menu, view, window, Install, Kind, STARTER};
use rustix::process::Signal;
use sandbox::gpu::{by_number, cards, Card};
use std::collections::HashSet;
use std::ffi::{OsStr, OsString};
use std::io::{IsTerminal, Write};
use std::os::fd::{AsFd, BorrowedFd};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::Duration;

// --- update

/// serve: beside the broker.
pub fn update(ahl: &Install, args: &[OsString]) -> Result<()> {
    if args != ["serve"] {
        return Err(Failed { status: 2, text: "usage: ahl update serve".into() });
    }
    update::serve(&update::Updates {
        at: &ahl.at,
        tree: &ahl.tree,
        kind: match &ahl.kind {
            Kind::AppImage { link, .. } => update::Kind::Image(link.clone()),
            Kind::Package => update::Kind::Package(ahl.command.clone()),
            Kind::Tree => update::Kind::None,
        },
        starter: STARTER,
        job: vec![ahl.program_path().into(), "update-job".into()],
        still: update::STILL,
    })
}

/// The AppImage the last update replaced.
pub fn replaced(ahl: &Install) -> Option<PathBuf> {
    update::replaced(&ahl.at.outside)
}

// --- check

struct Machine<'a>(&'a Install);

fn said(lack: std::result::Result<(), Lack>) -> std::result::Result<(), String> {
    lack.map_err(|l| l.text)
}

impl Machine<'_> {
    /// The desktop's card, else the one the firmware began with (ahl world takes another only if that has no Vulkan driver).
    fn card(&self) -> Option<Card> {
        let mut all = cards();
        let mut ask = Command::new(self.0.native.join("bin/ahl_seat"));
        ask.arg("card").stderr(Stdio::null());
        let number = if all.len() > 1 { output(&mut ask, Duration::from_secs(1), None).map(|(_, said)| said).unwrap_or_default() } else { vec![] };
        let desktop = by_number(&all, String::from_utf8_lossy(&number).trim()).cloned();
        desktop.or_else(|| {
            all.sort_by_key(|c| !c.first);
            all.into_iter().next()
        })
    }
}

impl Host for Machine<'_> {
    fn libc(&self) -> std::result::Result<String, String> {
        said(need::libc(self.0)).map(|_| need::glibc().map_or("not glibc".into(), |v| format!("glibc {v}")))
    }
    fn programs(&self) -> std::result::Result<(), String> {
        said(need::programs(self.0))
    }
    fn user_namespaces(&self) -> std::result::Result<(), String> {
        said(need::userns())
    }
    fn fuse(&self) -> std::result::Result<(), String> {
        said(need::fuse())
    }
    fn vulkan(&self) -> std::result::Result<(), String> {
        said(need::vulkan())
    }
    fn sandbox_closed(&self) -> bool {
        need::sandbox_closed()
    }
    fn vulkan_named(&self) -> Option<OsString> {
        Some(need::vulkan_named()).filter(|n| !n.is_empty()).map(Into::into)
    }
    fn driver_inside(&self) -> Option<Command> {
        view::driver(self.0).ok()
    }
    fn codec_inside(&self) -> Option<Command> {
        view::codec(self.0, &self.card()?.id).ok()
    }
    fn gpu_driver(&self) -> Option<String> {
        self.card()?.driver
    }
    fn gpu_card(&self) -> Option<String> {
        Some(self.card()?.id)
    }
    fn gpu_devices(&self) -> Vec<PathBuf> {
        gpu::all()
    }
    fn gpu_device(&self, path: &Path) -> bool {
        path.to_str().is_some_and(gpu::is_device)
    }
    fn gpu_ignored(&self) -> String {
        gpu::named().ignored.join(", ")
    }
    fn sound(&self) -> Option<&'static str> {
        let (pipewire, pulse) = host::sound::ask(self.0).sockets();
        pulse.map(|_| "PulseAudio").or(pipewire.map(|_| "PipeWire"))
    }
}

fn checks<'a>(ahl: &'a Install, host: &'a Machine<'a>, programs: &'a Path) -> Checks<'a> {
    Checks { host, programs, home: &ahl.at.home, version: &ahl.version, own_network: appnet::wanted() }
}

/// The user's `ahl check`, before anything is made; serve: beside the broker.
pub fn check(ahl: &Install, args: &[OsString]) -> Result<()> {
    let (host, programs) = (Machine(ahl), ahl.native.join("bin"));
    let c = checks(ahl, &host, &programs);
    if args == ["serve"] {
        return c.serve(&ahl.at, arrive(&[Signal::TERM])?.as_fd());
    }
    match c.print() {
        true => Ok(()),
        false => Err(Failed { status: 1, text: String::new() }),
    }
}

/// The driver finds the graphics card, but the world does not.
pub fn closed(ahl: &Install) -> Option<Lack> {
    let (host, programs) = (Machine(ahl), ahl.native.join("bin"));
    let said = checks(ahl, &host, &programs).closed()?;
    Some(Lack { key: Some(format!("{} {}", said.case, said.arg)), text: said.text, status: 1 })
}

// --- backup

fn backup_of<'a>(ahl: &'a Install, stop: Option<BorrowedFd<'a>>) -> backup::Backup<'a> {
    let shown = window::possible() && !std::io::stderr().is_terminal();
    let window = shown.then(|| backup::Window {
        shows: Box::new(|file| {
            let mut c = ahl.program("ahl_splash");
            c.arg(file).arg(ahl.tree.join(window::TEXT));
            c
        }),
        cancels: Box::new(|what| Message::work(what).command(&ahl.tree)),
    });
    backup::Backup { at: &ahl.at, version: &ahl.version, layout: data::LAYOUT, starter: STARTER, window, stop }
}

/// Goes on with an interrupted restore.
pub fn settle(ahl: &Install) -> Result<()> {
    backup_of(ahl, None).settle()
}

/// The menu entries of apps that are not in a restored backup go; the others are offered anew.
fn entries(ahl: &Install, packages: &HashSet<String>) {
    for entry in menu::of_apps(ahl) {
        let name = entry.file_stem().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
        let app = name.strip_prefix(&format!("{}.", host::ID)).unwrap_or(&name);
        // (a shortcut's has more behind the package's name)
        if !packages.iter().any(|p| app.strip_prefix(p.as_str()).is_some_and(|rest| rest.is_empty() || rest.starts_with('.'))) {
            menu::remove(ahl, &entry);
        }
    }
    menu::changed(ahl);
}

fn left_out(done: &backup::Done) {
    if let Some(left) = &done.left {
        eprintln!("ahl: {left}");
    }
}

/// What AHL Settings asked for between two worlds.
pub fn asked(ahl: &Install, stop: BorrowedFd) -> Result<()> {
    let Some(request) = ahl.asked("backup") else { return Ok(()) };
    let done = backup_of(ahl, Some(stop)).asked(&request, &|id, write| document(ahl, id, write), &mut |packages| entries(ahl, packages))?;
    done.iter().for_each(left_out);
    Ok(())
}

/// The file of the document ID, which the user has picked for AHL in the desktop's dialog, to read or to write: the document portal says so, not the world.
fn document(ahl: &Install, id: &str, write: bool) -> Option<PathBuf> {
    let said = ahl.ask(10, &["document", id, if write { "write" } else { "read" }]).output().ok()?;
    let path = said.status.success().then_some(said.stdout)?;
    Some(PathBuf::from(OsStr::from_bytes(path.strip_suffix(b"\n")?)))
}

/// [--without-data] FILE; end: ends the world, whose place is then held.
pub fn backup(ahl: &Install, file: &OsStr, data: bool, end: &dyn Fn() -> Result<Lock>) -> Result<()> {
    let file = backup::file_of(Path::new(file))?;
    if !ahl.at.sys.is_dir() {
        return Err(Failed::new(format!("there is nothing to back up in {}", ahl.at.home.display())));
    }
    let _ended = end()?;
    let stop = arrive(&[Signal::INT, Signal::TERM])?;
    let b = backup_of(ahl, Some(stop.as_fd()));
    let done = b.make(&file, data).map_err(cancelled)?;
    let mut text = format!("The backup is in {} ({} MB). It holds what your apps know about you: keep it safe.\n", file.display(), done.size >> 20);
    if b.locked() {
        text += "To restore it on another computer you need the recovery code of this AHL: AHL Settings, Privacy. Write it down now.\n";
    }
    print(&text)
}

/// FILE in the place of what is there.
pub fn restore(ahl: &Install, file: &OsStr, end: &dyn Fn() -> Result<Lock>) -> Result<()> {
    let file = std::path::absolute(file).map_err(|e| Failed::new(format!("{}: {e}", Path::new(file).display())))?;
    // (a file that will not do does not end the apps)
    backup_of(ahl, None).fits(&file)?;
    let _ended = end()?;
    let stop = arrive(&[Signal::INT, Signal::TERM])?;
    let done = backup_of(ahl, Some(stop.as_fd())).restore(&file, &mut |packages| entries(ahl, packages)).map_err(cancelled)?;
    left_out(&done);
    print(&format!("Restored. What was there before is in {}.\n", ahl.at.home.join(done.earlier.unwrap_or_default()).display()))
}

fn cancelled(f: Failed) -> Failed {
    if f.status != backup::CANCELLED {
        return f;
    }
    eprintln!("ahl: cancelled, nothing was changed");
    Failed { text: String::new(), ..f }
}

fn print(text: &str) -> Result<()> {
    std::io::stdout().write_all(text.as_bytes()).map_err(|e| Failed::new(format!("the output: {e}")))
}

/// A file named on the command line, not an option.
pub fn is_file_name(name: &OsStr) -> bool {
    !name.is_empty() && !name.as_bytes().starts_with(b"-")
}

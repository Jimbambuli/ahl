//! backup make FILE yes|no | restore FILE | asked REQUEST | settle | delete NAME: the work without `ahl`, of the data directory AHL_HOME (tests).

use backup::{Backup, Window};
use base::{ended, env, Failed, Result};
use rustix::process::Signal;
use std::ffi::OsStr;
use std::os::fd::AsFd;
use std::os::unix::ffi::OsStrExt;
use std::path::Path;
use std::process::Command;

fn run() -> Result<()> {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    let args: Vec<&[u8]> = args.iter().map(|a| a.as_bytes()).collect();
    if let [b"backup-box", inside @ ..] = &args[..] {
        return backup::inside(inside);
    }
    let stop = base::signals::arrive(&[Signal::INT, Signal::TERM])?;
    let version = env("VERSION").map_or("2026.12.30-0001".into(), |v| v.to_string_lossy().into_owned());
    // (as ahl makes it)
    let at = base::layout::Layout::of_environment();
    std::fs::create_dir_all(&at.said).map_err(|e| Failed::new(e.to_string()))?;
    let b = Backup {
        at: &at,
        version: &version,
        layout: "AHL 0.9.9 device world",
        starter: "io.github.jimbambuli.ahl.settings",
        window: env("WINDOW").map(|program| {
            let of = move |word: &str, about: &OsStr| {
                let mut c = Command::new(&program);
                c.arg(word).arg(about);
                c
            };
            let shows = of.clone();
            Window { shows: Box::new(move |file| shows("shows", file.as_os_str())), cancels: Box::new(move |what| of("cancels", what.as_ref())) }
        }),
        stop: Some(stop.as_fd()),
    };
    let file = |f: &[u8]| Path::new(OsStr::from_bytes(f)).to_path_buf();
    let mut gone = |names: &std::collections::HashSet<String>| println!("packages {}", names.len());
    let done = match &args[..] {
        [b"make", f, data] => b.make(&backup::file_of(&file(f))?, *data == b"yes")?,
        [b"restore", f] => b.restore(&file(f), &mut gone)?,
        [b"asked", request] => {
            // in the place of the document portal: DOCUMENTS/ID is a link to the file, to write where ID begins with w
            let document = |id: &str, write: bool| {
                let is = (!write || id.starts_with('w')) && id.bytes().all(|b| b.is_ascii_alphanumeric());
                std::fs::read_link(Path::new(&env("DOCUMENTS")?).join(id)).ok().filter(|_| is)
            };
            return b.asked(&String::from_utf8_lossy(request), &document, &mut gone).map(drop);
        }
        [b"settle"] => return b.settle(),
        [b"delete", name] => return b.delete(&String::from_utf8_lossy(name)),
        _ => return Err(Failed { status: 2, text: "usage: make FILE yes|no | restore FILE | asked REQUEST | settle | delete NAME".into() }),
    };
    if let Some(left) = done.left {
        eprintln!("ahl: {left}");
    }
    println!("size {} earlier {}", done.size, done.earlier.unwrap_or_default());
    Ok(())
}

fn main() -> std::process::ExitCode {
    ended("ahl", run())
}

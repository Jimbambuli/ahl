//! ahl: AHL's command, and its own parts by a first word of their own (rust/README.md): each a process with the rights of its place.

#![forbid(unsafe_code)]

mod ask;
mod broker;
mod commands;
mod install;
mod parts;
mod sha256;
mod start;
mod zip;

use base::{Failed, Result};
use std::ffi::{OsStr, OsString};
use std::os::unix::ffi::OsStrExt;
use std::process::ExitCode;

fn main() -> ExitCode {
    let args: Vec<OsString> = std::env::args_os().skip(1).collect();
    let part = args.first().and_then(|a| a.to_str()).unwrap_or("");
    let rest = || args[1..].to_vec();
    match part {
        "sandbox" => ended(sandbox::run(rest())),
        "world" if args.len() == 1 => ended(world::run()),
        "ask" => ended(ask::run(&rest())),
        "broker" | "broker-next" if args.len() == 1 => ended(broker::run(part == "broker-next")),
        "update" => ended(find().and_then(|a| parts::update(&a, &rest()))),
        "backup-box" => ended(backup::inside(&args[1..].iter().map(|a| a.as_bytes()).collect::<Vec<_>>())),
        "update-job" => ended(update::run_job(&args[1..])),
        "not-started" if args.len() == 2 => ended(not_started(&args[1])),
        "check" => ended(find().and_then(|a| parts::check(&a, &rest()))),
        _ => commands::run(&args),
    }
}

/// Asked by the broker, from within the world (ahl.SystemZygote).
fn not_started(label: &OsStr) -> Result<()> {
    let tree = base::env("AHL_TREE").ok_or_else(|| Failed::new("AHL_TREE is not set"))?;
    host::message::Message::not_started(&label.to_string_lossy()).send(tree.as_ref());
    Ok(())
}

/// This AHL, whose own programs are found before the system's from here on.
fn find() -> Result<host::Install> {
    let ahl = host::Install::find()?;
    if let Ok(own) = ahl.tree.join("bin").canonicalize() {
        let path = std::env::var_os("PATH").unwrap_or_default();
        let all = std::iter::once(own.clone()).chain(std::env::split_paths(&path).filter(|d| *d != own));
        std::env::set_var("PATH", std::env::join_paths(all).map_err(|e| Failed::new(format!("PATH: {e}")))?);
    }
    Ok(ahl)
}

fn ended(result: Result<()>) -> ExitCode {
    base::ended("ahl", result)
}

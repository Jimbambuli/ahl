//! ahl PART ARG...: AHL's own program. Its parts:
//!   ahl sandbox ROLE ARG...   a process of the Android world in its sandbox (sandbox/src/lib.rs)
//!   ahl world                 the world itself, in the sandbox broker/host.sh makes (world/src/lib.rs)
//!   ahl ask SOCKET COMMAND... a command of the running broker (ask.rs)
//!   ahl backup-box ARG...     what a backup does in its sandbox (backup/src/work.rs), started by it alone
//!   ahl update-job ARG...     one look for an update or one load (update/src/job.rs), started by its service alone

#![forbid(unsafe_code)]

mod ask;

use std::os::unix::ffi::OsStrExt;
use std::process::ExitCode;

fn main() -> ExitCode {
    let mut args = std::env::args_os().skip(1);
    let failed = match args.next() {
        Some(part) if part == "sandbox" => sandbox::run(args.collect()),
        Some(part) if part == "ask" => ask::run(&args.collect::<Vec<_>>()),
        Some(part) if part == "world" => world::run(),
        Some(part) if part == "backup-box" => backup::inside(&args.collect::<Vec<_>>().iter().map(|a| a.as_bytes()).collect::<Vec<_>>()),
        Some(part) if part == "update-job" => update::run_job(&args.collect::<Vec<_>>()),
        _ => Err(base::Failed { status: 2, text: "usage: ahl sandbox ROLE ARG... | world | ask SOCKET COMMAND...".into() }),
    };
    let Err(failed) = failed else { return ExitCode::SUCCESS };
    if !failed.text.is_empty() {
        eprintln!("ahl: {}", failed.text);
    }
    ExitCode::from(failed.status)
}

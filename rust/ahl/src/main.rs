//! ahl PART ARG...: AHL's own program. Its parts:
//!   ahl sandbox ROLE ARG...   a process of the Android world in its sandbox (sandbox/src/lib.rs)
//!   ahl world                 the world itself, in the sandbox broker/host.sh makes (world/src/lib.rs)
//!   ahl ask SOCKET COMMAND... a command of the running broker (ask.rs)

#![forbid(unsafe_code)]

mod ask;

use std::process::ExitCode;

fn main() -> ExitCode {
    let mut args = std::env::args_os().skip(1);
    let failed = match args.next() {
        Some(part) if part == "sandbox" => sandbox::run(args.collect()),
        Some(part) if part == "ask" => ask::run(&args.collect::<Vec<_>>()),
        Some(part) if part == "world" => world::run(),
        _ => Err(base::Failed { status: 2, text: "usage: ahl sandbox ROLE ARG... | world | ask SOCKET COMMAND...".into() }),
    };
    let Err(failed) = failed else { return ExitCode::SUCCESS };
    if !failed.text.is_empty() {
        eprintln!("ahl: {}", failed.text);
    }
    ExitCode::from(failed.status)
}

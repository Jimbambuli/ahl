//! ahl PART ARG...: AHL's own program. The one part so far:
//!   ahl sandbox ROLE ARG...   a process of the Android world in its sandbox (sandbox/src/lib.rs)

#![forbid(unsafe_code)]

use std::process::ExitCode;

fn main() -> ExitCode {
    let mut args = std::env::args_os().skip(1);
    let failed = match args.next() {
        Some(part) if part == "sandbox" => match sandbox::run(args.collect()) {
            Ok(()) => return ExitCode::SUCCESS,
            Err(e) => e,
        },
        _ => base::Failed { status: 2, text: "usage: ahl sandbox ROLE ARG...".into() },
    };
    if !failed.text.is_empty() {
        eprintln!("ahl: {}", failed.text);
    }
    ExitCode::from(failed.status)
}

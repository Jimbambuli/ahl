//! ahl PART ARG...: AHL's own program.

#![forbid(unsafe_code)]

use std::process::ExitCode;

fn main() -> ExitCode {
    let failed = base::Failed { status: 2, text: "usage: ahl PART ARG...".into() };
    eprintln!("ahl: {}", failed.text);
    ExitCode::from(failed.status)
}

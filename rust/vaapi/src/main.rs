//! ahl_vaapi FD CODEC... -- PROGRAM ARG...: the VA-API helper of the Codec2 HAL. Goes on as PROGRAM, which starts the HAL, with the control
//! socket at FD; beside it the helper holds the other end and links nothing of the GPU's side. When a message waits it runs CODEC (the codec
//! process in its sandbox: `ahl sandbox codec`) with that end as its standard input until it ends, which it does when idle.
//! No message is lost between two of them: one at a time reads the socket, and it ends only between messages. One that crashes (a bitstream,
//! the GPU's driver) ends its sessions; the HAL is told and asks again.

#![forbid(unsafe_code)]

use base::{helper, message, wait, About, Failed, Result};
use std::ffi::OsString;
use std::io::ErrorKind;
use std::os::fd::{AsFd, OwnedFd};
use std::process::{Command, ExitCode, Stdio};
use std::time::Instant;
use vaapi::{Tell, SIZE};

fn main() -> ExitCode {
    base::ended("ahl_vaapi", run())
}

fn run() -> Result<()> {
    if let Some((hal, codec)) = helper::served()? {
        return hold(&hal, &codec);
    }
    let usage = || Failed { status: 2, text: "usage: ahl_vaapi FD CODEC... -- PROGRAM ARG...".into() };
    let args: Vec<OsString> = std::env::args_os().skip(1).collect();
    let end = args.iter().position(|a| a == "--").filter(|end| *end > 1).ok_or_else(usage)?;
    let fd = args[0].to_str().and_then(|f| f.parse().ok()).ok_or_else(usage)?;
    helper::start(fd, &args[1..end], &args[end + 1..])
}

/// Returns when the HAL has closed its end.
fn hold(hal: &OwnedFd, codec: &[OsString]) -> Result<()> {
    loop {
        if wait::any(&[hal.as_fd()], None).about("waiting")?[0].closed {
            return Ok(());
        }
        if let Err(e) = codec_process(hal, codec) {
            eprintln!("ahl_vaapi: the codec process failed: {}", e.text);
            // What waits is dropped before the HAL is told: it asks again what it had asked. So a codec process that cannot start is not started
            // for the same message for ever.
            while wait::any(&[hal.as_fd()], Some(Instant::now())).about("waiting")?[0].input {
                match message::receive(hal, &mut [0; SIZE]) {
                    Ok(Some(_)) => {}
                    Err(e) if e.kind() == ErrorKind::InvalidData => {}
                    Ok(None) | Err(_) => return Ok(()),
                }
            }
            if message::send(hal, &Tell::Lost.bytes(), &[]).is_err() {
                return Ok(()); // the HAL has ended
            }
        }
    }
}

fn codec_process(hal: &OwnedFd, codec: &[OsString]) -> Result<()> {
    let (name, args) = codec.split_first().ok_or_else(|| Failed::new("no command"))?;
    let end = hal.try_clone().about("the socket")?;
    let status = Command::new(name).args(args).stdin(Stdio::from(end)).status().about(name.to_string_lossy())?;
    if status.success() {
        Ok(())
    } else {
        Err(Failed::new(status.to_string()))
    }
}

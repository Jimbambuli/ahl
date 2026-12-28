//! The shape of a helper: echo FD WORD PROGRAM ARG... answers each message of PROGRAM with WORD and the message.

use base::{helper, message, wait, About, Failed, Result};
use std::os::fd::AsFd;

fn main() -> Result<()> {
    let Some((hal, own)) = helper::served()? else {
        let args: Vec<_> = std::env::args_os().skip(1).collect();
        let [fd, word, program @ ..] = &args[..] else { return Err(Failed::new("usage: echo FD WORD PROGRAM ARG...")) };
        let fd = fd.to_str().and_then(|f| f.parse().ok()).ok_or_else(|| Failed::new("FD: a number"))?;
        return helper::start(fd, std::slice::from_ref(word), program);
    };
    let mut buffer = [0; 64];
    loop {
        wait::any(&[hal.as_fd()], None).about("waiting")?;
        let Some((n, _)) = message::receive(&hal, &mut buffer).about("the HAL")? else { return Ok(()) };
        let answer = [own[0].as_encoded_bytes(), &buffer[..n]].concat();
        message::send(&hal, &answer, &[]).about("the HAL")?;
    }
}

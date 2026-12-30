//! appnet SOCK: the apps' sockets of the internet. An app that has INTERNET lives in a network namespace of its own with nothing in it, so of the computer it sees neither
//! the list of its sockets (/proc/net) nor the abstract ones. Its system call filter sends here what makes a socket of the internet and gives it an address or a peer
//! (filter.rs): the socket is made here, in the computer's network, and the call is done here on the app's own socket. What a connected socket carries never comes here.
//!
//! The rule (rule.rs): everything is open but the computer's own loopback addresses. There an app reaches the apps' sockets alone, as on a device, which has no others.
//! Who listens is asked of the kernel for each connection (owned.rs). What is refused looks as if nobody listened, and that is the kernel's to say (nowhere.rs).
//!
//! What a call names is read once and used here, never read again by the kernel, so another thread that changes it changes nothing. A call on no socket of the internet
//! goes on in the kernel; that a thread puts another socket under its number meanwhile is Landlock's part (jni/seal.h): the app itself may not connect, this program may.
//!
//! One thread waits for all and owns all state; it waits for no connection. It is in the world's user namespace, as only there it may have an app's descriptors, and has
//! the system calls it needs (filter.rs own). If it ends, every call that would come here fails (ENOSYS), and the broker ends the apps: a filter takes no other listener.
//!
//! SOCK (outside the apps' sandboxes only) takes the sandboxes' doors (lib.rs).

#![deny(unsafe_code)]

mod caller;
mod diag;
mod filter;
mod kernel;
mod nowhere;
mod owned;
mod rule;
mod server;

use std::io::Write;
use std::path::Path;
use std::process::ExitCode;

/// One line of the log (which may be full: no reason to end).
pub fn say(text: impl std::fmt::Display) {
    let _ = writeln!(std::io::stderr(), "appnet: {text}");
}

fn main() -> ExitCode {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    let [sock] = &args[..] else {
        eprintln!("usage: appnet SOCK");
        return ExitCode::from(2);
    };
    let Err(e) = server::run(Path::new(sock));
    say(e.text);
    ExitCode::from(e.status)
}

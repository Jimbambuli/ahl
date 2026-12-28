//! storagemount SOCK UID DIR [PACKAGE...] -- COMMAND...: the shared storage for one sandbox: a FUSE mount at DIR (an empty directory) in a user
//! and mount namespace of its own, its other end to SOCK (storage), then COMMAND, the sandbox's bwrap, which binds DIR. The mount is nowhere
//! else, the sandbox cannot take it away, and /dev/fuse's descriptor stays with neither. UID: the app's Android uid, or "processes" (the
//! system's packages: only the process the broker names has one); PACKAGE: has directories of its own mounted within. Waits up to 10 s for
//! SOCK, which the broker serves anew when the program ended. Exit 71: there is no such mount on this system.
//! Also a UTS namespace with init's domain name, which the sandbox' own takes over (bwrap sets the host name alone).
//! AHL_STORAGE_SYSTEM: where the mount of the system's packages is (another process' /proc/PID/root/...): COMMAND gets a descriptor of its root
//! (O_PATH) as SYSTEM_FD, for the Landlock rule by which an app opens a file handed to it from there again (jni/seal.h).

#![forbid(unsafe_code)]

use base::{env, message, wait, About, Failed, Result};
use rustix::fs::{self, Mode, OFlags};
use rustix::io::{fcntl_dupfd_cloexec, fcntl_setfd, Errno, FdFlags};
use rustix::mount::{mount, MountFlags};
use rustix::net::{connect, socket_with, AddressFamily, SocketAddrUnix, SocketFlags, SocketType};
use rustix::process::{getegid, geteuid, getrlimit, setrlimit, Resource, Rlimit};
use rustix::thread::{capability_is_in_bounding_set, remove_capability_from_bounding_set, CapabilitySet};
use std::ffi::{CString, OsStr, OsString};
use std::os::fd::{AsFd, AsRawFd, OwnedFd};
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::process::{Command, ExitCode};
use std::time::{Duration, Instant};
use storage::{answered, kernel, Message, Owner, ANSWER_MAX};

/// ahl sandbox: AHL_HANDED_FD
const SYSTEM_FD: i32 = 99;
const LIMIT: Duration = Duration::from_secs(10);

fn main() -> ExitCode {
    let args: Vec<OsString> = std::env::args_os().skip(1).collect();
    let Err(e) = run(&args);
    eprintln!("{}{}", if e.status == 2 { "" } else { "storagemount: " }, e.text);
    ExitCode::from(e.status)
}

fn run(args: &[OsString]) -> Result<std::convert::Infallible> {
    let usage = || Failed { status: 2, text: "usage: storagemount SOCK UID|processes DIR [PACKAGE...] -- COMMAND...".into() };
    let [sock, uid, dir, rest @ ..] = args else { return Err(usage()) };
    let end = rest.iter().position(|a| a == "--").ok_or_else(usage)?;
    let (own, [_, program, args @ ..]) = rest.split_at(end) else { return Err(usage()) };
    let owner = match uid.to_str() {
        Some("processes") => Owner::Processes,
        u => Owner::App(u.and_then(|u| u.parse().ok()).ok_or_else(usage)?),
    };

    // (first of all: the program knows the sandbox by the process that connects, and its number is the world's)
    let program_end = connected(Path::new(sock))?;
    if let Some(p) = env("AHL_STORAGE_SYSTEM") {
        match system_mount(Path::new(&p)) {
            Ok(fd) => hand_on(&fd)?,
            Err(e) => eprintln!("storagemount: {}: {e}", Path::new(&p).display()),
        }
    }
    namespaces().map_err(|e| Failed { status: 71, ..e })?;
    let device = fuse(dir).map_err(|e| Failed { status: 71, ..e })?;
    let own: Vec<&[u8]> = own.iter().map(|p| p.as_encoded_bytes()).collect();
    send(&program_end, &Message::mount(owner, &own), &device)?;
    drop(device);
    answer(&program_end)?;
    no_capability()?;
    let e = Command::new(program).args(args).exec();
    Err(Failed { status: 127, text: format!("{}: {e}", Path::new(program).display()) })
}

fn connected(sock: &Path) -> Result<OwnedFd> {
    let to = SocketAddrUnix::new(sock).about(sock.display())?;
    let s = socket_with(AddressFamily::UNIX, SocketType::SEQPACKET, SocketFlags::CLOEXEC, None).about("a socket")?;
    let end = Instant::now() + LIMIT;
    loop {
        match connect(&s, &to) {
            Err(Errno::NOENT | Errno::CONNREFUSED) if Instant::now() < end => std::thread::sleep(Duration::from_millis(50)),
            r => return r.map(|()| s).about(sock.display()),
        }
    }
}

/// The root of the mount at P, which is made at the world's start, at the latest a moment later.
fn system_mount(p: &Path) -> std::io::Result<OwnedFd> {
    for _ in 0..100 {
        match fs::open(p, OFlags::PATH | OFlags::DIRECTORY | OFlags::CLOEXEC, Mode::empty()) {
            Ok(fd) if fs::fstat(&fd)?.st_dev != fs::stat(p.join(".."))?.st_dev => return Ok(fd),
            Ok(_) | Err(Errno::NOENT) => std::thread::sleep(Duration::from_millis(20)),
            Err(e) => return Err(e.into()),
        }
    }
    Err(Errno::TIMEDOUT.into())
}

fn hand_on(fd: &OwnedFd) -> Result<()> {
    let handed = fcntl_dupfd_cloexec(fd, SYSTEM_FD).about("the system's mount")?;
    if handed.as_raw_fd() != SYSTEM_FD {
        return Err(Failed::new(format!("descriptor {SYSTEM_FD} is not free")));
    }
    fcntl_setfd(&handed, FdFlags::empty()).about("the system's mount")?;
    // (COMMAND's from here on)
    let _ = std::os::fd::IntoRawFd::into_raw_fd(handed);
    Ok(())
}

fn namespaces() -> Result<()> {
    let (u, g) = (geteuid().as_raw(), getegid().as_raw());
    kernel::own_namespaces().about("a user namespace")?;
    for (file, text) in [("uid_map", format!("{u} {u} 1")), ("setgroups", "deny".into()), ("gid_map", format!("{g} {g} 1"))] {
        std::fs::write(Path::new("/proc/self").join(file), text).about(file)?;
    }
    rustix::system::setdomainname(b"localdomain").about("the domain name")
}

fn fuse(dir: &OsStr) -> Result<OwnedFd> {
    let device = fs::open("/dev/fuse", OFlags::RDWR | OFlags::CLOEXEC, Mode::empty()).about("/dev/fuse")?;
    let (u, g) = (geteuid().as_raw(), getegid().as_raw());
    let options = format!("fd={},rootmode=40000,user_id={u},group_id={g},max_read=131072", device.as_raw_fd());
    let options = CString::new(options).about("the FUSE mount")?;
    // (the source as vold gives it: what reads df knows it)
    mount("/dev/fuse", dir, "fuse", MountFlags::NOSUID | MountFlags::NODEV | MountFlags::NOEXEC | MountFlags::NOATIME, &*options).about("the FUSE mount")?;
    Ok(device)
}

/// The kernel refuses a descriptor over a socket while more of them than the sender may have files open lie unread in the sockets of all of the user's programs.
/// A desktop session's soft limit is 1024 and one program can reach that; so the hard limit counts here, and only a moment that passes is waited for.
fn send(program: &OwnedFd, message: &[u8], device: &OwnedFd) -> Result<()> {
    let limit = getrlimit(Resource::Nofile);
    let _ = setrlimit(Resource::Nofile, Rlimit { current: limit.maximum, maximum: limit.maximum });
    let end = Instant::now() + LIMIT;
    let sent = loop {
        match message::send(program, message, &[device.as_fd()]) {
            Err(e) if e.raw_os_error() == Some(Errno::TOOMANYREFS.raw_os_error()) => {
                if Instant::now() >= end {
                    let text = "too many descriptors of this user's programs lie unread in sockets (the limit: ulimit -Hn); a program that hangs holds them";
                    break Err(Failed::new(format!("the storage's program: {text}")));
                }
                std::thread::sleep(Duration::from_millis(50));
            }
            r => break r.about("the storage's program"),
        }
    };
    // (COMMAND has the limit this was started with)
    setrlimit(Resource::Nofile, limit).about("the limit of open files")?;
    sent
}

fn answer(program: &OwnedFd) -> Result<()> {
    let none = || Failed::new("the storage's program does not answer");
    if !wait::any(&[program.as_fd()], Some(Instant::now() + LIMIT)).about("waiting")?[0].input {
        return Err(none());
    }
    let mut b = [0; ANSWER_MAX];
    let (n, _) = message::receive(program, &mut b).about("the storage's program")?.ok_or_else(none)?;
    answered(&b[..n]).about("the storage's program refused the mount")
}

/// The bounding set is full again in a new user namespace; no program run here gets a capability of it.
fn no_capability() -> Result<()> {
    for c in (0..64).map(|k| CapabilitySet::from_bits_retain(1 << k)) {
        if capability_is_in_bounding_set(c).is_err() {
            break; // one the kernel does not have
        }
        remove_capability_from_bounding_set(c).about("the bounding set")?;
    }
    Ok(())
}

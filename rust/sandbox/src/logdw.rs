//! logd's socket (logd.rc: dgram+passcred 0222) as init makes it on a device, where init.rc set net.unix.max_dgram_qlen to 2400: a socket takes
//! the queue length of the network namespace it is made in, when it is made. A desktop's is often the kernel's 10, which loses a short burst of
//! lines, and the world cannot change it. So it is made in a network namespace of its own, which sets 2400 and hands it over on the standard
//! input. Writers reach it by its path from any network namespace.

use crate::bwrap::{exec, real, Args};
use crate::World;
use base::{About, Failed, Result};
use rustix::net::sockopt::set_socket_passcred;
use rustix::net::{sendmsg, SendAncillaryBuffer, SendAncillaryMessage, SendFlags};
use std::io::IoSlice;
use std::mem::MaybeUninit;
use std::os::fd::AsFd;
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::UnixDatagram;
use std::path::Path;

/// init.rc's
const QUEUE: &str = "2400";

/// DIR: the world's /dev/socket. CAP_NET_ADMIN of the sandbox's own user namespace writes its network's sysctl.
pub fn run(w: &World, dir: &Path) -> Result<()> {
    let program = w.helper("ahl");
    let dir = real(dir)?;
    let mut a = Args::new();
    a.options("--die-with-parent --unshare-all --unshare-user --disable-userns --uid 0 --gid 0 --cap-drop ALL --cap-add CAP_NET_ADMIN");
    a.ro("/usr", "/usr");
    a.system_dirs();
    a.options("--proc /proc --dev /dev");
    a.ro(&program, &program);
    a.rw(&dir, "/dev/socket"); // (libcutils compares the socket's name with its device path)
    a.add(&[&program, &"sandbox", &"logdw-inside"]);
    exec(None, a, false)
}

/// In that sandbox: the socket, handed over on the standard input.
pub fn inside() -> Result<()> {
    std::fs::write("/proc/sys/net/unix/max_dgram_qlen", QUEUE).about("net.unix.max_dgram_qlen")?;
    let at = Path::new("/dev/socket/logdw");
    let s = UnixDatagram::bind(at).about(at.display())?;
    set_socket_passcred(&s, true).about(at.display())?;
    std::fs::set_permissions(at, PermissionsExt::from_mode(0o222)).about(at.display())?;
    let fds = [s.as_fd()];
    let mut space = [MaybeUninit::uninit(); rustix::cmsg_space!(ScmRights(1))];
    let mut control = SendAncillaryBuffer::new(&mut space);
    if !control.push(SendAncillaryMessage::ScmRights(&fds)) {
        return Err(Failed::new("logdw: no room for the descriptor"));
    }
    // (the standard input: the world's end of a socket pair, start.rs)
    sendmsg(std::io::stdin().as_fd(), &[IoSlice::new(b"s")], &mut control, SendFlags::NOSIGNAL).about("logdw: handing over")?;
    Ok(())
}

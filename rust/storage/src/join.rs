//! A sandbox becomes an app's. Its zygote waits in it with nothing of any app in sight; from outside it gets the app's mounts, given as bwrap's arguments and made in
//! its order, and the app's uid. This process is in the user namespace above the sandbox' and has every right in it (user_namespaces(7)); the sandbox gets none by
//! that. Nothing here is undone where it fails: the zygote ends when this process does before its last word, and whoever started this ends the sandbox then, in which
//! nothing of the app has run.
//!
//! Arguments: --bind, --ro-bind, --bind-try, --ro-bind-try FROM TO, --ro-bind-fd FD TO, --tmpfs TO, --chmod MODE PATH as bwrap's, and
//!   --replace FROM TO     FROM in place of the mount that is at TO
//!   --keep PATH           the mount at PATH below a replaced one stays, the same one: files of it are open or mapped by their paths
//!   --uncover PATH        the mount at PATH goes
//!   --cache FROM TO PID   FROM at TO in the sandbox of the render server beside it, PID its first process
//!   --net, --net-served, --properties   for the zygote (jni/appzygote_device.c): the app has INTERNET, in the machine's network or by rust/appnet; its domain reads other properties than the sandbox showed
//!   --own NAMES           the packages whose directories the sandbox has

use crate::{connected, storage};
use base::{message, About, Failed, Result};
use rustix::fd::BorrowedFd;
use rustix::fs::{fstat, open, openat, Mode, OFlags, CWD};
use rustix::io::Errno;
use rustix::mount::{mount, move_mount, open_tree, unmount, MountFlags, MoveMountFlags, OpenTreeFlags, UnmountFlags};
use rustix::net::{connect, socket_with, socketpair, AddressFamily, SocketAddrUnix, SocketFlags, SocketType};
use rustix::process::{getegid, geteuid, kill_process, set_dumpable_behavior, waitpid, DumpableBehavior, Pid, Signal, WaitOptions};
use rustix::thread::{move_into_link_name_space, LinkNameSpaceType};
use std::ffi::{OsStr, OsString};
use std::io::{self, Read, Write};
use std::os::fd::{AsFd, OwnedFd};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::time::Duration;
use storage::{kernel, Owner};

pub struct Join<'a> {
    pub sock: &'a Path,
    pub owner: Owner,
    pub dir: &'a OsStr,
    pub own: &'a [OsString],
    pub pid: i32,
    pub zygote: i32,
    pub args: &'a [OsString],
}

/// Out of the way of what the sandbox shows, on its tmpfs; gone at the end.
const OLD: &str = "/dev/.ahl-old";
const ZYGOTE: &str = "/dev/socket/zygote";
/// So long the zygote may load its classes.
const PRELOAD: Duration = Duration::from_secs(60);

pub fn join(j: &Join) -> Result<()> {
    let steps = steps(j.args)?;
    let program_end = connected(j.sock)?;
    // by descriptors all: /proc here is another in each namespace
    let namespace = |pid: i32, name: &str| -> Result<OwnedFd> {
        let p = format!("/proc/{pid}/ns/{name}");
        open(&p, OFlags::RDONLY | OFlags::CLOEXEC, Mode::empty()).about(p)
    };
    let owner = |n: &OwnedFd| kernel::owner(n).about("the namespace's owner");
    let proc = open("/proc", OFlags::PATH | OFlags::CLOEXEC, Mode::empty()).about("/proc")?;
    let (around, inside, users) = (namespace(j.pid, "mnt")?, namespace(j.zygote, "mnt")?, namespace(j.zygote, "user")?);
    let (messages, processes) = (namespace(j.zygote, "ipc")?, namespace(j.zygote, "pid")?);
    let (around_user, inside_user) = (owner(&around)?, owner(&inside)?);
    let cache = steps.iter().find_map(|s| if let Step::Cache(pid, _, at) = s { Some((*pid, at)) } else { None });
    let cache = cache.map(|(pid, at)| Cache::begin(namespace(pid, "mnt")?, at)).transpose()?;

    // in storagemount's own namespace, where bwrap found what it mounts
    rustix::process::umask(Mode::empty());
    enter(&around_user, &around)?;
    storage(&program_end, j.owner, j.dir, j.pid, j.own)?;
    let mut trees = vec![];
    for s in &steps {
        trees.push(s.tree()?);
        if let (Step::Cache(..), Some(c), Some(t)) = (s, &cache, trees.last().and_then(Option::as_ref)) {
            c.end(t)?;
        }
    }

    enter(&inside_user, &inside)?;
    // (the latter is that of the processes made from here on)
    for (n, kind) in [(&messages, LinkNameSpaceType::InterProcessCommunication), (&processes, LinkNameSpaceType::ProcessID)] {
        move_into_link_name_space(n.as_fd(), Some(kind)).about("the sandbox' namespaces")?;
    }
    // the kernel takes a namespace's uid once: a sandbox that is an app's already ends this here, before anything of it changes
    identity(&users, &proc, j.owner)?;
    let mut zygote = Zygote::waits()?;
    // by a process in all of the sandbox' namespaces: /proc/sys has other files for whoever is in others, and what is mounted on them is found from within alone
    let pid = kernel::forked(|| mounts(&steps, &trees).map_err(|e| io::Error::other(e.text))).about("a process")?;
    went_well(pid).then_some(()).ok_or_else(|| Failed::new("the sandbox' mounts"))?;
    zygote.is(&assignment(&steps)?)
}

fn mounts(steps: &[Step], trees: &[Option<OwnedFd>]) -> Result<()> {
    let kept: Vec<OwnedFd> = steps.iter().filter_map(Step::kept).collect::<Result<_>>()?;
    let mut kept = kept.iter();
    for (s, tree) in steps.iter().zip(trees) {
        s.make(tree.as_ref(), &mut kept)?;
    }
    if steps.iter().any(|s| matches!(s, Step::Replace(..))) {
        unmount(OLD, UnmountFlags::DETACH).about(OLD)?;
        std::fs::remove_dir(OLD).about(OLD)?;
    }
    Ok(())
}

/// What the zygote is told (struct assignment in jni/appzygote_device.c).
fn assignment(steps: &[Step]) -> Result<Vec<u8>> {
    let own = steps.iter().find_map(|s| if let Step::Own(n) = s { Some(n.as_encoded_bytes()) } else { None }).ok_or_else(|| Failed::new("--own is missing"))?;
    let has = |wanted: fn(&Step) -> bool| u32::from(steps.iter().any(wanted));
    let net = steps.iter().find_map(|s| if let Step::Net(n) = s { Some(*n) } else { None }).unwrap_or(0);
    let mut m = b"AHL1".to_vec();
    for n in [net, has(|s| matches!(s, Step::Properties)), own.len() as u32 + 1] {
        m.extend(n.to_ne_bytes());
    }
    m.extend(own);
    m.push(0);
    Ok(m)
}

/// The zygote on its first connection, which is this one: it says a byte when its preload is done and it waits, and one when it is the app's.
struct Zygote(UnixStream);

impl Zygote {
    fn waits() -> Result<Zygote> {
        let s = socket_with(AddressFamily::UNIX, SocketType::STREAM, SocketFlags::CLOEXEC, None).about(ZYGOTE)?;
        connect(&s, &SocketAddrUnix::new(ZYGOTE).about(ZYGOTE)?).about(ZYGOTE)?;
        let mut z = Zygote(s.into());
        z.0.set_read_timeout(Some(PRELOAD)).about(ZYGOTE)?;
        z.says(b'r')?;
        Ok(z)
    }
    fn is(&mut self, assignment: &[u8]) -> Result<()> {
        self.0.write_all(assignment).about(ZYGOTE)?;
        self.says(b'k')
    }
    fn says(&mut self, what: u8) -> Result<()> {
        let mut b = [0];
        self.0.read_exact(&mut b).about("the zygote")?;
        (b[0] == what).then_some(()).ok_or_else(|| Failed::new("the zygote is an app's already"))
    }
}

fn enter(user: &OwnedFd, mounts: &OwnedFd) -> Result<()> {
    move_into_link_name_space(user.as_fd(), Some(LinkNameSpaceType::User)).about("the user namespace")?;
    move_into_link_name_space(mounts.as_fd(), Some(LinkNameSpaceType::Mount)).about("the mount namespace")
}

enum Step {
    Bind {
        from: PathBuf,
        to: PathBuf,
        read_only: bool,
        only_if_there: bool,
    },
    BindFd {
        fd: i32,
        to: PathBuf,
    },
    Tmpfs(PathBuf),
    Chmod(u32, PathBuf),
    Replace(PathBuf, PathBuf),
    Keep(PathBuf),
    Uncover(PathBuf),
    /// how the app has the internet: struct assignment's number
    Net(u32),
    Properties,
    Cache(i32, PathBuf, PathBuf),
    Own(OsString),
}

fn steps(args: &[OsString]) -> Result<Vec<Step>> {
    let mut args = args.iter();
    let mut all = vec![];
    while let Some(option) = args.next() {
        let option = option.to_str().unwrap_or("");
        let mut next = || args.next().ok_or_else(|| Failed::new(format!("{option}: not all of its values")));
        let mut path = || next().map(PathBuf::from);
        all.push(match option {
            "--bind" | "--ro-bind" | "--bind-try" | "--ro-bind-try" => {
                Step::Bind { from: path()?, to: path()?, read_only: option.starts_with("--ro"), only_if_there: option.ends_with("-try") }
            }
            "--tmpfs" => Step::Tmpfs(path()?),
            "--replace" => Step::Replace(path()?, path()?),
            "--keep" => Step::Keep(path()?),
            "--uncover" => Step::Uncover(path()?),
            "--net" => Step::Net(1),
            "--net-served" => Step::Net(2),
            "--properties" => Step::Properties,
            "--cache" => {
                let (from, to) = (next()?.into(), next()?.into());
                let pid = next()?.to_str().and_then(|s| s.parse().ok()).filter(|n: &i32| *n > 1);
                Step::Cache(pid.ok_or_else(|| Failed::new("--cache: no number"))?, from, to)
            }
            "--own" => Step::Own(next()?.clone()),
            "--ro-bind-fd" => {
                let fd = next()?.to_str().and_then(|s| s.parse().ok()).filter(|fd: &i32| *fd > 2);
                Step::BindFd { fd: fd.ok_or_else(|| Failed::new("--ro-bind-fd: no number"))?, to: next()?.into() }
            }
            "--chmod" => {
                let mode = next()?.to_str().and_then(|s| u32::from_str_radix(s, 8).ok());
                Step::Chmod(mode.ok_or_else(|| Failed::new("--chmod: no mode"))?, next()?.into())
            }
            o => return Err(Failed::new(format!("{o:?}: nothing a sandbox that is there can get"))),
        });
    }
    Ok(all)
}

fn copy(from: &Path, read_only: bool) -> io::Result<OwnedFd> {
    let tree = open_tree(CWD, from, OpenTreeFlags::OPEN_TREE_CLONE | OpenTreeFlags::OPEN_TREE_CLOEXEC | OpenTreeFlags::AT_RECURSIVE)?;
    kernel::restrict(&tree, read_only)?;
    Ok(tree)
}

fn put(tree: impl AsFd, to: &Path) -> Result<()> {
    move_mount(tree, "", CWD, to, MoveMountFlags::MOVE_MOUNT_F_EMPTY_PATH).about(to.display())
}

/// What a mount is put on, as bwrap makes it.
fn place(to: &Path, directory: bool) -> Result<()> {
    let up = to.parent().unwrap_or(to);
    std::fs::DirBuilder::new().recursive(true).create(up).about(up.display())?;
    match to.symlink_metadata() {
        Ok(_) => Ok(()),
        Err(_) if directory => std::fs::create_dir(to).about(to.display()),
        Err(_) => open(to, OFlags::WRONLY | OFlags::CREATE | OFlags::EXCL | OFlags::CLOEXEC, Mode::from_raw_mode(0o444)).map(drop).about(to.display()),
    }
}

impl Step {
    /// What it mounts, taken where it is.
    fn tree(&self) -> Result<Option<OwnedFd>> {
        let some = |t: io::Result<OwnedFd>, from: &Path| t.map(Some).about(from.display());
        match self {
            Step::Bind { from, read_only, only_if_there, .. } => match copy(from, *read_only) {
                Err(e) if *only_if_there && e.kind() == io::ErrorKind::NotFound => Ok(None),
                t => some(t, from),
            },
            Step::Replace(from, _) | Step::Cache(_, from, _) => some(copy(from, false), from),
            Step::BindFd { fd, .. } => {
                // (its mount is of another namespace: by its path, which has to lead to the same directory)
                let link = format!("/proc/self/fd/{fd}");
                let from = std::fs::read_link(&link).about(&link)?;
                let tree = copy(&from, true).about(from.display())?;
                let (is, wanted) = (fstat(&tree).about(from.display())?, rustix::fs::stat(&link).about(&link)?);
                match (is.st_dev, is.st_ino) == (wanted.st_dev, wanted.st_ino) {
                    true => Ok(Some(tree)),
                    false => Err(Failed::new(format!("{} is another one meanwhile", from.display()))),
                }
            }
            _ => Ok(None),
        }
    }

    fn kept(&self) -> Option<Result<OwnedFd>> {
        let Step::Keep(at) = self else { return None };
        Some(open_tree(CWD, at, OpenTreeFlags::OPEN_TREE_CLOEXEC).about(at.display()))
    }

    fn make<'a>(&self, tree: Option<&OwnedFd>, kept: &mut impl Iterator<Item = &'a OwnedFd>) -> Result<()> {
        match (self, tree) {
            (Step::Bind { to, .. } | Step::BindFd { to, .. }, Some(t)) => {
                let s = fstat(t).about(to.display())?;
                place(to, rustix::fs::FileType::from_raw_mode(s.st_mode).is_dir())?;
                put(t, to)
            }
            (Step::Replace(_, to), Some(t)) => {
                place(Path::new(OLD), true)?;
                move_mount(CWD, to, CWD, OLD, MoveMountFlags::empty()).about(OLD)?;
                put(t, to)
            }
            (Step::Keep(at), _) => {
                place(at, true)?;
                put(kept.next().ok_or_else(|| Failed::new("--keep"))?, at)
            }
            (Step::Uncover(at), _) => unmount(at, UnmountFlags::DETACH).about(at.display()),
            (Step::Tmpfs(to), _) => {
                place(to, true)?;
                mount("tmpfs", to, "tmpfs", MountFlags::NOSUID | MountFlags::NODEV, c"mode=0755").about(to.display())
            }
            (Step::Chmod(mode, path), _) => rustix::fs::chmod(path, Mode::from_raw_mode(*mode)).about(path.display()),
            _ => Ok(()),
        }
    }
}

/// A process of this program's for a while, and this one's end of the socket between them. Neither has the other's end: each hears when the other ends.
struct Beside {
    end: OwnedFd,
    pid: i32,
}

impl Beside {
    fn runs(run: impl FnOnce(&OwnedFd) -> io::Result<()>) -> Result<Beside> {
        let (end, its) = socketpair(AddressFamily::UNIX, SocketType::SEQPACKET, SocketFlags::CLOEXEC, None).about("a socket")?;
        let mut mine = Some(end);
        let pid = kernel::forked(|| {
            drop(mine.take()); // (the copy the new process has)
            run(&its)
        })
        .about("a process")?;
        mine.map(|end| Beside { end, pid }).ok_or_else(|| Failed::new("a process"))
    }
    fn went_well(&self) -> bool {
        went_well(self.pid)
    }
}
fn told(by: &OwnedFd) -> io::Result<Vec<OwnedFd>> {
    let got = message::receive(by, &mut [0; 1])?;
    got.map(|(_, fds)| fds).ok_or_else(|| io::Error::new(io::ErrorKind::UnexpectedEof, "the other process ended"))
}
fn tell(whom: &OwnedFd) -> io::Result<()> {
    message::send(whom, b"x", &[])
}
fn went_well(pid: i32) -> bool {
    Pid::from_raw(pid).is_some_and(|p| waitpid(Some(p), WaitOptions::empty()).is_ok_and(|r| r.is_some_and(|(_, s)| s.exit_status() == Some(0))))
}

/// The two user namespaces of a sandbox as bwrap makes them with --disable-userns: the outer one, whose root this user is and below which there can be one more,
/// and that one, whose uid is still to be said.
pub fn users() -> Result<[OwnedFd; 2]> {
    let (u, g) = (geteuid().as_raw(), getegid().as_raw());
    let it = Beside::runs(|there| {
        kernel::own_user_namespace()?;
        std::fs::write("/proc/self/uid_map", format!("0 {u} 1"))?;
        std::fs::write("/proc/self/gid_map", format!("0 {g} 1"))?;
        std::fs::write("/proc/sys/user/max_user_namespaces", "1")?;
        tell(there)?;
        told(there)?;
        kernel::own_user_namespace()?;
        tell(there)?;
        told(there).map(drop)
    })?;
    let next = || {
        told(&it.end).about("the sandbox' user namespaces")?;
        let p = format!("/proc/{}/ns/user", it.pid);
        let fd = open(&p, OFlags::RDONLY | OFlags::CLOEXEC, Mode::empty()).about(p)?;
        tell(&it.end).about("the sandbox' user namespaces")?;
        Ok(fd)
    };
    let both = [next()?, next()?];
    it.went_well().then_some(both).ok_or_else(|| Failed::new("the sandbox' user namespaces"))
}

/// The uid of the inner namespace. Its processes are not dumpable, so their maps are closed: a process of this program's goes in for a moment.
fn identity(users: &OwnedFd, proc: &OwnedFd, owner: Owner) -> Result<()> {
    // (the system's packages: AID_SYSTEM)
    let uid = if let Owner::App(uid) = owner { uid } else { 1000 };
    let it = Beside::runs(|there| {
        move_into_link_name_space(users.as_fd(), Some(LinkNameSpaceType::User))?;
        set_dumpable_behavior(DumpableBehavior::Dumpable)?;
        tell(there)?;
        told(there).map(drop)
    })?;
    let written = told(&it.end).about("the app's uid").and_then(|_| {
        for map in ["uid_map", "gid_map"] {
            let fd = openat(proc, format!("{}/{map}", it.pid), OFlags::WRONLY | OFlags::CLOEXEC, Mode::empty()).about(map)?;
            Write::write_all(&mut std::fs::File::from(fd), format!("{uid} 0 1").as_bytes()).about(map)?;
        }
        Ok(())
    });
    if let Some(p) = Pid::from_raw(it.pid) {
        let _ = kill_process(p, Signal::KILL);
        let _ = waitpid(Some(p), WaitOptions::empty());
    }
    written
}

/// The process in the render server's sandbox that puts its app's cache there: that sandbox is beside the app's, neither has a right in the other.
struct Cache(Beside);

impl Cache {
    fn begin(server: OwnedFd, at: &Path) -> Result<Cache> {
        let user = kernel::owner(&server).about("the render server's sandbox")?;
        let it = Beside::runs(|from| {
            let tree = told(from)?.pop().ok_or(Errno::BADF)?;
            let done = enter(&user, &server).and_then(|()| put(&tree, at));
            done.map_err(|e| io::Error::other(e.text))
        });
        it.map(Cache)
    }
    fn end(&self, tree: &OwnedFd) -> Result<()> {
        let fd: BorrowedFd = tree.as_fd();
        message::send(&self.0.end, b"x", &[fd]).about("the render server's cache")?;
        self.0.went_well().then_some(()).ok_or_else(|| Failed::new("the render server's cache"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn arguments() {
        let read = |a: &str| steps(&a.split(' ').map(OsString::from).collect::<Vec<_>>());
        let all = read("--replace /r /data --keep /data/app --ro-bind-try /a /b --bind /a /b --ro-bind-fd 7 /c --tmpfs /d --chmod 0111 /d --own a").unwrap();
        assert!(
            matches!(&all[2], Step::Bind { read_only: true, only_if_there: true, .. })
                && matches!(&all[3], Step::Bind { read_only: false, only_if_there: false, .. })
        );
        assert!(matches!(&all[6], Step::Chmod(0o111, _)) && matches!(&all[4], Step::BindFd { fd: 7, .. }));
        assert_eq!(assignment(&all).unwrap(), [&b"AHL1"[..], &0u32.to_ne_bytes(), &0u32.to_ne_bytes(), &2u32.to_ne_bytes(), b"a\0"].concat());
        let more = read("--uncover /proc/a --net --properties --own a").unwrap();
        assert_eq!(assignment(&more).unwrap()[4..12], [1u32.to_ne_bytes(), 1u32.to_ne_bytes()].concat());
        assert_eq!(assignment(&read("--net-served --own a").unwrap()).unwrap()[4..8], 2u32.to_ne_bytes());
        assert!(assignment(&read("--net").unwrap()).is_err());
        for wrong in ["--bind /a", "--uid 5", "--ro-bind-fd 1 /a", "--chmod 9 /a", "--dev-bind /a /b"] {
            assert!(read(wrong).is_err(), "{wrong}");
        }
    }
}

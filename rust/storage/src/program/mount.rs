//! One mount: what its kernel side knows by this program's numbers, and what those are to MediaProvider.
//!
//! Node numbers and file handles are this program's own: MediaProvider's are addresses in its memory, gone when it starts anew. Then a path is
//! looked up again (ESTALE makes the kernel do so); an open file goes on, its data are the lower file's, whose descriptor MediaProvider's answer
//! brought.

use crate::fuse::{attributes_changed, out_header, Name};
use crate::names::Kind;
use crate::proc;
use rustix::fs::{fstat, Stat};
use rustix::io::{writev, Errno};
use std::collections::HashMap;
use std::io::IoSlice;
use std::os::fd::OwnedFd;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering::SeqCst};
use std::sync::Arc;
use storage::Owner;

/// The program's end of a mount, which the threads for the files' data have too.
pub struct Device {
    pub fd: OwnedFd,
    /// how many of the mount's requests these threads have
    pub busy: AtomicU32,
    /// no more of its requests are read until one of them is done
    pub paused: AtomicBool,
}

impl Device {
    pub fn new(fd: OwnedFd) -> Device {
        Device { fd, busy: AtomicU32::new(0), paused: AtomicBool::new(false) }
    }

    // (an error of these writes: the call has ended meanwhile, or the mount has)
    pub fn answer(&self, unique: u64, body: &[u8]) {
        let _ = writev(&self.fd, &[IoSlice::new(&out_header(unique, 0, body.len())), IoSlice::new(body)]);
    }
    pub fn refuse(&self, unique: u64, e: Errno) {
        let _ = rustix::io::write(&self.fd, &out_header(unique, -e.raw_os_error(), 0));
    }
    pub fn attributes_changed(&self, node: u64) {
        let _ = rustix::io::write(&self.fd, &attributes_changed(node));
    }
    /// One of its requests is done; whether the main thread has to be told, which waits for that.
    pub fn done(&self) -> bool {
        self.busy.fetch_sub(1, SeqCst);
        self.paused.load(SeqCst)
    }
}

/// What a node is to MediaProvider, while the session goes on in which it was named.
struct Below {
    far: u64,
    /// how often MediaProvider named it
    count: u64,
    /// MediaProvider's number of the directory it is in, and its name there
    entry: (u64, Name),
}

pub struct Node {
    pub kind: Kind,
    /// how often the kernel knows it
    known: u64,
    below: Option<Below>,
    /// its name is gone or another file's by now, which the kernel does not know
    stale: bool,
    /// whether other mounts changed the file an odd number of times (Mount::changed_elsewhere)
    pub nudged: bool,
    /// the lower file its attributes are of
    pub inode: u64,
    /// its open files
    handles: Vec<u64>,
}

pub struct Handle {
    /// MediaProvider's number; none: its session has ended
    pub far: Option<u64>,
    pub node: Option<u64>,
    /// who opened it
    pub uid: u32,
    /// the lower file; none: MediaProvider changes what is read
    pub file: Option<Arc<OwnedFd>>,
    pub directory: bool,
}

/// The process whose sandbox a mount is.
pub struct Sandbox {
    pub pid: i32,
    pub pidfd: OwnedFd,
}

impl Sandbox {
    pub fn lives(&self) -> bool {
        !proc::gone(&self.pidfd)
    }
}

pub struct Mount {
    pub device: Arc<Device>,
    pub owner: Owner,
    /// none: of another pid namespace, whose numbers mean nothing here (a shell started outside the world)
    pub sandbox: Option<Sandbox>,
    /// the packages with directories of their own
    pub own: Vec<Vec<u8>>,
    /// its calls under way
    pub waits: usize,
    pub handles: HashMap<u64, Handle>,
    nodes: HashMap<u64, Node>,
    by_far: HashMap<u64, u64>,
    by_entry: HashMap<(u64, Name), Vec<u64>>,
}

/// What MediaProvider gets back: its number, and how often.
pub type Forgotten = Option<(u64, u64)>;

impl Mount {
    pub fn new(device: OwnedFd, owner: Owner, sandbox: Option<Sandbox>, own: Vec<Vec<u8>>) -> Mount {
        let (device, handles, nodes) = (Arc::new(Device::new(device)), HashMap::new(), HashMap::new());
        Mount { device, owner, sandbox, own, waits: 0, handles, nodes, by_far: HashMap::new(), by_entry: HashMap::new() }
    }

    pub fn nodes(&self) -> usize {
        self.nodes.len()
    }
    pub fn node(&self, id: u64) -> Option<&Node> {
        self.nodes.get(&id)
    }
    pub fn node_mut(&mut self, id: u64) -> Option<&mut Node> {
        self.nodes.get_mut(&id)
    }
    /// MediaProvider's number of a node, if it still means anything; BY_NAME: by its name, which may be gone.
    pub fn far(&self, id: u64, by_name: bool) -> Option<u64> {
        self.nodes.get(&id).filter(|n| !(by_name && n.stale)).and_then(|n| n.below.as_ref()).map(|b| b.far)
    }

    /// The node of MediaProvider's number FAR, which it has named once more, as NAME in the directory UP; NEW: the number if it is a new one.
    pub fn entered(&mut self, far: u64, kind: Kind, up: u64, name: &Name, new: u64) -> u64 {
        let id = *self.by_far.entry(far).or_insert(new);
        let n = self.nodes.entry(id).or_insert_with(|| {
            self.by_entry.entry((up, name.clone())).or_default().push(id);
            let below = Some(Below { far, count: 0, entry: (up, name.clone()) });
            Node { kind, known: 0, below, stale: false, nudged: false, inode: 0, handles: vec![] }
        });
        (n.kind, n.stale) = (kind, false);
        n.known += 1;
        if let Some(b) = &mut n.below {
            b.count += 1;
        }
        self.rename(id, up, name);
        id
    }

    fn rename(&mut self, id: u64, up: u64, name: &Name) {
        let Some(b) = self.nodes.get_mut(&id).and_then(|n| n.below.as_mut()) else { return };
        if b.entry.0 == up && b.entry.1 == *name {
            return;
        }
        let old = std::mem::replace(&mut b.entry, (up, name.clone()));
        self.unname(id, &old);
        self.by_entry.entry((up, name.clone())).or_default().push(id);
    }

    fn unname(&mut self, id: u64, entry: &(u64, Name)) {
        if let Some(ids) = self.by_entry.get_mut(entry) {
            ids.retain(|i| *i != id);
            if ids.is_empty() {
                self.by_entry.remove(entry);
            }
        }
    }

    /// This mount's kernel has moved an entry.
    pub fn moved(&mut self, from: &(u64, Name), up: u64, name: &Name) {
        for id in self.by_entry.get(from).cloned().unwrap_or_default() {
            self.rename(id, up, name);
        }
    }

    /// The entry is gone, or another file's now: the kernel asks again for what it knows of that number, and is then told to look the name up
    /// (ESTALE). FUSE's own word for it (INVAL_ENTRY) waits for a directory a caller of ours may hold while it waits for us, and any that drops a
    /// name above the mounts within (INC_EPOCH drops all) unmounts those.
    pub fn entry_gone(&mut self, entry: &(u64, Name)) {
        for id in self.by_entry.get(entry).into_iter().flatten() {
            if let Some(n) = self.nodes.get_mut(id) {
                n.stale = true;
                self.device.attributes_changed(*id);
            }
        }
    }

    /// MediaProvider says that the attributes are others.
    pub fn attributes_changed(&self, far: u64) {
        if let Some(id) = self.by_far.get(&far) {
            self.device.attributes_changed(*id);
        }
    }

    /// The file was changed at another mount: the page cache of this one has it as it was. Told before the change is answered, the kernel asks for the
    /// attributes at the next read, and drops the pages in the reader's own call when the time of change is another (pages dropped from here would
    /// wait for a read that waits for us). The file's time may be the same for some ms: a nanosecond more or less tells (nudged).
    pub fn changed_elsewhere(&mut self, far: u64) {
        let Some(id) = self.by_far.get(&far) else { return };
        if let Some(n) = self.nodes.get_mut(id) {
            n.nudged = !n.nudged;
            self.device.attributes_changed(*id);
        }
    }

    /// The kernel gives a number back COUNT times.
    pub fn forget(&mut self, id: u64, count: u64) -> Forgotten {
        let n = self.nodes.get_mut(&id)?;
        n.known = n.known.saturating_sub(count);
        if n.known > 0 {
            return None;
        }
        let b = self.nodes.remove(&id)?.below?;
        self.by_far.remove(&b.far);
        self.unname(id, &b.entry);
        Some((b.far, b.count))
    }

    pub fn open(&mut self, id: u64, handle: Handle) {
        if let Some(n) = handle.node.and_then(|n| self.nodes.get_mut(&n)) {
            n.handles.push(id);
        }
        self.handles.insert(id, handle);
    }

    pub fn close(&mut self, id: u64) -> Option<Handle> {
        let h = self.handles.remove(&id)?;
        if let Some(n) = h.node.and_then(|n| self.nodes.get_mut(&n)) {
            n.handles.retain(|x| *x != id);
        }
        Some(h)
    }

    /// The open files of a node.
    pub fn opened(&self, node: u64) -> impl Iterator<Item = &Handle> {
        self.nodes.get(&node).into_iter().flat_map(|n| &n.handles).filter_map(|h| self.handles.get(h))
    }

    /// The lower file of a node that is open: MediaProvider started anew, or the name is gone, and the file is still there.
    pub fn open_file(&self, node: u64) -> Option<Stat> {
        self.opened(node).find_map(|h| fstat(h.file.as_ref()?).ok())
    }

    /// The lower file FILE, if it is the one the node's attributes are of (and not what MediaProvider made of it).
    pub fn is_lower(&self, node: Option<u64>, file: &OwnedFd) -> Option<Stat> {
        let inode = self.nodes.get(&node?)?.inode;
        fstat(file).ok().filter(|s| s.st_ino == inode)
    }

    /// MediaProvider's session has ended: its numbers mean nothing any more.
    pub fn session_ended(&mut self) {
        self.by_far.clear();
        self.by_entry.clear();
        self.nodes.values_mut().for_each(|n| n.below = None);
        self.handles.values_mut().for_each(|h| h.far = None);
    }

    /// The mount has ended: all MediaProvider gets back.
    pub fn forgotten(&self) -> impl Iterator<Item = (u64, u64)> + '_ {
        self.nodes.values().filter_map(|n| n.below.as_ref()).map(|b| (b.far, b.count))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn mount() -> Mount {
        Mount::new(std::fs::File::options().write(true).open("/dev/null").unwrap().into(), Owner::App(10101), None, vec![])
    }
    fn name(n: &str) -> Name {
        n.as_bytes().into()
    }

    #[test]
    fn numbers_are_given_back() {
        let mut m = mount();
        assert_eq!(m.entered(0x500, Kind::Plain, 1, &name("a"), 17), 17);
        assert_eq!(m.entered(0x500, Kind::Plain, 1, &name("a"), 18), 17);
        assert_eq!((m.far(17, true), m.nodes()), (Some(0x500), 1));
        assert_eq!(m.forget(17, 1), None);
        assert_eq!(m.forget(99, 1), None);
        assert_eq!(m.forget(17, u64::MAX), Some((0x500, 2)));
        assert!(m.nodes() == 0 && m.by_far.is_empty() && m.by_entry.is_empty());
    }

    #[test]
    fn a_name_that_is_gone_or_moved() {
        let mut m = mount();
        m.entered(0x500, Kind::Plain, 1, &name("a"), 17);
        m.entry_gone(&(1, name("a")));
        assert_eq!((m.far(17, true), m.far(17, false)), (None, Some(0x500)));
        // another file has the name now, beside the old one that is still known
        assert_eq!(m.entered(0x600, Kind::Plain, 1, &name("a"), 18), 18);
        assert_eq!(m.far(18, true), Some(0x600));
        m.moved(&(1, name("a")), 2, &name("b"));
        assert!(m.by_entry.keys().eq([&(2, name("b"))]));
        assert_eq!(m.entered(0x500, Kind::Plain, 3, &name("c"), 19), 17);
        assert_eq!(m.far(17, true), Some(0x500));
        m.entry_gone(&(2, name("b")));
        assert_eq!((m.far(17, true), m.far(18, true)), (Some(0x500), None));
    }

    #[test]
    fn the_sessions_end() {
        let mut m = mount();
        m.entered(0x500, Kind::Plain, 1, &name("a"), 17);
        let file: OwnedFd = std::fs::File::open("/proc/self/exe").unwrap().into();
        let inode = fstat(&file).unwrap().st_ino;
        m.open(30, Handle { far: Some(5), node: Some(17), uid: 1, file: Some(Arc::new(file)), directory: false });
        let file = m.handles[&30].file.clone().unwrap();
        assert!(m.is_lower(Some(17), &file).is_none() && m.is_lower(None, &file).is_none());
        m.node_mut(17).unwrap().inode = inode;
        assert!(m.is_lower(Some(17), &file).is_some());
        assert_eq!(m.forgotten().collect::<Vec<_>>(), [(0x500, 1)]);
        m.session_ended();
        assert!(
            m.far(17, false).is_none() && m.handles[&30].far.is_none() && m.open_file(17).is_some_and(|s| s.st_ino == inode) && m.forgotten().next().is_none()
        );
        // the new session's number, though it is the same, is another node's
        assert_eq!(m.entered(0x500, Kind::Plain, 1, &name("a"), 40), 40);
        assert!(m.close(30).is_some() && m.close(30).is_none() && m.opened(17).next().is_none());
        assert_eq!(m.forget(17, 1), None);
        assert_eq!(m.far(40, true), Some(0x500));
    }
}

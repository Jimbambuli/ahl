//! The data of open files, by their lower files' descriptors. A disk may take its time, so threads of their own do this work; they have a
//! file and a mount's device and know nothing else. One mount has at most MOUNT_JOBS of them, whatever its app does.

use crate::fuse::{Data, DATA_MAX, WRITTEN};
use crate::mount::Device;
use base::inbox::Post;
use base::{About, Result};
use rustix::fs::{fallocate, fdatasync, fsync, FallocateFlags};
use rustix::io::{pread, preadv2, pwrite, Errno, ReadWriteFlags};
use std::io::IoSliceMut;
use std::os::fd::OwnedFd;
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Arc, Mutex};

const THREADS: usize = 8;
const SMALL: usize = 16 << 10;
pub const MOUNT_JOBS: u32 = 4;

pub struct Job {
    pub mount: u64,
    pub node: Option<u64>,
    pub device: Arc<Device>,
    pub file: Arc<OwnedFd>,
    pub unique: u64,
    pub data: Data,
    /// the message with a write's bytes, else empty
    pub message: Vec<u8>,
}

/// What the main thread has to do for one that is done.
pub enum Done {
    /// The file has other content: the other mounts are told before the caller is answered.
    Changed { mount: u64, node: Option<u64>, device: Arc<Device>, unique: u64, answer: std::result::Result<Vec<u8>, Errno>, message: Vec<u8> },
    /// The mount's requests may be read again.
    Free { mount: u64 },
}

/// A small read whose bytes are in the page cache: done at once, which takes less than to wake a thread.
pub fn cached(file: &OwnedFd, data: Data) -> Option<Vec<u8>> {
    let Data::Read { offset, size: size @ ..=SMALL } = data else { return None };
    let mut b = vec![0; size];
    // (fewer bytes: the file's end, or the rest is not in the cache)
    let n = preadv2(file, &mut [IoSliceMut::new(&mut b)], offset, ReadWriteFlags::NOWAIT).ok()?;
    (n == size).then_some(b)
}

pub struct Threads {
    jobs: Sender<Job>,
}

impl Threads {
    pub fn start(done: &Post<Done>) -> Result<Threads> {
        let (jobs, queue) = channel();
        let queue = Arc::new(Mutex::new(queue));
        for _ in 0..THREADS {
            let (queue, done) = (queue.clone(), done.clone());
            std::thread::Builder::new().name("data".into()).stack_size(128 << 10).spawn(move || work(&queue, &done)).about("a thread")?;
        }
        Ok(Threads { jobs })
    }

    pub fn give(&self, job: Job) {
        job.device.busy.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        // (they end with the program alone)
        let _ = self.jobs.send(job);
    }
}

fn work(queue: &Mutex<Receiver<Job>>, done: &Post<Done>) {
    let mut out = vec![0; DATA_MAX];
    loop {
        let Some(job) = queue.lock().ok().and_then(|q| q.recv().ok()) else { return };
        let (mount, device) = (job.mount, job.device.clone());
        match job.data {
            Data::Read { offset, size } => match pread(&job.file, &mut out[..size.min(DATA_MAX)], offset) {
                Ok(n) => device.answer(job.unique, &out[..n]),
                Err(e) => device.refuse(job.unique, e),
            },
            Data::Sync { data_only } => match if data_only { fdatasync(&job.file) } else { fsync(&job.file) } {
                Ok(()) => device.answer(job.unique, &[]),
                Err(e) => device.refuse(job.unique, e),
            },
            Data::Write { offset, size } => {
                let bytes = job.message.get(WRITTEN..WRITTEN + size).unwrap_or_default();
                // struct fuse_write_out
                let answer = pwrite(&job.file, bytes, offset).map(|n| [n as u32, 0].iter().flat_map(|x| x.to_ne_bytes()).collect());
                changed(job, answer, done);
            }
            Data::Allocate { mode, offset, length } => {
                let answer = fallocate(&job.file, FallocateFlags::from_bits_retain(mode), offset, length).map(|()| vec![]);
                changed(job, answer, done);
            }
            Data::Seek { .. } => device.refuse(job.unique, Errno::NOSYS), // the main thread's, which waits for no disk
        }
        if device.done() {
            done.send(Done::Free { mount });
        }
    }
}

fn changed(job: Job, answer: std::result::Result<Vec<u8>, Errno>, done: &Post<Done>) {
    done.send(Done::Changed { mount: job.mount, node: job.node, device: job.device, unique: job.unique, answer, message: job.message });
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fuse::get32;
    use base::inbox::inbox;
    use base::wait;
    use std::os::fd::AsFd;

    /// A device whose answers come out of a pipe, and a file with "0123456789".
    fn both() -> (Arc<Device>, OwnedFd, Arc<OwnedFd>, std::path::PathBuf) {
        let (answers, device) = rustix::pipe::pipe().unwrap();
        let path = std::env::temp_dir().join(format!("ahl-data-{}-{:?}", std::process::id(), std::thread::current().id()));
        std::fs::write(&path, "0123456789").unwrap();
        let file = std::fs::File::options().read(true).write(true).open(&path).unwrap();
        (Arc::new(Device::new(device)), answers, Arc::new(file.into()), path)
    }

    #[test]
    fn a_small_read_at_once() {
        let (_, _, file, path) = both();
        let read = |offset, size| cached(&file, Data::Read { offset, size });
        // (a file system that cannot say what is cached: none, never something wrong)
        assert!(read(2, 3).is_none_or(|b| b == b"234"));
        assert!(read(8, 5).is_none() && read(0, SMALL + 1).is_none() && cached(&file, Data::Sync { data_only: true }).is_none());
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn a_write_is_answered_by_the_main_thread() {
        let (device, answers, file, path) = both();
        let (post, done) = inbox().unwrap();
        let threads = Threads::start(&post).unwrap();
        let job = |unique, data, message| Job { mount: 7, node: Some(9), device: device.clone(), file: file.clone(), unique, data, message };
        device.paused.store(true, std::sync::atomic::Ordering::SeqCst);
        threads.give(job(1, Data::Write { offset: 3, size: 2 }, [&[0; WRITTEN][..], b"xy"].concat()));
        let mut all = vec![];
        while all.len() < 2 {
            wait::any(&[done.as_fd()], None).unwrap();
            all.extend(done.take());
        }
        assert!(matches!(&all[0], Done::Changed { mount: 7, node: Some(9), unique: 1, answer: Ok(b), .. } if b[..] == [2, 0, 0, 0, 0, 0, 0, 0]));
        assert!(matches!(&all[1], Done::Free { mount: 7 }) && device.busy.load(std::sync::atomic::Ordering::SeqCst) == 0);
        // a read is answered by the thread itself
        threads.give(job(2, Data::Read { offset: 0, size: 100 }, vec![]));
        let mut b = [0; 100];
        let n = rustix::io::read(&answers, &mut b[..]).unwrap();
        assert_eq!((n, get32(&b, 0), &b[16..n]), (26, 26, &b"012xy56789"[..]));
        std::fs::remove_file(path).unwrap();
    }
}

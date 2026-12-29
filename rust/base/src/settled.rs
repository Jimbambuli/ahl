//! A package's files while they are replaced.

use crate::wait;
use std::os::fd::AsFd;
use std::os::unix::fs::MetadataExt;
use std::os::unix::net::UnixStream;
use std::path::Path;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

/// Waits until the package manager is done with the files of TREE: none is new any more; 2 minutes at most.
pub fn settled(tree: &Path, stop: Option<&UnixStream>) {
    for _ in 0..120 {
        let limit = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |t| t.as_secs() as i64) - 5;
        if !newer(tree, limit) {
            return;
        }
        let end = Instant::now() + Duration::from_secs(1);
        match stop {
            Some(s) if wait::any(&[s.as_fd()], Some(end)).is_ok_and(|r| r[0].input) => return,
            Some(_) => {}
            None => std::thread::sleep(Duration::from_secs(1)),
        }
    }
}

/// Has something in DIR, or itself, changed after LIMIT? No link is followed.
fn newer(path: &Path, limit: i64) -> bool {
    let Ok(m) = path.symlink_metadata() else { return false };
    m.ctime() > limit || (m.is_dir() && std::fs::read_dir(path).is_ok_and(|mut d| d.any(|e| e.is_ok_and(|e| newer(&e.path(), limit)))))
}

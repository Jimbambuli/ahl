//! What another thread has for the one that waits: a library that has its own loop (D-Bus, a sound server's callbacks) runs in a thread
//! and hands on values, never the state. The inbox is a descriptor like the others the main thread waits for (wait::any).

use rustix::event::{eventfd, EventfdFlags};
use std::io;
use std::os::fd::{AsFd, BorrowedFd, OwnedFd};
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::Arc;

pub struct Inbox<T> {
    values: Receiver<T>,
    wake: Arc<OwnedFd>,
}

pub struct Post<T> {
    values: Sender<T>,
    wake: Arc<OwnedFd>,
}

pub fn inbox<T>() -> io::Result<(Post<T>, Inbox<T>)> {
    let wake = Arc::new(eventfd(0, EventfdFlags::CLOEXEC | EventfdFlags::NONBLOCK)?);
    let (post, values) = channel();
    Ok((Post { values: post, wake: wake.clone() }, Inbox { values, wake }))
}

impl<T> Clone for Post<T> {
    fn clone(&self) -> Self {
        Post { values: self.values.clone(), wake: self.wake.clone() }
    }
}

impl<T> Post<T> {
    /// false: nobody takes it any more, the thread may end.
    pub fn send(&self, value: T) -> bool {
        self.values.send(value).is_ok() && rustix::io::write(&*self.wake, &1u64.to_ne_bytes()).is_ok()
    }
}

impl<T> Inbox<T> {
    /// All that is there, without waiting.
    pub fn take(&self) -> Vec<T> {
        // (the count first: a value that comes meanwhile wakes again)
        let _ = rustix::io::read(&*self.wake, &mut [0u8; 8]);
        self.values.try_iter().collect()
    }
}

impl<T> AsFd for Inbox<T> {
    fn as_fd(&self) -> BorrowedFd<'_> {
        self.wake.as_fd()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{Duration, Instant};

    #[test]
    fn a_value_wakes() {
        let (post, inbox) = inbox().unwrap();
        let soon = || Some(Instant::now() + Duration::from_millis(20));
        assert!(!crate::wait::any(&[inbox.as_fd()], soon()).unwrap()[0].input);
        let other = post.clone();
        std::thread::spawn(move || other.send(1) && other.send(2)).join().unwrap();
        assert!(crate::wait::any(&[inbox.as_fd()], None).unwrap()[0].input);
        assert_eq!(inbox.take(), [1, 2]);
        assert!(!crate::wait::any(&[inbox.as_fd()], soon()).unwrap()[0].input);
        drop(inbox);
        assert!(!post.send(3));
    }
}

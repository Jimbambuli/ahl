//! The watch for cards while the HAL wants tags: a thread that waits at pcscd with a connection of its own (the calls of one wait for each
//! other) and posts what is on the readers.

use crate::card::contactless;
use crate::pcsc::{Context, Error, Library, State};
use base::inbox::Post;
use std::ffi::CString;
use std::sync::mpsc::{channel, Receiver, RecvTimeoutError, Sender};
use std::sync::{Arc, Mutex, PoisonError};
use std::thread::JoinHandle;
use std::time::Duration;

/// A contactless card on a reader.
#[derive(Clone, PartialEq, Eq, Debug)]
pub struct Seen {
    pub reader: CString,
    pub atr: Vec<u8>,
    /// pcscd's count of the reader's cards: the same card anew is another
    count: u16,
}

pub struct Watch {
    /// the connection the thread waits at
    at: Arc<Mutex<Option<Arc<Context>>>>,
    stop: Option<Sender<()>>,
    thread: Option<JoinHandle<()>>,
}

impl Watch {
    /// The first contactless card on a reader, or that there is none any more, goes to POST at each change.
    pub fn start(library: &Arc<Library>, post: Post<Option<Seen>>) -> std::io::Result<Watch> {
        let (stop, stopped) = channel();
        let at = Arc::new(Mutex::new(None));
        let thread = Watcher { library: library.clone(), at: at.clone(), stopped, post, last: None };
        let thread = std::thread::Builder::new().name("watch".into()).spawn(move || thread.run())?;
        Ok(Watch { at, stop: Some(stop), thread: Some(thread) })
    }
}

impl Drop for Watch {
    fn drop(&mut self) {
        self.stop = None;
        let Some(thread) = self.thread.take() else { return };
        // (again and again: a wait that begins after a cancel does not see it)
        while !thread.is_finished() {
            if let Some(c) = &*self.at.lock().unwrap_or_else(PoisonError::into_inner) {
                c.cancel();
            }
            std::thread::sleep(Duration::from_millis(5));
        }
        let _ = thread.join();
    }
}

struct Watcher {
    library: Arc<Library>,
    at: Arc<Mutex<Option<Arc<Context>>>>,
    /// closed when nobody wants tags any more
    stopped: Receiver<()>,
    post: Post<Option<Seen>>,
    last: Option<Seen>,
}

impl Watcher {
    fn run(mut self) {
        loop {
            let pause = match Context::new(&self.library) {
                Ok(c) => {
                    let c = Arc::new(c);
                    self.connection(Some(c.clone()));
                    let ended = self.watch(&c);
                    self.connection(None);
                    if ended.is_err_and(|e| e != Error::CANCELLED) {
                        self.tell(None);
                    }
                    Duration::from_millis(100) // a changed set of readers, whose names come one by one
                }
                Err(_) => {
                    self.tell(None);
                    Duration::from_secs(2) // pcscd is not there or starts anew
                }
            };
            if self.over(pause) {
                return;
            }
        }
    }

    fn connection(&self, c: Option<Arc<Context>>) {
        *self.at.lock().unwrap_or_else(PoisonError::into_inner) = c;
    }

    fn over(&self, wait: Duration) -> bool {
        self.stopped.recv_timeout(wait) != Err(RecvTimeoutError::Timeout)
    }

    /// The readers' cards until the set of readers changes.
    fn watch(&mut self, c: &Context) -> Result<(), Error> {
        let mut states: Vec<State> = c.readers()?.into_iter().map(State::of).collect();
        // the first call tells how they are now; without the notice, which has nothing to tell and would not return
        if !states.is_empty() {
            c.wait(&mut states, Some(Duration::ZERO)).or_else(|e| if e == Error::TIMEOUT { Ok(()) } else { Err(e) })?;
        }
        self.tell(first(&states));
        states.push(State::notice());
        while !self.over(Duration::ZERO) {
            c.wait(&mut states, None)?;
            let (notice, readers) = states.split_last().expect("the notice is there");
            self.tell(first(readers));
            if notice.changed() {
                break;
            }
        }
        Ok(())
    }

    fn tell(&mut self, seen: Option<Seen>) {
        if seen != self.last {
            self.last = seen.clone();
            self.post.send(seen);
        }
    }
}

fn first(states: &[State]) -> Option<Seen> {
    let card = |s: &State| {
        let atr = s.card().filter(|a| contactless(a).is_some())?;
        Some(Seen { reader: s.reader.clone(), atr: atr.to_vec(), count: s.count() })
    };
    states.iter().find_map(card)
}

//! The calls to a card, on a thread of their own: PC/SC lets one wait without an end while another program is in a transaction with the card, and nothing
//! ends that wait. The one that asks goes on meanwhile, and gives the card up when an answer is too late; the thread ends once its call returns.

use crate::card::{Card, Link};
use crate::protocol::{Reply, Tag};
use base::inbox::Post;
use std::io;
use std::sync::mpsc::{channel, Sender};
use std::time::{Duration, Instant};

/// No card takes as long for a frame.
pub const LIMIT: Duration = Duration::from_secs(5);

/// Why there is no tag.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum No {
    /// a card that is no tag for Android, or that did not answer
    Tag,
    /// another program holds it alone
    Held,
}

#[derive(PartialEq, Eq, Debug)]
pub enum News {
    Tag(Tag),
    No(No),
    Reply(u32, Reply),
    /// the last: the card is let go of
    Ended,
}

/// A card, or what is about to be one.
pub struct Work {
    jobs: Sender<(u32, Vec<u8>)>,
    asked: Option<(u32, Instant)>,
    /// the HAL knows of it
    pub known: bool,
}

impl Work {
    /// OPEN, on the new thread: the card.
    pub fn start<L: Link>(post: Post<News>, open: impl FnOnce() -> Result<Card<L>, No> + Send + 'static) -> io::Result<Work> {
        let (jobs, asked) = channel::<(u32, Vec<u8>)>();
        std::thread::Builder::new().name("card".into()).spawn(move || {
            match open() {
                Ok(mut card) => {
                    post.send(News::Tag(card.tag().clone()));
                    for (seq, frame) in asked {
                        post.send(News::Reply(seq, card.exchange(&frame)));
                    }
                }
                Err(no) => drop(post.send(News::No(no))),
            }
            post.send(News::Ended);
        })?;
        Ok(Work { jobs, asked: None, known: false })
    }

    /// false: the frame before has no answer yet, or the thread ended.
    pub fn ask(&mut self, seq: u32, frame: &[u8], limit: Duration) -> bool {
        let sent = self.known && self.asked.is_none() && self.jobs.send((seq, frame.to_vec())).is_ok();
        if sent {
            self.asked = Some((seq, Instant::now() + limit));
        }
        sent
    }

    /// Whether SEQ is what was asked.
    pub fn answered(&mut self, seq: u32) -> bool {
        self.asked.take_if(|a| a.0 == seq).is_some()
    }

    /// The frame without an answer, and when that is too late.
    pub fn asked(&self) -> Option<(u32, Instant)> {
        self.asked
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use base::inbox::{inbox, Inbox};
    use base::wait;
    use std::os::fd::AsFd;
    use std::sync::mpsc::Receiver;

    /// An ISO-DEP card; an APDU waits until the test lets it go on, as one behind another program's transaction.
    struct Slow(Receiver<()>);
    impl Link for Slow {
        fn apdu(&mut self, command: &[u8]) -> Option<Vec<u8>> {
            if command[0] == 0xFF {
                return Some(vec![1, 2, 3, 4, 5, 6, 7, 0x90, 0]);
            }
            self.0.recv().ok().map(|()| vec![0x90, 0])
        }
        fn alone<T>(&mut self, what: impl FnOnce(&mut Self) -> Option<T>) -> Option<T> {
            what(self)
        }
    }
    const ATR: [u8; 6] = [0x3B, 0x81, 0x80, 0x01, 0x80, 0x80];

    fn next(news: &Inbox<News>) -> Vec<News> {
        let end = Some(Instant::now() + Duration::from_secs(5));
        wait::any(&[news.as_fd()], end).unwrap();
        news.take()
    }

    #[test]
    fn a_call_that_does_not_return() {
        let (post, news) = inbox().unwrap();
        let (go, wait) = channel();
        let mut w = Work::start(post, move || Card::identify(Slow(wait), "", &ATR).ok_or(No::Tag)).unwrap();
        assert!(matches!(next(&news)[..], [News::Tag(_)]));
        assert!(!w.ask(1, &[0, 1], LIMIT)); // the HAL does not know of it yet
        w.known = true;
        assert!(w.ask(2, &[0, 1], LIMIT) && !w.ask(3, &[0, 1], LIMIT)); // asked, and nobody waits
        assert_eq!((w.asked().unwrap().0, news.take()), (2, vec![]));
        go.send(()).unwrap();
        assert_eq!(next(&news), [News::Reply(2, Reply::Data(vec![0x90, 0]))]);
        assert!(!w.answered(1) && w.answered(2) && w.asked().is_none());
        // given up: the thread ends with its call
        assert!(w.ask(4, &[0, 1], LIMIT));
        drop(w);
        std::thread::sleep(Duration::from_millis(50));
        assert_eq!(news.take(), []);
        go.send(()).unwrap();
        let mut last = next(&news);
        while last.last() != Some(&News::Ended) {
            last.extend(next(&news));
        }
        assert_eq!(last.len(), 2);
    }

    #[test]
    fn no_tag() {
        let (post, news) = inbox().unwrap();
        let _w = Work::start(post, || Err::<Card<Slow>, _>(No::Held)).unwrap();
        let mut all = next(&news);
        while all.len() < 2 {
            all.extend(next(&news));
        }
        assert_eq!(all, [News::No(No::Held), News::Ended]);
    }
}

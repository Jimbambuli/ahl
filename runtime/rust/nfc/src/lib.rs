//! ahl_nfc: the NFC helper of AHL's NFC HAL (aosp/vendor/ahl/hal/nfc: bionic, no way to pcscd): the tags on the desktop's contactless smart card
//! reader, from here over a socket (ahl_nfc.h). It runs in a sandbox of its own (ahl sandbox helper nfc), whose one way out is pcscd's socket.
//!
//!   ahl_nfc         prints "nfc READER" for each contactless reader pcscd has now
//!   ahl_nfc serve   serves the HAL at the other end of its standard input, until that is closed
//!
//! The reader stays the desktop's: only while the HAL wants tags is there a connection to pcscd and, with a tag on the reader, one to the
//! card, always shared; a card another program holds alone, or is in a transaction with for too long, is tried again later.

mod card;
mod pcsc;
mod protocol;
mod watch;
mod work;

use base::inbox::{inbox, Inbox, Post};
use base::{helper, message, wait, About, Failed, Result};
use card::{contactless_reader, Card, Link};
use pcsc::{Context, Error, Library, State};
use protocol::{Reply, Request};
use std::os::fd::{AsFd, OwnedFd};
use std::sync::Arc;
use std::time::{Duration, Instant};
use watch::{Seen, Watch};
use work::{News, No, Work, LIMIT};

/// After it a card that another program held alone is tried again.
const AGAIN: Duration = Duration::from_millis(500);

pub fn main() -> std::process::ExitCode {
    base::ended("ahl_nfc", run())
}

fn run() -> Result<()> {
    let args: Vec<_> = std::env::args().skip(1).collect();
    match args.iter().map(String::as_str).collect::<Vec<_>>()[..] {
        [] => probe(),
        ["serve"] => Helper::new(helper::socket()?)?.serve(),
        _ => Err(Failed { status: 2, text: "usage: ahl_nfc [serve]".into() }),
    }
}

/// Without pcscd or its library there is no reader; that is no failure.
fn probe() -> Result<()> {
    let states = Library::load().and_then(|l| {
        let states = || {
            let c = Context::new(&Arc::new(l))?;
            let mut states: Vec<State> = c.readers()?.into_iter().map(State::of).collect();
            if !states.is_empty() {
                c.wait(&mut states, Some(Duration::ZERO))?;
            }
            Ok(states)
        };
        states().map_err(|e: Error| format!("no pcscd ({e})"))
    });
    for s in states.unwrap_or_else(|e| (eprintln!("ahl_nfc: {e}"), vec![]).1) {
        let name = s.reader.to_string_lossy();
        let is = contactless_reader(&name, s.card());
        eprintln!("ahl_nfc: reader \"{name}\": {}", if is { "contactless" } else { "not contactless" });
        if is {
            println!("nfc {name}");
        }
    }
    Ok(())
}

/// The connection to the card on the reader.
struct Shared(pcsc::Card);

impl Link for Shared {
    fn apdu(&mut self, command: &[u8]) -> Option<Vec<u8>> {
        let mut answer = self.0.transmit(command);
        if answer == Err(Error::RESET) {
            self.0.reconnect().ok()?;
            // a reader's command is the same after another program's reset, a card's application is gone
            if command.first() == Some(&0xFF) {
                answer = self.0.transmit(command);
            }
        }
        answer.map_err(|e| eprintln!("ahl_nfc: no answer ({e})")).ok()
    }

    fn alone<T>(&mut self, what: impl FnOnce(&mut Self) -> Option<T>) -> Option<T> {
        let mut begun = self.0.begin();
        if begun == Err(Error::RESET) {
            begun = self.0.reconnect().and_then(|()| self.0.begin());
        }
        begun.map_err(|e| eprintln!("ahl_nfc: the card is not to be had alone ({e})")).ok()?;
        let r = what(self);
        self.0.end();
        r
    }
}

/// What is on the readers.
enum Field {
    /// nothing, or a card that is of no use
    Empty,
    /// a card to look at: from then on, and when the card's thread before has ended
    Next(Seen, Instant),
    Card(Seen, Work),
}

/// While the HAL wants tags.
struct Polling {
    _watch: Watch,
    field: Field,
}

struct Helper {
    hal: OwnedFd,
    library: Option<Arc<Library>>,
    news: Inbox<Option<Seen>>,
    post: Post<Option<Seen>>,
    polling: Option<Polling>,
    /// of the card's thread; there is one at a time, and one whose call does not return outlasts the card
    work: Inbox<News>,
    work_post: Post<News>,
    working: bool,
}

impl Helper {
    fn new(hal: OwnedFd) -> Result<Helper> {
        let library = Library::load().map_err(|e| eprintln!("ahl_nfc: no PC/SC: {e}")).ok().map(Arc::new);
        let (post, news) = inbox().about("the watch's inbox")?;
        let (work_post, work) = inbox().about("the card's inbox")?;
        Ok(Helper { hal, library, news, post, polling: None, work, work_post, working: false })
    }

    fn serve(mut self) -> Result<()> {
        let mut buffer = [0; protocol::MAX];
        loop {
            let until = match &self.polling {
                Some(Polling { field: Field::Next(_, at), .. }) if !self.working => Some(*at),
                Some(Polling { field: Field::Card(_, work), .. }) => work.asked().map(|a| a.1),
                _ => None,
            };
            let ready = wait::any(&[self.hal.as_fd(), self.news.as_fd(), self.work.as_fd()], until).about("waiting")?;
            self.look();
            if !ready[0].input {
                continue;
            }
            let n = match message::receive(&self.hal, &mut buffer) {
                Ok(Some((n, _))) => n,
                Ok(None) => return Ok(()), // the HAL ended
                Err(e) if e.kind() == std::io::ErrorKind::InvalidData => {
                    eprintln!("ahl_nfc: the HAL: {e}");
                    continue;
                }
                Err(e) => return Err(e).about("the HAL"),
            };
            match Request::try_from(&buffer[..n]) {
                Ok(Request::Poll(on)) => self.poll(on),
                Ok(Request::Exchange { seq, frame }) => {
                    let asked = match &mut self.polling {
                        Some(Polling { field: Field::Card(_, work), .. }) => work.ask(seq, frame, LIMIT),
                        _ => false,
                    };
                    if !asked {
                        tell(&self.hal, &Reply::Timeout.message(seq));
                    }
                }
                Err(e) => eprintln!("ahl_nfc: the HAL: {e}"),
            }
        }
    }

    fn poll(&mut self, on: bool) {
        let Some(library) = &self.library else { return };
        if on == self.polling.is_some() {
            return;
        }
        eprintln!("ahl_nfc: {}", if on { "looks for tags" } else { "leaves the reader alone" });
        if on {
            match Watch::start(library, self.post.clone()) {
                Ok(w) => self.polling = Some(Polling { _watch: w, field: Field::Empty }),
                Err(e) => eprintln!("ahl_nfc: no watch: {e}"),
            }
            return;
        }
        if let Some(p) = self.polling.take() {
            leave(&self.hal, p.field);
        }
        self.news.take(); // (of the watch that has ended)
    }

    /// What the watch has seen and the card's thread has done since, and what is due.
    fn look(&mut self) {
        for news in self.work.take() {
            self.worked(news);
        }
        let seen = self.news.take().pop();
        let (Some(p), Some(library)) = (&mut self.polling, &self.library) else { return };
        if let Some(seen) = seen {
            let field = seen.map_or(Field::Empty, |s| Field::Next(s, Instant::now()));
            leave(&self.hal, std::mem::replace(&mut p.field, field));
        }
        if let Field::Card(seen, work) = &p.field {
            if let Some((seq, _)) = work.asked().filter(|a| a.1 <= Instant::now()) {
                eprintln!("ahl_nfc: no answer for {} s: the card is given up", LIMIT.as_secs());
                tell(&self.hal, &Reply::Timeout.message(seq));
                let next = Field::Next(seen.clone(), Instant::now());
                leave(&self.hal, std::mem::replace(&mut p.field, next));
            }
        }
        if let Field::Next(seen, at) = &p.field {
            if !self.working && *at <= Instant::now() {
                let (library, seen, of) = (library.clone(), seen.clone(), seen.clone());
                p.field = match Work::start(self.work_post.clone(), move || open(&library, &of)) {
                    Ok(work) => Field::Card(seen, work),
                    Err(e) => (eprintln!("ahl_nfc: no thread for the card: {e}"), Field::Empty).1,
                };
                self.working = matches!(p.field, Field::Card(..));
            }
        }
    }

    fn worked(&mut self, news: News) {
        if news == News::Ended {
            self.working = false;
            return;
        }
        // (of a card that was given up: nobody asks any more)
        let Some(Polling { field, .. }) = &mut self.polling else { return };
        let Field::Card(seen, work) = field else { return };
        match news {
            News::Tag(tag) => {
                work.known = true;
                tell(&self.hal, &tag.message());
            }
            News::Reply(seq, reply) if work.answered(seq) => tell(&self.hal, &reply.message(seq)),
            News::No(No::Held) => *field = Field::Next(seen.clone(), Instant::now() + AGAIN),
            News::No(No::Tag) => *field = Field::Empty,
            News::Reply(..) | News::Ended => {}
        }
    }
}

/// The card is not this HAL's any more.
fn leave(hal: &OwnedFd, field: Field) {
    if matches!(field, Field::Card(_, Work { known: true, .. })) {
        tell(hal, &protocol::gone());
    }
}

/// The card on a reader, with a connection to pcscd of its own.
fn open(library: &Arc<Library>, seen: &Seen) -> std::result::Result<Card<Shared>, No> {
    let reader = seen.reader.to_string_lossy();
    match Context::new(library).and_then(|c| Arc::new(c).connect(&seen.reader)) {
        Ok(card) => match Card::identify(Shared(card), &reader, &seen.atr) {
            Some(card) => {
                eprintln!("ahl_nfc: tag of kind {} on \"{reader}\"", card.tag().kind as u8); // never its UID
                return Ok(card);
            }
            None => eprintln!("ahl_nfc: card on \"{reader}\": no kind of tag for Android"),
        },
        Err(Error::SHARING) => {
            eprintln!("ahl_nfc: card on \"{reader}\": another program has it alone");
            return Err(No::Held);
        }
        Err(e) => eprintln!("ahl_nfc: card on \"{reader}\": no connection ({e})"),
    }
    Err(No::Tag)
}

/// (A HAL that is no more is noticed at the next receive.)
fn tell(hal: &OwnedFd, message: &[u8]) {
    if let Err(e) = message::send(hal, message, &[]) {
        eprintln!("ahl_nfc: the HAL: {e}");
    }
}

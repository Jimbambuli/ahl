//! ahl_nfc: the NFC helper of AHL's NFC HAL (aosp/vendor/ahl/hal/nfc: bionic, no way to pcscd): the tags on the desktop's contactless smart card
//! reader, from here over a socket (ahl_nfc.h). It runs in a sandbox of its own (ahl sandbox helper nfc), whose one way out is pcscd's socket.
//!
//!   ahl_nfc         prints "nfc READER" for each contactless reader pcscd has now
//!   ahl_nfc serve   serves the HAL at the other end of its standard input, until that is closed
//!
//! The reader stays the desktop's: only while the HAL wants tags is there a connection to pcscd and, with a tag on the reader, one to the
//! card, always shared; a card another program holds alone is tried again later.

mod card;
mod pcsc;
mod protocol;
mod watch;

use base::inbox::{inbox, Inbox, Post};
use base::{helper, message, wait, About, Failed, Result};
use card::{contactless_reader, Card, Link};
use pcsc::{Context, Error, Library, State};
use protocol::{Reply, Request};
use std::os::fd::{AsFd, OwnedFd};
use std::sync::Arc;
use std::time::{Duration, Instant};
use watch::{Seen, Watch};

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
    Empty,
    /// a card that is no tag for Android, or that did not answer
    Other,
    /// a card another program holds alone; tried again then
    Held(Seen, Instant),
    /// the HAL knows of it
    Tag(Box<Card<Shared>>),
}

/// While the HAL wants tags. (The fields end in this order: the card before its connection, both when nobody watches any more.)
struct Polling {
    _watch: Watch,
    field: Field,
    context: Option<Arc<Context>>,
}

struct Helper {
    hal: OwnedFd,
    library: Option<Arc<Library>>,
    news: Inbox<Option<Seen>>,
    post: Post<Option<Seen>>,
    polling: Option<Polling>,
}

impl Helper {
    fn new(hal: OwnedFd) -> Result<Helper> {
        let library = Library::load().map_err(|e| eprintln!("ahl_nfc: no PC/SC: {e}")).ok().map(Arc::new);
        let (post, news) = inbox().about("the watch's inbox")?;
        Ok(Helper { hal, library, news, post, polling: None })
    }

    fn serve(mut self) -> Result<()> {
        let mut buffer = [0; protocol::MAX];
        loop {
            let again = match &self.polling {
                Some(Polling { field: Field::Held(_, at), .. }) => Some(*at),
                _ => None,
            };
            let ready = wait::any(&[self.hal.as_fd(), self.news.as_fd()], again).about("waiting")?;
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
                    let reply = match &mut self.polling {
                        Some(Polling { field: Field::Tag(card), .. }) => card.exchange(frame),
                        _ => Reply::Timeout,
                    };
                    tell(&self.hal, &reply.message(seq));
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
                Ok(w) => self.polling = Some(Polling { _watch: w, field: Field::Empty, context: None }),
                Err(e) => eprintln!("ahl_nfc: no watch: {e}"),
            }
            return;
        }
        let known = matches!(self.polling.take(), Some(Polling { field: Field::Tag(_), .. }));
        self.news.take(); // (of the watch that has ended)
        if known {
            tell(&self.hal, &protocol::gone());
        }
    }

    /// What the watch has seen since, or again the card that another program held.
    fn look(&mut self) {
        let (Some(p), Some(library)) = (&mut self.polling, &self.library) else { return };
        let seen = match (self.news.take().pop(), &p.field) {
            (Some(news), _) => news,
            (None, Field::Held(seen, at)) if *at <= Instant::now() => Some(seen.clone()),
            _ => return,
        };
        if matches!(std::mem::replace(&mut p.field, Field::Empty), Field::Tag(_)) {
            tell(&self.hal, &protocol::gone());
        }
        let Some(seen) = seen else { return };
        p.field = p.connect(library, seen);
        if let Field::Tag(card) = &p.field {
            tell(&self.hal, &card.tag().message());
        }
    }
}

impl Polling {
    fn connect(&mut self, library: &Arc<Library>, seen: Seen) -> Field {
        let mut card = Err(Error::NO_READERS);
        // twice: a connection from before pcscd started anew is of no use
        for _ in 0..2 {
            card = match &self.context {
                Some(c) => c.connect(&seen.reader),
                None => Context::new(library).and_then(|c| self.context.insert(Arc::new(c)).connect(&seen.reader)),
            };
            if matches!(card, Ok(_) | Err(Error::SHARING)) {
                break;
            }
            self.context = None;
        }
        let reader = seen.reader.to_string_lossy();
        match card {
            Ok(card) => match Card::identify(Shared(card), &reader, &seen.atr) {
                Some(card) => {
                    eprintln!("ahl_nfc: tag of kind {} on \"{reader}\"", card.tag().kind as u8); // never its UID
                    return Field::Tag(Box::new(card));
                }
                None => eprintln!("ahl_nfc: card on \"{reader}\": no kind of tag for Android"),
            },
            Err(Error::SHARING) => {
                eprintln!("ahl_nfc: card on \"{reader}\": another program has it alone");
                return Field::Held(seen, Instant::now() + AGAIN);
            }
            Err(e) => eprintln!("ahl_nfc: card on \"{reader}\": no connection ({e})"),
        }
        Field::Other
    }
}

/// (A HAL that is no more is noticed at the next receive.)
fn tell(hal: &OwnedFd, message: &[u8]) {
    if let Err(e) = message::send(hal, message, &[]) {
        eprintln!("ahl_nfc: the HAL: {e}");
    }
}

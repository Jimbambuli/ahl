//! Serves the HAL: its requests to the sound server, their answers and the sound server's devices back.
#![forbid(unsafe_code)]

use crate::device::Device;
use crate::protocol::{devices, Answer, Message, Open, Request, LENGTH, STREAMS};
use crate::ring::Ring;
use base::{message, Result};
use rustix::io::Errno;
use std::os::fd::{AsFd, BorrowedFd, OwnedFd};
use std::sync::Arc;
use std::time::{Duration, Instant};

/// A sound server that does not answer is not waited for longer.
const LIMIT: Duration = Duration::from_secs(1);

/// The process's connection to the sound server.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Connection {
    Waiting,
    /// its clock and its devices are known
    Ready,
    Failed(Errno),
}

/// The sound server's side. Streams have the numbers the HAL knows them by. Nothing here waits but turn.
pub trait Server {
    /// Until HAL has something, the server has or END comes: does what is there to do; true: HAL has something.
    fn turn(&mut self, hal: BorrowedFd, end: Option<Instant>) -> Result<bool>;
    /// Begins a connection where there is none, or where it has ended.
    fn connect(&mut self);
    fn connection(&self) -> Connection;
    /// Frames per second and per cycle; 0: not known.
    fn clock(&self) -> (u32, u32);
    /// The devices Android is told of, when there are other ones than at the last call.
    fn devices(&mut self) -> Option<Vec<Device>>;
    /// Only while the connection is Ready.
    fn open(&mut self, stream: u32, open: &Open, ring: Arc<Ring>) -> std::result::Result<(), Errno>;
    fn close(&mut self, stream: u32);
    fn set_active(&mut self, stream: u32, active: bool) -> std::result::Result<(), Errno>;
    /// What the server has buffered is dropped.
    fn flush(&mut self, stream: u32);
}

struct Serving<S> {
    hal: OwnedFd,
    server: S,
    rings: [Option<Arc<Ring>>; STREAMS],
}

/// Until the HAL closes its end.
pub fn serve(hal: OwnedFd, server: impl Server) -> Result<()> {
    let mut s = Serving { hal, server, rings: [const { None }; STREAMS] };
    // the requests that need the sound server, until it is there
    let mut waiting: Vec<(Message, Instant)> = vec![];
    let mut buffer = [0; LENGTH];
    loop {
        let end = waiting.iter().map(|w| w.1).min();
        if s.server.turn(s.hal.as_fd(), end)? {
            match message::receive(&s.hal, &mut buffer) {
                Ok(None) => return Ok(()),
                Ok(Some((n, _))) => match Message::read(&buffer[..n]) {
                    Ok(m) if matches!(m.request, Request::Open(_) | Request::Clock) => {
                        s.server.connect();
                        waiting.push((m, Instant::now() + LIMIT));
                    }
                    Ok(m) => s.now(&m),
                    Err(e) => eprintln!("ahl_audio: {}", e.text),
                },
                Err(e) if e.kind() == std::io::ErrorKind::InvalidData => eprintln!("ahl_audio: {e}"),
                Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
                Err(_) => return Ok(()),
            }
        }
        if let Some(all) = s.server.devices() {
            s.send(&devices(&all), None);
        }
        waiting.retain(|(m, end)| !s.when_connected(m, *end));
    }
}

impl<S: Server> Serving<S> {
    /// (an answer that cannot be sent: the HAL has ended, which the next turn finds)
    fn send(&self, m: &[u8], ring: Option<&Ring>) {
        let fds: Vec<BorrowedFd> = ring.iter().map(|r| r.as_fd()).collect();
        if let Err(e) = message::send(&self.hal, m, &fds) {
            eprintln!("ahl_audio: to the HAL: {e}");
        }
    }

    fn status(&self, m: &Message, r: std::result::Result<(), Errno>) {
        self.send(&m.answer(Answer::Status(r.map_or_else(|e| -e.raw_os_error(), |_| 0))), None);
    }

    /// What does not wait for the sound server.
    fn now(&mut self, m: &Message) {
        let there = |n: u32| self.rings.get(n as usize)?.clone();
        let r = match m.request {
            Request::Close(n) if there(n).is_some() => {
                self.server.close(n);
                self.rings[n as usize] = None;
                Ok(())
            }
            Request::Active(n, active) if there(n).is_some() => self.server.set_active(n, active),
            Request::Flush(n) if there(n).is_some() => {
                self.server.flush(n);
                if let Some(r) = there(n).filter(|r| !r.is_input()) {
                    r.flush();
                }
                Ok(())
            }
            _ => Err(Errno::INVAL),
        };
        self.status(m, r);
    }

    /// Answers M once the sound server is there, or will not be: true.
    fn when_connected(&mut self, m: &Message, end: Instant) -> bool {
        let failed = match self.server.connection() {
            Connection::Waiting if Instant::now() < end => return false,
            Connection::Waiting => Some(Errno::TIMEDOUT),
            Connection::Failed(e) => Some(e),
            Connection::Ready => None,
        };
        match (failed, &m.request) {
            (Some(e), _) => self.status(m, Err(e)),
            (None, Request::Open(o)) => match self.open(o) {
                Ok((n, ring)) => self.send(&m.answer(Answer::Opened(n, ring.size())), Some(&ring)),
                Err(e) => self.status(m, Err(e)),
            },
            (None, _) => match self.server.clock() {
                (0, _) | (_, 0) => self.status(m, Err(Errno::NODATA)),
                (rate, quantum) => self.send(&m.answer(Answer::Clock(rate, quantum)), None),
            },
        }
        true
    }

    fn open(&mut self, o: &Open) -> std::result::Result<(u32, Arc<Ring>), Errno> {
        let n = self.rings.iter().position(Option::is_none).ok_or(Errno::MFILE)?;
        let ring = Arc::new(Ring::new(o.input, o.stride(), o.frames)?);
        self.server.open(n as u32, o, ring.clone())?;
        self.rings[n] = Some(ring.clone());
        Ok((n as u32, ring))
    }
}

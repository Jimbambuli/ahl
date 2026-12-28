//! PipeWire for AHL's helpers, a binding of the part they use. The library is loaded when the first client is made (dl): a desktop without it is
//! one without sound, not a program that does not start.
//!
//! What PipeWire tells becomes an Event in the client's one queue, in its order; nothing of the program's runs inside a callback but a stream's or a
//! filter's cycle, on PipeWire's real-time thread. A program waits for the client's descriptor among its others (base::wait::any), then:
//! `client.turn()`, `client.events()`. Events name what they are about by the Key the program gave it; one it has dropped since is unknown to it.
//!
//! On the real-time thread: no lock, no memory from the heap, no log, nothing that waits.

mod alone;
mod client;
mod connector;
pub mod pod;
pub mod realtime;
pub mod ring;
mod sys;

pub use alone::alone;
pub use client::{Client, Core, Filter, Link, Object, Port, Ports, Stream, StreamSpec};
pub use connector::Connector;

pub type Key = u64;

/// The properties of an object.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Props(pub Vec<(String, String)>);

impl Props {
    pub fn get(&self, key: &str) -> Option<&str> {
        self.0.iter().find(|p| p.0 == key).map(|p| &*p.1)
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Kind {
    Node,
    Port,
    Device,
    Metadata,
    Other,
}

/// What a stream or a filter does.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum State {
    /// it is over; the sound server or the session manager ended it
    Ended,
    Waiting,
    /// the graph runs it
    Streaming,
}

#[derive(Clone, PartialEq, Eq, Debug)]
pub enum Event {
    /// the server has an object: its number there, what it is, a part of its properties
    Global {
        core: Key,
        id: u32,
        kind: Kind,
        props: Props,
    },
    Removed {
        core: Key,
        id: u32,
    },
    /// all that came before Core::sync gave this number has been told
    Done {
        core: Key,
        seq: i32,
    },
    /// the server has ended, or the connection to it
    Lost {
        core: Key,
    },
    /// a request was refused, or an object has an error
    Refused {
        core: Key,
        id: u32,
        text: String,
    },
    /// a bound node's or device's properties, all of them
    Props {
        object: Key,
        props: Props,
    },
    /// a parameter that Object::params asked a node for
    Param {
        object: Key,
        id: u32,
        value: Vec<u8>,
    },
    /// a bound metadata's: no key: all of the subject's are gone; no value: this one
    Setting {
        object: Key,
        subject: u32,
        key: Option<String>,
        value: Option<String>,
    },
    Stream {
        stream: Key,
        state: State,
        error: Option<String>,
    },
    /// a parameter the server has set, such as the format they agreed on (pod::PARAM_FORMAT); none: it is taken back
    StreamParam {
        stream: Key,
        id: u32,
        value: Option<Vec<u8>>,
    },
    Filter {
        filter: Key,
        state: State,
        error: Option<String>,
    },
    Link {
        link: Key,
        active: bool,
        error: Option<String>,
    },
}

/// Which way the data goes, seen from the program.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Direction {
    /// it is captured
    Input,
    /// it is played
    Output,
}

/// A stream at the cycle that ends now.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Time {
    /// CLOCK_MONOTONIC, ns
    pub now: i64,
    /// the unit of delay: NUM / DENOM seconds; DENOM is not 0
    pub rate: (u32, u32),
    /// between the graph and the device
    pub delay: i64,
    /// bytes in queued buffers
    pub queued: u64,
    /// frames the resampler holds
    pub buffered: u64,
}

/// A block of a buffer; stride and flags as its producer says.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Block<'a> {
    pub bytes: &'a [u8],
    pub stride: i32,
    /// FLAG_CORRUPTED
    pub flags: i32,
}

/// Block::flags: its producer says that it is broken.
pub const FLAG_CORRUPTED: i32 = 1;

/// What a stream does in a cycle of the graph, on the real-time thread.
pub trait StreamCycle: Send {
    /// Playback: fills TO, WANTED frames where the graph says how many (else 0); returns the bytes.
    fn fill(&mut self, _to: &mut [u8], _wanted: u64) -> usize {
        0
    }
    /// Bytes per frame of what fill writes.
    fn stride(&self) -> i32 {
        0
    }
    /// Capture: what has come; STRIDE and FLAGS as its producer says.
    fn take(&mut self, _from: &[u8], _stride: i32, _flags: i32) {}
    /// Capture of pictures: only the last of what has come is of use, and it comes with take_blocks.
    fn newest(&self) -> bool {
        false
    }
    /// A picture, whose planes may be a block each. This takes memory from the heap: not for the real-time thread.
    fn take_blocks(&mut self, _from: &[Block]) {}
    /// The cycle is done.
    fn done(&mut self, _time: Option<Time>) {}
}

/// A cycle of the graph.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Clock {
    /// its begin: CLOCK_MONOTONIC, ns
    pub nsec: u64,
    /// the unit of its duration and of offsets in it: NUM / DENOM seconds; DENOM is not 0
    pub rate: (u32, u32),
    pub duration: u64,
}

/// What a filter does in a cycle of the graph, on the real-time thread.
pub trait FilterCycle: Send {
    fn cycle(&mut self, ports: &mut Ports, clock: Option<Clock>);
}

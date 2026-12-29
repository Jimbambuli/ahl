//! PC/SC by pcsc-lite's client library (its stable ABI: winscard.h, pcsclite.h), the border to C of this helper. It is loaded, not linked: AHL runs
//! and is built without it, a desktop that has no smart cards has no NFC.

#![allow(unsafe_code)]

use std::ffi::{c_char, c_int, c_long, c_ulong, c_void, CStr, CString};
use std::fmt;
use std::ptr::{null, null_mut};
use std::sync::Arc;
use std::time::Duration;

extern "C" {
    fn dlopen(name: *const c_char, flags: c_int) -> *mut c_void;
    fn dlsym(library: *mut c_void, name: *const c_char) -> *mut c_void;
}
const RTLD_NOW: c_int = 2;

const SCOPE_SYSTEM: c_ulong = 2;
const SHARE_SHARED: c_ulong = 2;
const PROTOCOL_ANY: c_ulong = 3; // T=0, T=1
const LEAVE_CARD: c_ulong = 0;
const INFINITE: c_ulong = 0xFFFF_FFFF;
const MAX_ATR: usize = 33;
/// The longest answer of a card (pcsclite.h: MAX_BUFFER_SIZE_EXTENDED).
const MAX_ANSWER: usize = 4 + 3 + (1 << 16) + 3 + 2;

/// A code of PC/SC's; the library's long has 64 bits, the codes 32.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Error(pub u32);

impl Error {
    pub const CANCELLED: Error = Error(0x8010_0002);
    pub const TIMEOUT: Error = Error(0x8010_000A);
    /// another program has the card alone
    pub const SHARING: Error = Error(0x8010_000B);
    pub const NO_READERS: Error = Error(0x8010_002E);
    /// another program has reset the card
    pub const RESET: Error = Error(0x8010_0068);
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        write!(f, "0x{:08x}", self.0)
    }
}

fn check(code: c_long) -> Result<(), Error> {
    match code as u32 {
        0 => Ok(()),
        e => Err(Error(e)),
    }
}

#[repr(C)]
struct ReaderState {
    reader: *const c_char,
    user: *mut c_void,
    current: c_ulong,
    event: c_ulong,
    atr_len: c_ulong,
    atr: [u8; MAX_ATR],
}

#[repr(C)]
struct IoRequest {
    protocol: c_ulong,
    length: c_ulong,
}

macro_rules! library {
    ($($field:ident = $symbol:literal: fn($($arg:ty),*);)*) => {
        /// The functions of the library, which stays loaded.
        pub struct Library { $($field: unsafe extern "C" fn($($arg),*) -> c_long),* }

        impl Library {
            pub fn load() -> Result<Library, String> {
                // SAFETY: a name with its end; pcsc-lite's library has no more than its own state to initialise
                let l = unsafe { dlopen(c"libpcsclite.so.1".as_ptr(), RTLD_NOW) };
                if l.is_null() {
                    return Err("no libpcsclite.so.1".into());
                }
                Ok(Library { $($field: {
                    // SAFETY: a library that is loaded, a name with its end
                    let f = unsafe { dlsym(l, $symbol.as_ptr()) };
                    if f.is_null() {
                        return Err(format!("libpcsclite.so.1 without {}", $symbol.to_string_lossy()));
                    }
                    // SAFETY: winscard.h declares the function of this name so
                    unsafe { std::mem::transmute::<*mut c_void, unsafe extern "C" fn($($arg),*) -> c_long>(f) }
                }),* })
            }
        }
    };
}
library! {
    establish = c"SCardEstablishContext": fn(c_ulong, *const c_void, *const c_void, *mut c_long);
    release = c"SCardReleaseContext": fn(c_long);
    list = c"SCardListReaders": fn(c_long, *const c_char, *mut c_char, *mut c_ulong);
    status_change = c"SCardGetStatusChange": fn(c_long, c_ulong, *mut ReaderState, c_ulong);
    cancel = c"SCardCancel": fn(c_long);
    connect = c"SCardConnect": fn(c_long, *const c_char, c_ulong, c_ulong, *mut c_long, *mut c_ulong);
    reconnect = c"SCardReconnect": fn(c_long, c_ulong, c_ulong, c_ulong, *mut c_ulong);
    disconnect = c"SCardDisconnect": fn(c_long, c_ulong);
    begin = c"SCardBeginTransaction": fn(c_long);
    end = c"SCardEndTransaction": fn(c_long, c_ulong);
    transmit = c"SCardTransmit": fn(c_long, *const IoRequest, *const u8, c_ulong, *mut IoRequest, *mut u8, *mut c_ulong);
}

/// A reader and what is on it, as pcscd told it last.
pub struct State {
    pub reader: CString,
    event: u32,
    atr: Vec<u8>,
}

/// pcscd's notice of readers that come and go, asked for as if it were a reader.
const NOTICE: &CStr = c"\\\\?PnP?\\Notification";

impl State {
    const CHANGED: u32 = 0x0002;
    const PRESENT: u32 = 0x0020;
    const MUTE: u32 = 0x0200;

    pub fn of(reader: CString) -> State {
        State { reader, event: 0, atr: vec![] }
    }
    pub fn notice() -> State {
        State::of(NOTICE.into())
    }
    pub fn changed(&self) -> bool {
        self.event & State::CHANGED != 0
    }
    /// The ATR of the card on it, if one is and answers.
    pub fn card(&self) -> Option<&[u8]> {
        (self.event & State::PRESENT != 0 && self.event & State::MUTE == 0 && !self.atr.is_empty()).then_some(&self.atr)
    }
    /// pcscd's count of the cards that came and went.
    pub fn count(&self) -> u16 {
        (self.event >> 16) as u16
    }
}

/// A connection to pcscd. Its calls wait for each other; only cancel() does not.
pub struct Context {
    library: Arc<Library>,
    handle: c_long,
}

impl Context {
    pub fn new(library: &Arc<Library>) -> Result<Context, Error> {
        let mut handle = 0;
        // SAFETY: the two reserved arguments are null, the handle is written before the return
        check(unsafe { (library.establish)(SCOPE_SYSTEM, null(), null(), &mut handle) })?;
        Ok(Context { library: library.clone(), handle })
    }

    /// The names of pcscd's readers now.
    pub fn readers(&self) -> Result<Vec<CString>, Error> {
        let mut names = vec![0u8; 16384]; // (pcscd has at most 16 readers with names of at most 128 bytes)
        let mut n = names.len() as c_ulong;
        // SAFETY: the library writes at most n bytes and sets n to the length
        match check(unsafe { (self.library.list)(self.handle, null(), names.as_mut_ptr().cast(), &mut n) }) {
            Err(Error::NO_READERS) => return Ok(vec![]),
            r => r?,
        }
        names.truncate(n as usize);
        Ok(names.split(|b| *b == 0).filter(|r| !r.is_empty()).filter_map(|r| CString::new(r).ok()).collect())
    }

    /// Until one of STATES is another than it says or LIMIT is over (none: until cancel()); then STATES are as they are now.
    pub fn wait(&self, states: &mut [State], limit: Option<Duration>) -> Result<(), Error> {
        let limit = limit.map_or(INFINITE, |l| l.as_millis() as c_ulong);
        let raw = |s: &State| ReaderState {
            reader: s.reader.as_ptr(),
            user: null_mut(),
            current: (s.event & !State::CHANGED).into(),
            event: 0,
            atr_len: 0,
            atr: [0; MAX_ATR],
        };
        let mut all: Vec<ReaderState> = states.iter().map(raw).collect();
        // SAFETY: as many states as the last argument says, their names live in STATES
        check(unsafe { (self.library.status_change)(self.handle, limit, all.as_mut_ptr(), all.len() as c_ulong) })?;
        for (s, now) in states.iter_mut().zip(&all) {
            s.event = now.event as u32;
            s.atr = now.atr[..(now.atr_len as usize).min(MAX_ATR)].to_vec();
        }
        Ok(())
    }

    /// Ends the wait() that another thread is in; one that begins later does not see it.
    pub fn cancel(&self) {
        // SAFETY: the handle is this connection's
        unsafe { (self.library.cancel)(self.handle) };
    }

    /// The card on READER, shared with other programs.
    pub fn connect(self: &Arc<Self>, reader: &CStr) -> Result<Card, Error> {
        let (mut handle, mut protocol) = (0, 0);
        // SAFETY: a name with its end; handle and protocol are written before the return
        check(unsafe { (self.library.connect)(self.handle, reader.as_ptr(), SHARE_SHARED, PROTOCOL_ANY, &mut handle, &mut protocol) })?;
        Ok(Card { context: self.clone(), handle, protocol })
    }
}

impl Drop for Context {
    fn drop(&mut self) {
        // SAFETY: the handle is this connection's and nobody uses it any more
        unsafe { (self.library.release)(self.handle) };
    }
}

/// A card this helper is connected to; its end leaves the card as it is.
pub struct Card {
    context: Arc<Context>,
    handle: c_long,
    protocol: c_ulong,
}

impl Card {
    /// COMMAND to the card, or to the reader if its class is FF; the answer with its status word.
    pub fn transmit(&mut self, command: &[u8]) -> Result<Vec<u8>, Error> {
        let how = IoRequest { protocol: self.protocol, length: size_of::<IoRequest>() as c_ulong };
        let mut answer = vec![0; MAX_ANSWER];
        let mut n = answer.len() as c_ulong;
        // SAFETY: the lengths are those of the two buffers; the library sets n to what it wrote
        check(unsafe {
            (self.context.library.transmit)(self.handle, &how, command.as_ptr(), command.len() as c_ulong, null_mut(), answer.as_mut_ptr(), &mut n)
        })?;
        answer.truncate(n as usize);
        Ok(answer)
    }

    /// After another program's reset.
    pub fn reconnect(&mut self) -> Result<(), Error> {
        // SAFETY: the handle is this connection's, the protocol is written before the return
        check(unsafe { (self.context.library.reconnect)(self.handle, SHARE_SHARED, PROTOCOL_ANY, LEAVE_CARD, &mut self.protocol) })
    }

    /// Until end() no other program's command comes between.
    pub fn begin(&mut self) -> Result<(), Error> {
        // SAFETY: the handle is this connection's
        check(unsafe { (self.context.library.begin)(self.handle) })
    }
    pub fn end(&mut self) {
        // SAFETY: as begin()
        unsafe { (self.context.library.end)(self.handle, LEAVE_CARD) };
    }
}

impl Drop for Card {
    fn drop(&mut self) {
        // SAFETY: the handle is this connection's and nobody uses it any more
        unsafe { (self.context.library.disconnect)(self.handle, LEAVE_CARD) };
    }
}

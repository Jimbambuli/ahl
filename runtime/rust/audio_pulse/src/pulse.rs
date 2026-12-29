//! libpulse, the part that is used, loaded at run time (dl). Its main loop runs in turns on the thread that owns it; what it calls back becomes an Event
//! in one queue, so that nothing of the program's runs inside a callback. A Stream keeps its Context, a Context its Loop.
#![allow(unsafe_code)]

use std::cell::{Cell, RefCell};
use std::collections::VecDeque;
use std::ffi::{c_char, c_int, c_void, CStr, CString};
use std::os::fd::{AsRawFd, BorrowedFd};
use std::ptr::{null, null_mut};
use std::rc::Rc;
use std::time::Duration;

/// pa_sample_spec
#[repr(C)]
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Spec {
    pub format: c_int,
    pub rate: u32,
    pub channels: u8,
}
pub const S16: c_int = if cfg!(target_endian = "little") { 3 } else { 4 };
pub const F32: c_int = S16 + 2;
pub const S32: c_int = S16 + 4;
pub const S24: c_int = S16 + 6;

#[repr(C)]
struct ChannelMap {
    channels: u8,
    map: [c_int; 32],
}
const WAVEEX: c_int = 3; // PA_CHANNEL_MAP_WAVEEX

/// pa_buffer_attr, bytes; u32::MAX: the server's
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct Buffers {
    pub max: u32,
    pub target: u32,
    pub before: u32,
    pub request: u32,
    pub fragment: u32,
}

/// The beginnings of pa_server_info, pa_sink_info and pa_source_info (alike in what is used), pa_timing_info and pa_mainloop_api.
#[repr(C)]
struct ServerInfo {
    names: [*const c_char; 3],
    server: *const c_char,
    spec: Spec,
    sink: *const c_char,
}
#[repr(C)]
struct NodeInfo {
    name: *const c_char,
    index: u32,
    description: *const c_char,
    spec: Spec,
    map: ChannelMap,
    owner: u32,
    volume: [u32; 33],
    mute: c_int,
    monitor: u32,
    monitor_name: *const c_char,
    latency: u64,
    driver: *const c_char,
    flags: c_int,
    props: *const c_void,
}
#[repr(C)]
struct TimingInfo {
    others: [u64; 10],
    sink_latency: u64,
}
#[repr(C)]
struct Api {
    data: *mut c_void,
    io_new: unsafe extern "C" fn(*mut Api, c_int, c_int, unsafe extern "C" fn(*mut Api, *mut c_void, c_int, c_int, *mut c_void), *mut c_void) -> *mut c_void,
    io_enable: *const c_void,
    io_free: unsafe extern "C" fn(*mut c_void),
}
const _: () = {
    use std::mem::offset_of;
    assert!(size_of::<Spec>() == 12 && size_of::<ChannelMap>() == 132 && size_of::<Buffers>() == 20);
    assert!(offset_of!(ServerInfo, server) == 24 && offset_of!(ServerInfo, spec) == 32 && offset_of!(ServerInfo, sink) == 48);
    assert!(offset_of!(NodeInfo, spec) == 24 && offset_of!(NodeInfo, monitor) == 308 && offset_of!(NodeInfo, props) == 344);
    assert!(offset_of!(TimingInfo, sink_latency) == 80 && offset_of!(Api, io_free) == 24);
};

type P = *mut c_void;
type Notify = Option<unsafe extern "C" fn(P, P)>;
type Request = Option<unsafe extern "C" fn(P, usize, P)>;

dl::library! { Library = c"libpulse.so.0";
    fn pa_mainloop_new() -> P;
    fn pa_mainloop_free(l: P);
    fn pa_mainloop_get_api(l: P) -> *mut Api;
    fn pa_mainloop_prepare(l: P, timeout_us: c_int) -> c_int;
    fn pa_mainloop_poll(l: P) -> c_int;
    fn pa_mainloop_dispatch(l: P) -> c_int;
    fn pa_proplist_new() -> P;
    fn pa_proplist_free(p: P);
    fn pa_proplist_sets(p: P, key: *const c_char, value: *const c_char) -> c_int;
    fn pa_proplist_gets(p: *const c_void, key: *const c_char) -> *const c_char;
    fn pa_operation_unref(o: P);
    fn pa_strerror(e: c_int) -> *const c_char;
    fn pa_context_new_with_proplist(api: *mut Api, name: *const c_char, props: P) -> P;
    fn pa_context_unref(c: P);
    fn pa_context_connect(c: P, server: *const c_char, flags: c_int, spawn: *const c_void) -> c_int;
    fn pa_context_disconnect(c: P);
    fn pa_context_get_state(c: P) -> c_int;
    fn pa_context_errno(c: P) -> c_int;
    fn pa_context_set_state_callback(c: P, f: Notify, d: P);
    fn pa_context_set_subscribe_callback(c: P, f: Option<unsafe extern "C" fn(P, c_int, u32, P)>, d: P);
    fn pa_context_subscribe(c: P, mask: c_int, f: *const c_void, d: P) -> P;
    fn pa_context_get_server_info(c: P, f: unsafe extern "C" fn(P, *const ServerInfo, P), d: P) -> P;
    fn pa_context_get_sink_info_list(c: P, f: unsafe extern "C" fn(P, *const NodeInfo, c_int, P), d: P) -> P;
    fn pa_context_get_source_info_list(c: P, f: unsafe extern "C" fn(P, *const NodeInfo, c_int, P), d: P) -> P;
    fn pa_channel_map_init_extend(m: *mut ChannelMap, channels: u32, kind: c_int) -> *mut ChannelMap;
    fn pa_sample_spec_valid(s: *const Spec) -> c_int;
    fn pa_stream_new_with_proplist(c: P, name: *const c_char, s: *const Spec, m: *const ChannelMap, props: P) -> P;
    fn pa_stream_unref(s: P);
    fn pa_stream_connect_playback(s: P, device: *const c_char, a: *const Buffers, flags: c_int, volume: *const c_void, sync: P) -> c_int;
    fn pa_stream_connect_record(s: P, device: *const c_char, a: *const Buffers, flags: c_int) -> c_int;
    fn pa_stream_disconnect(s: P) -> c_int;
    fn pa_stream_get_state(s: P) -> c_int;
    fn pa_stream_set_state_callback(s: P, f: Notify, d: P);
    fn pa_stream_set_write_callback(s: P, f: Request, d: P);
    fn pa_stream_set_read_callback(s: P, f: Request, d: P);
    fn pa_stream_begin_write(s: P, to: *mut P, n: *mut usize) -> c_int;
    fn pa_stream_cancel_write(s: P) -> c_int;
    fn pa_stream_write(s: P, from: *const c_void, n: usize, free: *const c_void, offset: i64, seek: c_int) -> c_int;
    fn pa_stream_peek(s: P, from: *mut *const c_void, n: *mut usize) -> c_int;
    fn pa_stream_drop(s: P) -> c_int;
    fn pa_stream_writable_size(s: P) -> usize;
    fn pa_stream_get_buffer_attr(s: P) -> *const Buffers;
    fn pa_stream_get_timing_info(s: P) -> *const TimingInfo;
    fn pa_stream_get_latency(s: P, us: *mut u64, negative: *mut c_int) -> c_int;
    fn pa_stream_cork(s: P, corked: c_int, f: *const c_void, d: P) -> P;
    fn pa_stream_flush(s: P, f: *const c_void, d: P) -> P;
}

pub type Key = u64;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum State {
    Waiting,
    Ready,
    /// the server ended it or refused it, or has itself ended
    Ended,
}

/// A sink or a source, and those of its properties that are asked for (PROPS).
#[derive(Clone, Default, PartialEq, Eq, Debug)]
pub struct Info {
    pub name: String,
    pub description: String,
    pub rate: u32,
    /// a source: the monitor of a sink
    pub monitor: bool,
    pub props: [Option<String>; PROPS.len()],
}
pub const PROPS: [&CStr; 6] = [c"device.bus", c"device.form_factor", c"device.string", c"device.profile.name", c"alsa.card", c"alsa.device"];

#[derive(Clone, PartialEq, Eq, Debug)]
pub enum Event {
    Context(Key, State),
    /// a sink or a source came or went, or another one is the default
    Changed(Key),
    /// the server's own name, its default sink's and its rate; None: it does not say
    Server(Key, Option<(String, String, u32)>),
    /// None: that was all
    Sink(Key, Option<Info>),
    Source(Key, Option<Info>),
    Stream(Key, State),
    /// the server asks for more, or has some
    Data(Key),
}

type Queue = Rc<RefCell<VecDeque<Event>>>;

/// What a callback has: whose it is and where to tell it.
struct Sink {
    l: Rc<Main>,
    key: Key,
}

/// SAFETY: D is the Sink of a context or a stream that is there.
unsafe fn sink<'a>(d: P) -> &'a Sink {
    unsafe { &*d.cast() }
}
impl Sink {
    fn tell(&self, event: Event) {
        self.l.queue.borrow_mut().push_back(event);
    }
}

/// SAFETY: T is null or a text that is there for the call.
unsafe fn text(t: *const c_char) -> Option<String> {
    (!t.is_null()).then(|| unsafe { CStr::from_ptr(t) }.to_string_lossy().into_owned())
}
/// Text for the library; one with a zero in it ends there.
fn c_text(t: &str) -> CString {
    CString::new(t.split('\0').next().unwrap_or("")).unwrap_or_default()
}

struct Main {
    l: Library,
    main: P,
    api: *mut Api,
    queue: Queue,
    /// the descriptor the loop waits for beside its own, and whether it has something
    other: Cell<(c_int, P)>,
    ready: Cell<bool>,
}

impl Drop for Main {
    fn drop(&mut self) {
        // SAFETY: all that was the loop's is gone (each part keeps it)
        unsafe {
            let (_, event) = self.other.get();
            if !event.is_null() {
                ((*self.api).io_free)(event);
            }
            (self.l.pa_mainloop_free)(self.main);
        }
    }
}

pub struct Loop(Rc<Main>);

unsafe extern "C" fn on_other(_: *mut Api, _: P, _: c_int, _: c_int, d: P) {
    unsafe { &*d.cast::<Main>() }.ready.set(true);
}

impl Loop {
    pub fn new() -> Result<Loop, String> {
        let l = Library::load()?;
        // SAFETY: a new loop, this thread's
        unsafe {
            let main = (l.pa_mainloop_new)();
            if main.is_null() {
                return Err("no loop of libpulse's".into());
            }
            let api = (l.pa_mainloop_get_api)(main);
            Ok(Loop(Rc::new(Main { l, main, api, queue: Queue::default(), other: Cell::new((-1, null_mut())), ready: Cell::new(false) })))
        }
    }

    /// Until something comes, OTHER has something or LIMIT is over: does what is there to do. true: OTHER has something.
    pub fn turn(&self, other: BorrowedFd, limit: Option<Duration>) -> bool {
        let m = &*self.0;
        // SAFETY: the loop's own thread, outside its callbacks; the event is freed before the loop, whose memory does not move
        unsafe {
            if m.other.get().0 != other.as_raw_fd() {
                if !m.other.get().1.is_null() {
                    ((*m.api).io_free)(m.other.get().1);
                }
                let event = ((*m.api).io_new)(m.api, other.as_raw_fd(), 1, on_other, (m as *const Main).cast_mut().cast()); // (PA_IO_EVENT_INPUT)
                m.other.set((other.as_raw_fd(), event));
            }
            m.ready.set(false);
            let limit = limit.map_or(-1, |l| c_int::try_from(l.as_micros()).unwrap_or(c_int::MAX));
            if (m.l.pa_mainloop_prepare)(m.main, limit) >= 0 && (m.l.pa_mainloop_poll)(m.main) >= 0 {
                (m.l.pa_mainloop_dispatch)(m.main);
            }
        }
        m.ready.get()
    }

    pub fn events(&self) -> Vec<Event> {
        self.0.queue.borrow_mut().drain(..).collect()
    }

    /// A client of the server PULSE_SERVER names; none is started. Err: it failed at once.
    pub fn connect(&self, key: Key, props: &[(&str, &str)]) -> Result<Context, String> {
        let l = &self.0.l;
        // SAFETY: the context copies its properties; what its callbacks have is there until they are taken away
        unsafe {
            let p = self.0.props(props);
            let context = (l.pa_context_new_with_proplist)(self.0.api, null(), p);
            (l.pa_proplist_free)(p);
            if context.is_null() {
                return Err("no context of libpulse's".into());
            }
            let sink = Box::into_raw(Box::new(Sink { l: self.0.clone(), key }));
            let c = Context(Rc::new(Connection { l: self.0.clone(), context, sink }));
            (l.pa_context_set_state_callback)(context, Some(on_context), sink.cast());
            (l.pa_context_set_subscribe_callback)(context, Some(on_change), sink.cast());
            match (l.pa_context_connect)(context, null(), 1, null()) {
                0.. => Ok(c), // (PA_CONTEXT_NOAUTOSPAWN)
                _ => Err(self.0.error(context)),
            }
        }
    }
}

impl Main {
    fn props(&self, props: &[(&str, &str)]) -> P {
        // SAFETY: a new list; it copies the texts
        unsafe {
            let p = (self.l.pa_proplist_new)();
            for (k, v) in props {
                (self.l.pa_proplist_sets)(p, c_text(k).as_ptr(), c_text(v).as_ptr());
            }
            p
        }
    }

    fn error(&self, context: P) -> String {
        // SAFETY: a context that is there; a text that stays
        unsafe { text((self.l.pa_strerror)((self.l.pa_context_errno)(context))) }.unwrap_or_default()
    }

    /// An operation is under way: nobody waits for it. false: it was not possible.
    fn started(&self, operation: P) -> bool {
        if !operation.is_null() {
            // SAFETY: an operation of ours
            unsafe { (self.l.pa_operation_unref)(operation) };
        }
        !operation.is_null()
    }
}

struct Connection {
    l: Rc<Main>,
    context: P,
    sink: *mut Sink,
}

impl Drop for Connection {
    fn drop(&mut self) {
        // SAFETY: its streams are gone (each keeps it); its operations are cancelled with the connection, then nobody has the sink
        unsafe {
            let l = &self.l.l;
            (l.pa_context_set_state_callback)(self.context, None, null_mut());
            (l.pa_context_set_subscribe_callback)(self.context, None, null_mut());
            (l.pa_context_disconnect)(self.context);
            (l.pa_context_unref)(self.context);
            drop(Box::from_raw(self.sink));
        }
    }
}

unsafe extern "C" fn on_context(c: P, d: P) {
    let s = unsafe { sink(d) };
    let state = match unsafe { (s.l.l.pa_context_get_state)(c) } {
        4 => State::Ready,
        1..=3 => State::Waiting,
        _ => State::Ended,
    };
    s.tell(Event::Context(s.key, state));
}
unsafe extern "C" fn on_change(_: P, what: c_int, _: u32, d: P) {
    let s = unsafe { sink(d) };
    // (a sink's or a source's change is its volume; the server's: another default)
    if what & 0xf == 7 || what & 0x30 != 0x10 {
        s.tell(Event::Changed(s.key));
    }
}
unsafe extern "C" fn on_server(_: P, i: *const ServerInfo, d: P) {
    let s = unsafe { sink(d) };
    let known = unsafe { i.as_ref().map(|i| (text(i.server).unwrap_or_default(), text(i.sink).unwrap_or_default(), i.spec.rate)) };
    s.tell(Event::Server(s.key, known));
}
/// SAFETY: a callback's I and D; I is there while END is 0.
unsafe fn info<'a>(i: *const NodeInfo, end: c_int, d: P) -> (&'a Sink, Option<Info>) {
    unsafe {
        let s = sink(d);
        let info = i.as_ref().filter(|i| end == 0 && !i.name.is_null()).map(|i| Info {
            name: text(i.name).unwrap_or_default(),
            description: text(i.description).or_else(|| text(i.name)).unwrap_or_default(),
            rate: i.spec.rate,
            monitor: i.monitor != u32::MAX,
            props: PROPS.map(|p| if i.props.is_null() { None } else { text((s.l.l.pa_proplist_gets)(i.props, p.as_ptr())) }),
        });
        (s, info)
    }
}
unsafe extern "C" fn on_sink(_: P, i: *const NodeInfo, end: c_int, d: P) {
    let (s, info) = unsafe { info(i, end, d) };
    if end != 0 || info.is_some() {
        s.tell(Event::Sink(s.key, info));
    }
}
unsafe extern "C" fn on_source(_: P, i: *const NodeInfo, end: c_int, d: P) {
    let (s, info) = unsafe { info(i, end, d) };
    if end != 0 || info.is_some() {
        s.tell(Event::Source(s.key, info));
    }
}

/// A client of the sound server.
#[derive(Clone)]
pub struct Context(Rc<Connection>);

/// How a stream is made.
pub struct Wanted<'a> {
    pub name: &'a str,
    pub props: &'a [(&'a str, &'a str)],
    pub input: bool,
    pub spec: Spec,
    pub buffers: Buffers,
    /// a sink's or a source's name; None: where the desktop says
    pub target: Option<&'a str>,
}

impl Context {
    pub fn is_ready(&self) -> bool {
        // SAFETY: a context that is there
        unsafe { (self.0.l.l.pa_context_get_state)(self.0.context) == 4 }
    }

    // (each: SAFETY: a context that is there; the sink outlives its operations)
    /// Event::Changed comes from here on.
    pub fn subscribe(&self) {
        let (m, c) = (&self.0.l, &self.0);
        m.started(unsafe { (m.l.pa_context_subscribe)(c.context, 1 | 2 | 128, null(), null_mut()) });
        // (sinks, sources, the server)
    }
    pub fn server(&self) -> bool {
        let (m, c) = (&self.0.l, &self.0);
        m.started(unsafe { (m.l.pa_context_get_server_info)(c.context, on_server, c.sink.cast()) })
    }
    pub fn sinks(&self) -> bool {
        let (m, c) = (&self.0.l, &self.0);
        m.started(unsafe { (m.l.pa_context_get_sink_info_list)(c.context, on_sink, c.sink.cast()) })
    }
    pub fn sources(&self) -> bool {
        let (m, c) = (&self.0.l, &self.0);
        m.started(unsafe { (m.l.pa_context_get_source_info_list)(c.context, on_source, c.sink.cast()) })
    }

    /// Only while the context is Ready. Channels in Android's order (WAVE's).
    pub fn stream(&self, key: Key, w: &Wanted) -> Result<Stream, String> {
        let m = &self.0.l;
        let l = &m.l;
        // SAFETY: what the stream is made from is there for the call; what its callbacks have until they are taken away
        unsafe {
            if (l.pa_sample_spec_valid)(&w.spec) == 0 {
                return Err("no such format".into());
            }
            let mut map = ChannelMap { channels: 0, map: [0; 32] };
            (l.pa_channel_map_init_extend)(&mut map, w.spec.channels.into(), WAVEEX);
            let p = m.props(w.props);
            let stream = (l.pa_stream_new_with_proplist)(self.0.context, c_text(w.name).as_ptr(), &w.spec, &map, p);
            (l.pa_proplist_free)(p);
            if stream.is_null() {
                return Err(m.error(self.0.context));
            }
            let sink = Box::into_raw(Box::new(Sink { l: m.clone(), key }));
            let s = Stream { stream, sink, context: self.clone() };
            (l.pa_stream_set_state_callback)(stream, Some(on_stream), sink.cast());
            (l.pa_stream_set_write_callback)(stream, Some(on_data), sink.cast());
            (l.pa_stream_set_read_callback)(stream, Some(on_data), sink.cast());
            const FLAGS: c_int = 0x2000 | 0x8 | 0x2; // PA_STREAM_ADJUST_LATENCY, _AUTO_TIMING_UPDATE, _INTERPOLATE_TIMING
            let target = w.target.map(c_text);
            let target = target.as_ref().map_or(null(), |t| t.as_ptr());
            let r = match w.input {
                true => (l.pa_stream_connect_record)(stream, target, &w.buffers, FLAGS),
                false => (l.pa_stream_connect_playback)(stream, target, &w.buffers, FLAGS, null(), null_mut()),
            };
            if r == 0 {
                Ok(s)
            } else {
                Err(m.error(self.0.context))
            }
        }
    }
}

unsafe extern "C" fn on_stream(p: P, d: P) {
    let s = unsafe { sink(d) };
    let state = match unsafe { (s.l.l.pa_stream_get_state)(p) } {
        2 => State::Ready,
        0 | 1 => State::Waiting,
        _ => State::Ended,
    };
    s.tell(Event::Stream(s.key, state));
}
unsafe extern "C" fn on_data(_: P, _: usize, d: P) {
    let s = unsafe { sink(d) };
    s.tell(Event::Data(s.key));
}
/// A stream closed before the server had made it: ended once it is there.
unsafe extern "C" fn on_closed(p: P, d: P) {
    unsafe {
        let l = &*d.cast::<Main>();
        if (l.l.pa_stream_get_state)(p) == 2 {
            (l.l.pa_stream_disconnect)(p);
        }
    }
}

pub struct Stream {
    stream: P,
    sink: *mut Sink,
    context: Context,
}

/// What a stream has captured.
pub enum Piece<'a> {
    Data(&'a [u8]),
    /// so many bytes were lost
    Hole(usize),
}

impl Stream {
    fn l(&self) -> &Library {
        &self.context.0.l.l
    }

    // (each: SAFETY: a stream that is there, outside its callbacks)
    pub fn is_ready(&self) -> bool {
        unsafe { (self.l().pa_stream_get_state)(self.stream) == 2 }
    }
    pub fn error(&self) -> String {
        self.context.0.l.error(self.context.0.context)
    }
    pub fn buffers(&self) -> Option<Buffers> {
        unsafe { (self.l().pa_stream_get_buffer_attr)(self.stream).as_ref().copied() }
    }
    /// The bytes the server asks for.
    pub fn room(&self) -> Option<usize> {
        Some(unsafe { (self.l().pa_stream_writable_size)(self.stream) }).filter(|n| *n != usize::MAX)
    }
    /// One block of the sink's, µs; 0: not known.
    pub fn sink_latency(&self) -> u64 {
        unsafe { (self.l().pa_stream_get_timing_info)(self.stream).as_ref().map_or(0, |t| t.sink_latency) }
    }
    /// What the server and the device still have to play, or had captured before what was read, µs. None: not known yet.
    pub fn latency(&self) -> Option<u64> {
        let (mut us, mut negative) = (0, 0);
        let r = unsafe { (self.l().pa_stream_get_latency)(self.stream, &mut us, &mut negative) };
        (r == 0).then_some(if negative != 0 { 0 } else { us })
    }

    /// F fills at most N bytes for the server and returns how many; those sent, 0: none.
    pub fn write(&self, n: usize, f: impl FnOnce(&mut [u8]) -> usize) -> usize {
        let (mut to, mut there) = (null_mut(), n);
        unsafe {
            if (self.l().pa_stream_begin_write)(self.stream, &mut to, &mut there) != 0 || to.is_null() {
                return 0;
            }
            // (zeros first: it is memory nobody has written)
            let there = there.min(n);
            to.cast::<u8>().write_bytes(0, there);
            let n = f(std::slice::from_raw_parts_mut(to.cast(), there)).min(there);
            if n == 0 {
                (self.l().pa_stream_cancel_write)(self.stream);
                return 0;
            }
            if (self.l().pa_stream_write)(self.stream, to, n, null(), 0, 0) == 0 {
                n
            } else {
                0
            }
        }
    }

    /// All that is captured, piece by piece.
    pub fn read(&self, mut f: impl FnMut(Piece)) {
        loop {
            let (mut from, mut n) = (null(), 0);
            unsafe {
                if (self.l().pa_stream_peek)(self.stream, &mut from, &mut n) != 0 || n == 0 {
                    return;
                }
                f(if from.is_null() { Piece::Hole(n) } else { Piece::Data(std::slice::from_raw_parts(from.cast(), n)) });
                (self.l().pa_stream_drop)(self.stream);
            }
        }
    }

    pub fn cork(&self, corked: bool) -> bool {
        self.context.0.l.started(unsafe { (self.l().pa_stream_cork)(self.stream, corked.into(), null(), null_mut()) })
    }
    pub fn flush(&self) {
        self.context.0.l.started(unsafe { (self.l().pa_stream_flush)(self.stream, null(), null_mut()) });
    }
}

impl Drop for Stream {
    fn drop(&mut self) {
        let l = self.l();
        // SAFETY: no callback has the sink any more; the context keeps a stream that is not made yet to its end, and the loop's memory outlives it
        unsafe {
            (l.pa_stream_set_state_callback)(self.stream, None, null_mut());
            (l.pa_stream_set_write_callback)(self.stream, None, null_mut());
            (l.pa_stream_set_read_callback)(self.stream, None, null_mut());
            if (l.pa_stream_disconnect)(self.stream) != 0 {
                (l.pa_stream_set_state_callback)(self.stream, Some(on_closed), Rc::as_ptr(&self.context.0.l).cast_mut().cast());
            }
            (l.pa_stream_unref)(self.stream);
            drop(Box::from_raw(self.sink));
        }
    }
}

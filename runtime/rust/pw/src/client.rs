//! The safe side of the ABI (sys). Who owns what: an Object, Link, Stream or Filter keeps its Core, a Core its Client, so that all end in the order
//! the library needs; a listener's memory goes after its hook is out of the object's list, and a cycle's after its stream has left the real-time thread.
#![allow(unsafe_code)]

use crate::sys::*;
use crate::{Block, Clock as CycleClock, Direction, Event, FilterCycle, Key, Kind, Props, State, StreamCycle, Time as CycleTime};
use std::cell::{RefCell, UnsafeCell};
use std::collections::VecDeque;
use std::ffi::{c_char, c_int, c_void, CStr, CString};
use std::io;
use std::os::fd::{AsFd, BorrowedFd, IntoRawFd, OwnedFd};
use std::ptr::{null, null_mut};
use std::rc::Rc;
use std::sync::atomic::{AtomicI32, Ordering};
use std::sync::OnceLock;

const EPIPE: c_int = 32;
const EINTR: c_int = 4;

fn library() -> Result<&'static Library, String> {
    static LIBRARY: OnceLock<Result<Library, String>> = OnceLock::new();
    let l = LIBRARY.get_or_init(|| {
        let l = Library::load()?;
        // SAFETY: no arguments to look at; once
        unsafe { (l.pw_init)(null_mut(), null_mut()) };
        Ok(l)
    });
    l.as_ref().map_err(String::clone)
}

// ---- values there and back

/// Text for the library; one with a zero in it ends there.
fn text(t: &str) -> CString {
    CString::new(t.split('\0').next().unwrap_or("")).unwrap_or_default()
}

/// A dictionary for the time of F.
fn with_dict<R>(props: &[(&str, &str)], f: impl FnOnce(*const Dict) -> R) -> R {
    let owned: Vec<(CString, CString)> = props.iter().map(|(k, v)| (text(k), text(v))).collect();
    let items: Vec<DictItem> = owned.iter().map(|(k, v)| DictItem { key: k.as_ptr(), value: v.as_ptr() }).collect();
    f(&Dict { flags: 0, count: items.len() as u32, items: items.as_ptr() })
}

fn properties(l: &Library, props: &[(&str, &str)]) -> *mut c_void {
    // SAFETY: a dictionary that is there for the call; it is copied
    with_dict(props, |d| unsafe { (l.pw_properties_new_dict)(d) })
}

/// SAFETY: T is null or a text that is there for the call.
unsafe fn read_text(t: *const c_char) -> Option<String> {
    (!t.is_null()).then(|| unsafe { CStr::from_ptr(t) }.to_string_lossy().into_owned())
}

/// SAFETY: D is null or a dictionary that is there for the call.
unsafe fn read_dict(d: *const Dict) -> Props {
    let Some(d) = (unsafe { d.as_ref() }) else { return Props::default() };
    if d.items.is_null() {
        return Props::default();
    }
    let items = unsafe { std::slice::from_raw_parts(d.items, d.count as usize) };
    Props(items.iter().filter_map(|i| unsafe { Some((read_text(i.key)?, read_text(i.value)?)) }).collect())
}

/// SAFETY: P is null or a pod that is there for the call.
unsafe fn read_pod(p: *const c_void) -> Option<Vec<u8>> {
    if p.is_null() {
        return None;
    }
    let size = unsafe { p.cast::<u32>().read() } as usize;
    Some(unsafe { std::slice::from_raw_parts(p.cast::<u8>(), size + 8) }.to_vec())
}

/// A pod in memory with a pod's alignment.
fn aligned(pod: &[u8]) -> Vec<u64> {
    pod.chunks(8)
        .map(|c| {
            let mut w = [0; 8];
            w[..c.len()].copy_from_slice(c);
            u64::from_ne_bytes(w)
        })
        .collect()
}

fn done(r: c_int) -> io::Result<i32> {
    match r {
        0.. => Ok(r),
        e => Err(io::Error::from_raw_os_error(-e)),
    }
}

/// The methods of an object, as the table T.
/// SAFETY: OBJECT is one of the library's whose table is a T.
unsafe fn methods<'a, T>(object: *mut c_void) -> (&'a T, *mut c_void) {
    let i = unsafe { &*object.cast::<Interface>() };
    (unsafe { &*i.methods.cast::<T>() }, i.data)
}

// ---- events

type Queue = Rc<RefCell<VecDeque<Event>>>;

/// What a listener's callbacks have: whose they are and where to tell it.
struct Sink {
    key: Key,
    queue: Queue,
}

impl Sink {
    /// SAFETY: DATA is the Sink of a listener that is there; on the client's thread.
    unsafe fn tell(data: *mut c_void, event: impl FnOnce(Key) -> Event) {
        let s = unsafe { &*data.cast::<Sink>() };
        s.queue.borrow_mut().push_back(event(s.key));
    }
}

/// A hook in an object's list and what its callbacks get, T.
struct Listener<T> {
    hook: *mut Hook,
    data: *mut T,
}

impl<T> Listener<T> {
    fn new(data: T) -> Listener<T> {
        let none = || List { next: null_mut(), prev: null_mut() };
        let hook = Hook { link: none(), events: null(), data: null_mut(), removed: None, private: null_mut() };
        Listener { hook: Box::into_raw(Box::new(hook)), data: Box::into_raw(Box::new(data)) }
    }

    /// SAFETY: PROXY is a proxy whose events are an E.
    unsafe fn listen<E>(&self, proxy: *mut c_void, events: &'static E) {
        let (m, object) = unsafe { methods::<ProxyMethods>(proxy) };
        unsafe { (m.add_listener)(object, self.hook, (events as *const E).cast(), self.data.cast()) };
    }

    /// Its object has been destroyed: that emptied the list, and the hook still names memory that is freed.
    fn gone(&self) {
        // SAFETY: the hook is ours, and in no list any more
        unsafe { (*self.hook).link = List { next: null_mut(), prev: null_mut() } };
    }

    /// Out of the list: no callback comes any more.
    fn remove(&self) {
        // SAFETY: as spa_hook_remove does it; the hook's neighbours are there as long as its object, see gone()
        unsafe {
            let h = &mut *self.hook;
            if !h.link.next.is_null() {
                (*h.link.prev).next = h.link.next;
                (*h.link.next).prev = h.link.prev;
                h.link = List { next: null_mut(), prev: null_mut() };
            }
            if let Some(removed) = h.removed.take() {
                removed(h);
            }
        }
    }
}

impl<T> Drop for Listener<T> {
    fn drop(&mut self) {
        self.remove();
        // SAFETY: both from Box::into_raw, and nobody else has them now
        unsafe {
            drop(Box::from_raw(self.hook));
            drop(Box::from_raw(self.data));
        }
    }
}

unsafe extern "C" fn on_done(data: *mut c_void, id: u32, seq: c_int) {
    if id == 0 {
        unsafe { Sink::tell(data, |core| Event::Done { core, seq }) };
    }
}
unsafe extern "C" fn on_error(data: *mut c_void, id: u32, _: c_int, code: c_int, message: *const c_char) {
    unsafe {
        let text = read_text(message).unwrap_or_default();
        Sink::tell(data, |core| if id == 0 && code == -EPIPE { Event::Lost { core } } else { Event::Refused { core, id, text } });
    }
}
static CORE_EVENTS: CoreEvents = CoreEvents { version: 0, info: None, done: on_done, ping: None, error: on_error, others: [None; 5] };

unsafe extern "C" fn on_global(data: *mut c_void, id: u32, _: u32, kind: *const c_char, _: u32, props: *const Dict) {
    unsafe {
        let kind = match kind.is_null() {
            true => Kind::Other,
            false => KINDS.iter().find(|k| CStr::from_ptr(kind) == k.1).map_or(Kind::Other, |k| k.0),
        };
        let props = read_dict(props);
        Sink::tell(data, |core| Event::Global { core, id, kind, props });
    }
}
unsafe extern "C" fn on_removed(data: *mut c_void, id: u32) {
    unsafe { Sink::tell(data, |core| Event::Removed { core, id }) };
}
static REGISTRY_EVENTS: RegistryEvents = RegistryEvents { version: 0, global: on_global, global_remove: on_removed };

const KINDS: [(Kind, &CStr); 4] = [
    (Kind::Node, c"PipeWire:Interface:Node"),
    (Kind::Port, c"PipeWire:Interface:Port"),
    (Kind::Device, c"PipeWire:Interface:Device"),
    (Kind::Metadata, c"PipeWire:Interface:Metadata"),
];

// (an info whose change mask is without the properties has none: those told before stay)
unsafe extern "C" fn on_node(data: *mut c_void, info: *const NodeInfo) {
    unsafe {
        if (*info).change_mask & NODE_PROPS != 0 && !(*info).props.is_null() {
            let props = read_dict((*info).props);
            Sink::tell(data, |object| Event::Props { object, props });
        }
    }
}
unsafe extern "C" fn on_param(data: *mut c_void, _: c_int, id: u32, _: u32, _: u32, value: *const c_void) {
    unsafe {
        if let Some(value) = read_pod(value) {
            Sink::tell(data, |object| Event::Param { object, id, value });
        }
    }
}
unsafe extern "C" fn on_device(data: *mut c_void, info: *const DeviceInfo) {
    unsafe {
        if (*info).change_mask & DEVICE_PROPS != 0 && !(*info).props.is_null() {
            let props = read_dict((*info).props);
            Sink::tell(data, |object| Event::Props { object, props });
        }
    }
}
unsafe extern "C" fn on_setting(data: *mut c_void, subject: u32, key: *const c_char, _: *const c_char, value: *const c_char) -> c_int {
    unsafe {
        let (key, value) = (read_text(key), read_text(value));
        Sink::tell(data, |object| Event::Setting { object, subject, key, value });
    }
    0
}
unsafe extern "C" fn on_link(data: *mut c_void, info: *const LinkInfo) {
    unsafe {
        let (state, error) = ((*info).state, read_text((*info).error));
        // (PW_LINK_STATE_ACTIVE, _ERROR)
        Sink::tell(data, |link| Event::Link { link, active: state == 4, error: error.filter(|_| state == -2) });
    }
}
static NODE_EVENTS: NodeEvents = NodeEvents { version: 0, info: on_node, param: on_param };
static DEVICE_EVENTS: DeviceEvents = DeviceEvents { version: 0, info: on_device, param: None };
static METADATA_EVENTS: MetadataEvents = MetadataEvents { version: 0, property: on_setting };
static LINK_EVENTS: LinkEvents = LinkEvents { version: 0, info: on_link };

fn state(s: c_int) -> State {
    match s {
        ..=0 => State::Ended, // (_ERROR, _UNCONNECTED)
        3 => State::Streaming,
        _ => State::Waiting,
    }
}

// ---- the client

struct Context {
    l: &'static Library,
    context: *mut c_void,
    main: *mut Loop,
    queue: Queue,
}

impl Context {
    fn control(&self) -> (&LoopControlMethods, *mut c_void) {
        // SAFETY: a loop has its control, as long as it is there
        unsafe { methods((*self.main).control.cast()) }
    }
}

impl Drop for Context {
    fn drop(&mut self) {
        // SAFETY: all that was the context's is gone (each part keeps it)
        unsafe {
            if !self.context.is_null() {
                (self.l.pw_context_destroy)(self.context);
            }
            let (m, control) = self.control();
            (m.leave)(control);
            (self.l.pw_loop_destroy)(self.main);
        }
    }
}

/// The process's client library: its loop, which the thread that made it runs, and the real-time thread its streams and filters share.
pub struct Client(Rc<Context>);

impl Client {
    /// PROPS: of the context, for the client's configuration. Without PipeWire's library an error.
    pub fn new(props: &[(&str, &str)]) -> Result<Client, String> {
        Client::with(library()?, props)
    }

    fn with(l: &'static Library, props: &[(&str, &str)]) -> Result<Client, String> {
        // SAFETY: the loop is this thread's from here on; the context gets properties of its own
        unsafe {
            let main = (l.pw_loop_new)(null());
            if main.is_null() {
                return Err(format!("PipeWire's loop: {}", io::Error::last_os_error()));
            }
            let mut c = Context { l, context: null_mut(), main, queue: Queue::default() };
            let (m, control) = c.control();
            (m.enter)(control);
            c.context = (l.pw_context_new)(main, properties(l, props), 0);
            match c.context.is_null() {
                true => Err(format!("PipeWire's context: {}", io::Error::last_os_error())),
                false => Ok(Client(Rc::new(c))),
            }
        }
    }

    /// Does what is there to do, without waiting.
    pub fn turn(&self) -> io::Result<()> {
        let (m, control) = self.0.control();
        // SAFETY: this thread has entered the loop
        match unsafe { (m.iterate)(control, 0) } {
            0.. => Ok(()),
            e if e == -EINTR => Ok(()),
            e => Err(io::Error::from_raw_os_error(-e)),
        }
    }

    /// What has been told since the last time.
    pub fn events(&self) -> Vec<Event> {
        self.0.queue.borrow_mut().drain(..).collect()
    }

    /// A connection to the server PIPEWIRE_REMOTE names, with the registry's objects as events.
    pub fn connect(&self, key: Key, props: &[(&str, &str)]) -> io::Result<Core> {
        // SAFETY: the context is there; the core gets properties of its own
        self.core(key, || unsafe { (self.0.l.pw_context_connect)(self.0.context, properties(self.0.l, props), 0) })
    }

    /// The same over a connection that is there: a program whose sandbox has not the socket.
    pub fn connect_over(&self, key: Key, connection: OwnedFd, props: &[(&str, &str)]) -> io::Result<Core> {
        // SAFETY: as in connect(); the connection is PipeWire's from here on, also when it fails
        self.core(key, || unsafe { (self.0.l.pw_context_connect_fd)(self.0.context, connection.into_raw_fd(), properties(self.0.l, props), 0) })
    }

    fn core(&self, key: Key, connect: impl FnOnce() -> *mut c_void) -> io::Result<Core> {
        // SAFETY: the listeners stay until the core ends
        unsafe {
            let core = connect();
            if core.is_null() {
                return Err(io::Error::last_os_error());
            }
            let sink = || Listener::new(Sink { key, queue: self.0.queue.clone() });
            let c = Connection { context: self.0.clone(), core, registry: RefCell::new(null_mut()), listener: sink(), globals: sink() };
            c.listener.listen(core, &CORE_EVENTS);
            Ok(Core(Rc::new(c)))
        }
    }
}

impl AsFd for Client {
    fn as_fd(&self) -> BorrowedFd<'_> {
        let (m, control) = self.0.control();
        // SAFETY: the loop's descriptor is there as long as the loop
        unsafe { BorrowedFd::borrow_raw((m.get_fd)(control)) }
    }
}

struct Connection {
    listener: Listener<Sink>,
    globals: Listener<Sink>,
    registry: RefCell<*mut c_void>,
    core: *mut c_void,
    context: Rc<Context>,
}

impl Drop for Connection {
    fn drop(&mut self) {
        self.listener.remove();
        self.globals.remove();
        // SAFETY: what was made with the core is gone (each part keeps it)
        unsafe {
            if !self.registry.borrow().is_null() {
                (self.context.l.pw_proxy_destroy)(*self.registry.borrow());
            }
            (self.context.l.pw_core_disconnect)(self.core);
        }
    }
}

/// A connection: a client of the sound server.
#[derive(Clone)]
pub struct Core(Rc<Connection>);

impl Core {
    fn sink<T>(&self, data: impl FnOnce(Queue) -> T) -> Listener<T> {
        Listener::new(data(self.0.context.queue.clone()))
    }

    /// Event::Done with the number returned comes after all that was asked before.
    pub fn sync(&self) -> i32 {
        // SAFETY: a core's methods
        unsafe {
            let (m, core) = methods::<CoreMethods>(self.0.core);
            (m.sync)(core, 0, 0)
        }
    }

    /// The server's objects come as events from here on: those there now, then each that comes or goes.
    pub fn list(&self) {
        let mut registry = self.0.registry.borrow_mut();
        if registry.is_null() {
            // SAFETY: a core's methods; the registry is destroyed before the core
            unsafe {
                let (m, core) = methods::<CoreMethods>(self.0.core);
                *registry = (m.get_registry)(core, VERSION_REGISTRY, 0);
                if !registry.is_null() {
                    self.0.globals.listen(*registry, &REGISTRY_EVENTS);
                }
            }
        }
    }

    /// A node, a device or a metadata the registry has told of: what it says from here on. None: not one of these, or the connection is lost.
    pub fn bind(&self, key: Key, id: u32, kind: Kind) -> Option<Object> {
        let name = KINDS.iter().find(|k| k.0 == kind)?.1;
        let registry = *self.0.registry.borrow();
        if registry.is_null() || kind == Kind::Port {
            return None;
        }
        // SAFETY: a registry's methods; the events are those of the kind
        unsafe {
            let (m, r) = methods::<RegistryMethods>(registry);
            let proxy = (m.bind)(r, id, name.as_ptr(), VERSION_OBJECT, 0);
            if proxy.is_null() {
                return None;
            }
            let listener = self.sink(|queue| Sink { key, queue });
            match kind {
                Kind::Node => listener.listen(proxy, &NODE_EVENTS),
                Kind::Device => listener.listen(proxy, &DEVICE_EVENTS),
                _ => listener.listen(proxy, &METADATA_EVENTS),
            }
            Some(Object { listener, proxy, kind, core: self.clone() })
        }
    }

    /// A link that ends with the connection, or when it is dropped. OUTPUT, INPUT: the numbers of the node and the port.
    pub fn link(&self, key: Key, output: (u32, u32), input: (u32, u32)) -> Option<Link> {
        let n = [output.0, output.1, input.0, input.1].map(|n| n.to_string());
        let names = ["link.output.node", "link.output.port", "link.input.node", "link.input.port"];
        let mut props = vec![("object.linger", "false")];
        props.extend(names.into_iter().zip(n.iter().map(|n| &**n)));
        // SAFETY: a core's methods; the dictionary is there for the call
        unsafe {
            let (m, core) = methods::<CoreMethods>(self.0.core);
            let kind = c"PipeWire:Interface:Link";
            let proxy = with_dict(&props, |d| (m.create_object)(core, c"link-factory".as_ptr(), kind.as_ptr(), VERSION_OBJECT, d, 0));
            if proxy.is_null() {
                return None;
            }
            let listener = self.sink(|queue| Sink { key, queue });
            listener.listen(proxy, &LINK_EVENTS);
            Some(Link { listener, proxy, core: self.clone() })
        }
    }

    /// A stream, connected. FORMATS: what it offers (pods of EnumFormat). CYCLE runs on the real-time thread, or on the client's if not REAL_TIME.
    pub fn stream(&self, key: Key, s: StreamSpec, cycle: Box<dyn StreamCycle>) -> io::Result<Stream> {
        let l = self.0.context.l;
        // SAFETY: the core is there; the stream gets properties of its own; it is destroyed before its listener and its core
        unsafe {
            let stream = (l.pw_stream_new)(self.0.core, text(s.name).as_ptr(), properties(l, s.props));
            if stream.is_null() {
                return Err(io::Error::last_os_error());
            }
            let playing = UnsafeCell::new(Playing { l, stream, direction: s.direction, cycle });
            let listener = self.sink(|queue| StreamData { sink: Sink { key, queue }, thread: AtomicI32::new(0), playing });
            let made = Stream { stream, listener, core: self.clone() };
            (l.pw_stream_add_listener)(stream, made.listener.hook, &STREAM_EVENTS, made.listener.data.cast());
            let pods: Vec<Vec<u64>> = s.formats.iter().map(|f| aligned(f)).collect();
            let mut params: Vec<*const c_void> = pods.iter().map(|p| p.as_ptr().cast()).collect();
            let direction = if s.direction == Direction::Input { INPUT } else { OUTPUT };
            let flags = STREAM_AUTOCONNECT | STREAM_MAP_BUFFERS | if s.real_time { STREAM_RT_PROCESS } else { 0 };
            done((l.pw_stream_connect)(stream, direction, ID_ANY, flags, params.as_mut_ptr(), params.len() as u32))?;
            Ok(made)
        }
    }

    /// A filter, connected: a node with ports of its own.
    pub fn filter(&self, key: Key, name: &str, props: &[(&str, &str)], ports: &[Port], cycle: Box<dyn FilterCycle>) -> io::Result<Filter> {
        let l = self.0.context.l;
        // SAFETY: as stream; the ports are the filter's, their list is complete before it is connected and runs
        unsafe {
            let filter = (l.pw_filter_new)(self.0.core, text(name).as_ptr(), properties(l, props));
            if filter.is_null() {
                return Err(io::Error::last_os_error());
            }
            let running = UnsafeCell::new(Running { ports: Ports { l, ports: vec![] }, cycle });
            let listener = self.sink(|queue| FilterData { sink: Sink { key, queue }, thread: AtomicI32::new(0), running });
            let made = Filter { filter, listener, core: self.clone() };
            (l.pw_filter_add_listener)(filter, made.listener.hook, &FILTER_EVENTS, made.listener.data.cast());
            for p in ports {
                let direction = if p.direction == Direction::Input { INPUT } else { OUTPUT };
                // (a port is known by its data, which has to have a size)
                let port = (l.pw_filter_add_port)(filter, direction, FILTER_MAP_BUFFERS, 8, properties(l, p.props), null_mut(), 0);
                if port.is_null() {
                    return Err(io::Error::last_os_error());
                }
                (*(*made.listener.data).running.get()).ports.ports.push(port);
            }
            done((l.pw_filter_connect)(filter, FILTER_RT_PROCESS, null_mut(), 0))?;
            Ok(made)
        }
    }
}

/// An object of the server's that is listened to.
pub struct Object {
    listener: Listener<Sink>,
    proxy: *mut c_void,
    kind: Kind,
    core: Core,
}

impl Object {
    /// A node's parameters ID, each an Event::Param.
    pub fn params(&self, id: u32) {
        if self.kind == Kind::Node {
            // SAFETY: a node's methods
            unsafe {
                let (m, node) = methods::<NodeMethods>(self.proxy);
                (m.enum_params)(node, 0, id, 0, u32::MAX, null());
            }
        }
    }
}

impl Drop for Object {
    fn drop(&mut self) {
        self.listener.remove();
        // SAFETY: the core is still there
        unsafe { (self.core.0.context.l.pw_proxy_destroy)(self.proxy) };
    }
}

pub struct Link {
    listener: Listener<Sink>,
    proxy: *mut c_void,
    core: Core,
}

impl Drop for Link {
    fn drop(&mut self) {
        self.listener.remove();
        // SAFETY: the core is still there
        unsafe { (self.core.0.context.l.pw_proxy_destroy)(self.proxy) };
    }
}

// ---- streams

pub struct StreamSpec<'a> {
    pub name: &'a str,
    pub props: &'a [(&'a str, &'a str)],
    pub direction: Direction,
    pub formats: &'a [Vec<u8>],
    pub real_time: bool,
}

/// What a stream's callbacks have: the client's thread its sink, the cycle's thread the rest.
struct StreamData {
    sink: Sink,
    thread: AtomicI32,
    playing: UnsafeCell<Playing>,
}
struct Playing {
    l: &'static Library,
    stream: *mut c_void,
    direction: Direction,
    cycle: Box<dyn StreamCycle>,
}

unsafe extern "C" fn on_stream_state(data: *mut c_void, _: c_int, new: c_int, error: *const c_char) {
    unsafe {
        let (d, error) = (&raw const (*data.cast::<StreamData>()).sink, read_text(error));
        Sink::tell(d.cast_mut().cast(), |stream| Event::Stream { stream, state: state(new), error });
    }
}
unsafe extern "C" fn on_stream_param(data: *mut c_void, id: u32, value: *const c_void) {
    unsafe {
        let (d, value) = (&raw const (*data.cast::<StreamData>()).sink, read_pod(value));
        Sink::tell(d.cast_mut().cast(), |stream| Event::StreamParam { stream, id, value });
    }
}
unsafe extern "C" fn on_stream_process(data: *mut c_void) {
    unsafe {
        let d = data.cast::<StreamData>();
        note_thread(&(*d).thread);
        (*(*d).playing.get()).cycle();
    }
}
static STREAM_EVENTS: StreamEvents = StreamEvents {
    version: 0,
    destroy: None,
    state_changed: on_stream_state,
    control_info: None,
    io_changed: None,
    param_changed: on_stream_param,
    add_buffer: None,
    remove_buffer: None,
    process: on_stream_process,
    others: [None; 3],
};

/// Which thread the cycles run on.
fn note_thread(at: &AtomicI32) {
    if at.load(Ordering::Relaxed) == 0 {
        at.store(rustix::thread::gettid().as_raw_nonzero().get(), Ordering::Relaxed);
    }
}

/// A buffer's memory and what it holds; None: it is not mapped.
/// SAFETY: B is a buffer that is dequeued.
unsafe fn data_of<'a>(b: *mut Buffer) -> Option<(&'a mut Data, &'a mut Chunk)> {
    unsafe {
        let s = (*b).buffer.as_mut()?;
        let d = s.datas.as_mut().filter(|d| s.n_datas > 0 && !d.data.is_null())?;
        let c = d.chunk.as_mut()?;
        Some((d, c))
    }
}

/// What a buffer has for its reader. Its chunk is the other side's: held within the buffer.
/// SAFETY: D is mapped with its size.
unsafe fn content<'a>(d: &Data, c: &Chunk) -> &'a [u8] {
    if d.maxsize == 0 {
        return &[];
    }
    let (offset, size) = (c.offset % d.maxsize, c.size);
    unsafe { std::slice::from_raw_parts(d.data.cast::<u8>().add(offset as usize), size.min(d.maxsize - offset) as usize) }
}

/// All blocks of a buffer; one that is not mapped has no bytes.
/// SAFETY: B is a buffer that is dequeued, whose data_of there is.
unsafe fn blocks<'a>(b: *mut Buffer) -> Vec<Block<'a>> {
    unsafe {
        let s = &*(*b).buffer;
        let block = |d: &Data| match d.chunk.as_ref() {
            Some(c) if !d.data.is_null() => Block { bytes: content(d, c), stride: c.stride, flags: c.flags },
            _ => Block { bytes: &[], stride: 0, flags: 0 },
        };
        std::slice::from_raw_parts(s.datas, s.n_datas as usize).iter().map(block).collect()
    }
}

impl Playing {
    /// SAFETY: in the stream's process callback.
    unsafe fn cycle(&mut self) {
        unsafe {
            let mut b = (self.l.pw_stream_dequeue_buffer)(self.stream);
            if b.is_null() {
                return;
            }
            while self.cycle.newest() {
                let next = (self.l.pw_stream_dequeue_buffer)(self.stream);
                if next.is_null() {
                    break;
                }
                (self.l.pw_stream_queue_buffer)(self.stream, b);
                b = next;
            }
            let Some((d, c)) = data_of(b) else {
                (self.l.pw_stream_queue_buffer)(self.stream, b);
                return;
            };
            match self.direction {
                Direction::Input if self.cycle.newest() => self.cycle.take_blocks(&blocks(b)),
                Direction::Input => self.cycle.take(content(d, c), c.stride, c.flags),
                Direction::Output => {
                    let to = std::slice::from_raw_parts_mut(d.data.cast::<u8>(), d.maxsize as usize);
                    c.size = self.cycle.fill(to, (*b).requested).min(d.maxsize as usize) as u32;
                    c.offset = 0;
                    c.stride = self.cycle.stride();
                }
            }
            (self.l.pw_stream_queue_buffer)(self.stream, b);
            let mut t = Time::default();
            (self.l.pw_stream_get_time_n)(self.stream, &mut t, size_of::<Time>());
            let known = t.now != 0 && t.rate.denom != 0;
            self.cycle.done(known.then_some(CycleTime {
                now: t.now,
                rate: (t.rate.num, t.rate.denom),
                delay: t.delay,
                queued: t.queued,
                buffered: t.buffered,
            }));
        }
    }
}

pub struct Stream {
    stream: *mut c_void,
    listener: Listener<StreamData>,
    core: Core,
}

impl Stream {
    pub fn set_active(&self, active: bool) -> io::Result<()> {
        // SAFETY: a stream that is there
        done(unsafe { (self.core.0.context.l.pw_stream_set_active)(self.stream, active) }).map(|_| ())
    }

    /// What is in its buffers is dropped.
    pub fn flush(&self) {
        // SAFETY: a stream that is there
        unsafe { (self.core.0.context.l.pw_stream_flush)(self.stream, false) };
    }

    /// Answers a format (Event::StreamParam) with what the buffers have to be.
    pub fn update_params(&self, params: &[Vec<u8>]) -> io::Result<()> {
        let pods: Vec<Vec<u64>> = params.iter().map(|p| aligned(p)).collect();
        let mut list: Vec<*const c_void> = pods.iter().map(|p| p.as_ptr().cast()).collect();
        // SAFETY: a stream that is there, pods that are there for the call
        done(unsafe { (self.core.0.context.l.pw_stream_update_params)(self.stream, list.as_mut_ptr(), list.len() as u32) }).map(|_| ())
    }

    /// The thread its cycles run on, once there was one.
    pub fn thread(&self) -> Option<i32> {
        // SAFETY: the listener's data is there; an atomic
        Some(unsafe { &(*self.listener.data).thread }.load(Ordering::Relaxed)).filter(|t| *t != 0)
    }
}

impl Drop for Stream {
    fn drop(&mut self) {
        // SAFETY: waits until the real-time thread has left it; then its listener goes
        unsafe { (self.core.0.context.l.pw_stream_destroy)(self.stream) };
        self.listener.gone();
    }
}

// ---- filters

/// A port of a filter's.
pub struct Port<'a> {
    pub direction: Direction,
    pub props: &'a [(&'a str, &'a str)],
}

struct FilterData {
    sink: Sink,
    thread: AtomicI32,
    running: UnsafeCell<Running>,
}
struct Running {
    ports: Ports,
    cycle: Box<dyn FilterCycle>,
}

/// A filter's ports in a cycle, by their place in the list they were made from.
pub struct Ports {
    l: &'static Library,
    ports: Vec<*mut c_void>,
}

impl Ports {
    fn with(&mut self, port: usize, f: impl FnOnce(&mut Data, &mut Chunk)) {
        let Some(p) = self.ports.get(port) else { return };
        // SAFETY: a port of the filter whose cycle this is; the buffer is ours between dequeue and queue
        unsafe {
            let b = (self.l.pw_filter_dequeue_buffer)(*p);
            if b.is_null() {
                return;
            }
            if let Some((d, c)) = data_of(b) {
                f(d, c);
            }
            (self.l.pw_filter_queue_buffer)(*p, b);
        }
    }

    /// An output port's buffer for F to fill, which returns the bytes; not if the graph has none now.
    pub fn output(&mut self, port: usize, f: impl FnOnce(&mut [u8]) -> usize) {
        self.with(port, |d, c| {
            // SAFETY: mapped with this size
            let to = unsafe { std::slice::from_raw_parts_mut(d.data.cast::<u8>(), d.maxsize as usize) };
            c.size = f(to).min(d.maxsize as usize) as u32;
            c.offset = 0;
            c.stride = 1;
        });
    }

    /// What has come to an input port.
    pub fn input(&mut self, port: usize, f: impl FnOnce(&[u8])) {
        // SAFETY: mapped with its size
        self.with(port, |d, c| f(unsafe { content(d, c) }));
    }
}

unsafe extern "C" fn on_filter_state(data: *mut c_void, _: c_int, new: c_int, error: *const c_char) {
    unsafe {
        let (d, error) = (&raw const (*data.cast::<FilterData>()).sink, read_text(error));
        Sink::tell(d.cast_mut().cast(), |filter| Event::Filter { filter, state: state(new), error });
    }
}
unsafe extern "C" fn on_filter_process(data: *mut c_void, clock: *const Clock) {
    unsafe {
        let d = data.cast::<FilterData>();
        note_thread(&(*d).thread);
        let r = &mut *(*d).running.get();
        let clock = clock.as_ref().filter(|c| c.rate.denom != 0);
        r.cycle.cycle(&mut r.ports, clock.map(|c| CycleClock { nsec: c.nsec, rate: (c.rate.num, c.rate.denom), duration: c.duration }));
    }
}
static FILTER_EVENTS: FilterEvents = FilterEvents {
    version: 0,
    destroy: None,
    state_changed: on_filter_state,
    io_changed: None,
    param_changed: None,
    add_buffer: None,
    remove_buffer: None,
    process: on_filter_process,
    others: [None; 2],
};

pub struct Filter {
    filter: *mut c_void,
    listener: Listener<FilterData>,
    core: Core,
}

impl Filter {
    /// Its node's number at the server, once it has one.
    pub fn node(&self) -> Option<u32> {
        // SAFETY: a filter that is there
        Some(unsafe { (self.core.0.context.l.pw_filter_get_node_id)(self.filter) }).filter(|n| *n != ID_ANY)
    }

    /// The thread its cycles run on, once there was one.
    pub fn thread(&self) -> Option<i32> {
        // SAFETY: the listener's data is there; an atomic
        Some(unsafe { &(*self.listener.data).thread }.load(Ordering::Relaxed)).filter(|t| *t != 0)
    }
}

impl Drop for Filter {
    fn drop(&mut self) {
        // SAFETY: waits until the real-time thread has left it; then its listener goes
        unsafe { (self.core.0.context.l.pw_filter_destroy)(self.filter) };
        self.listener.gone();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rustix::net::{socketpair, AddressFamily, SocketFlags, SocketType};
    use std::cell::Cell;

    thread_local! { static HOOK: Cell<*mut Hook> = const { Cell::new(null_mut()) }; static NEXT: Cell<*mut List> = const { Cell::new(null_mut()) }; }

    /// What the hook's stale link names once the object is freed: memory that has another owner.
    unsafe fn reused() {
        let next = Box::into_raw(Box::new(List { next: null_mut(), prev: null_mut() }));
        NEXT.set(next);
        unsafe { (*HOOK.get()).link = List { next, prev: next } };
    }
    unsafe extern "C" fn destroy_stream(s: *mut c_void) {
        unsafe {
            (library().unwrap().pw_stream_destroy)(s);
            reused();
        }
    }
    unsafe extern "C" fn destroy_filter(f: *mut c_void) {
        unsafe {
            (library().unwrap().pw_filter_destroy)(f);
            reused();
        }
    }

    struct Still;
    impl StreamCycle for Still {}
    impl FilterCycle for Still {
        fn cycle(&mut self, _: &mut Ports, _: Option<CycleClock>) {}
    }

    /// Needs PipeWire's library, no server.
    #[test]
    fn a_destroyed_objects_memory_is_left_alone() {
        library().unwrap();
        let l = Box::leak(Box::new(Library { pw_stream_destroy: destroy_stream, pw_filter_destroy: destroy_filter, ..Library::load().unwrap() }));
        let client = Client::with(l, &[]).unwrap();
        let (own, _server) = socketpair(AddressFamily::UNIX, SocketType::STREAM, SocketFlags::CLOEXEC, None).unwrap();
        let core = client.connect_over(1, own, &[]).unwrap();
        // SAFETY: made by reused(), and nobody else's
        let written = || unsafe {
            let next = Box::from_raw(NEXT.replace(null_mut()));
            !next.next.is_null() || !next.prev.is_null()
        };

        let spec = StreamSpec { name: "s", props: &[], direction: Direction::Output, formats: &[], real_time: false };
        let stream = core.stream(2, spec, Box::new(Still)).unwrap();
        HOOK.set(stream.listener.hook);
        drop(stream);
        assert!(!written(), "stream");

        let filter = core.filter(3, "f", &[], &[], Box::new(Still)).unwrap();
        HOOK.set(filter.listener.hook);
        drop(filter);
        assert!(!written(), "filter");
    }
}

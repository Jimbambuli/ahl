//! What is used of PipeWire's ABI: the library's functions and the layouts and method tables its headers (pipewire/*.h, spa/*) have as inline code.
//! A table grows at its end only and has a version; the sizes and offsets checked below are those of the headers on 64-bit machines.

use std::ffi::{c_char, c_int, c_void};

#[repr(C)]
pub struct Loop {
    pub system: *mut c_void,
    pub data: *mut c_void,
    pub control: *mut Interface,
    pub utils: *mut c_void,
}

/// spa_interface: what every object of PipeWire's begins with.
#[repr(C)]
pub struct Interface {
    pub kind: *const c_char,
    pub version: u32,
    pub methods: *const c_void,
    pub data: *mut c_void,
}

#[repr(C)]
pub struct List {
    pub next: *mut List,
    pub prev: *mut List,
}

/// spa_hook: a listener in an object's list.
#[repr(C)]
pub struct Hook {
    pub link: List,
    pub events: *const c_void,
    pub data: *mut c_void,
    pub removed: Option<unsafe extern "C" fn(*mut Hook)>,
    pub private: *mut c_void,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct DictItem {
    pub key: *const c_char,
    pub value: *const c_char,
}
#[repr(C)]
pub struct Dict {
    pub flags: u32,
    pub count: u32,
    pub items: *const DictItem,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct Fraction {
    pub num: u32,
    pub denom: u32,
}

/// pw_time
#[repr(C)]
#[derive(Default)]
pub struct Time {
    pub now: i64,
    pub rate: Fraction,
    pub ticks: u64,
    pub delay: i64,
    pub queued: u64,
    pub buffered: u64,
    pub queued_buffers: u32,
    pub avail_buffers: u32,
    pub size: u64,
}

/// pw_buffer
#[repr(C)]
pub struct Buffer {
    pub buffer: *mut SpaBuffer,
    pub user_data: *mut c_void,
    pub size: u64,
    pub requested: u64,
}
#[repr(C)]
pub struct SpaBuffer {
    pub n_metas: u32,
    pub n_datas: u32,
    pub metas: *mut c_void,
    pub datas: *mut Data,
}
#[repr(C)]
pub struct Data {
    pub kind: u32,
    pub flags: u32,
    pub fd: i64,
    pub mapoffset: u32,
    pub maxsize: u32,
    pub data: *mut c_void,
    pub chunk: *mut Chunk,
}
#[repr(C)]
pub struct Chunk {
    pub offset: u32,
    pub size: u32,
    pub stride: i32,
    pub flags: i32,
}

/// The beginning of spa_io_position, its clock.
#[repr(C)]
pub struct Clock {
    pub flags: u32,
    pub id: u32,
    pub name: [c_char; 64],
    pub nsec: u64,
    pub rate: Fraction,
    pub position: u64,
    pub duration: u64,
    pub delay: i64,
}

#[repr(C)]
pub struct NodeInfo {
    pub id: u32,
    pub max_ports: [u32; 2],
    pub change_mask: u64,
    pub n_ports: [u32; 2],
    pub state: c_int,
    pub error: *const c_char,
    pub props: *const Dict,
}
#[repr(C)]
pub struct DeviceInfo {
    pub id: u32,
    pub change_mask: u64,
    pub props: *const Dict,
}
#[repr(C)]
pub struct LinkInfo {
    pub id: u32,
    pub ends: [u32; 4],
    pub change_mask: u64,
    pub state: c_int,
    pub error: *const c_char,
}

const _: () = {
    use std::mem::{offset_of, size_of};
    assert!(size_of::<Interface>() == 32 && size_of::<Hook>() == 48 && offset_of!(Hook, removed) == 32);
    assert!(size_of::<Time>() == 64 && offset_of!(Time, delay) == 24 && offset_of!(Time, buffered) == 40);
    assert!(offset_of!(Buffer, requested) == 24 && offset_of!(SpaBuffer, datas) == 16);
    assert!(size_of::<Data>() == 40 && offset_of!(Data, maxsize) == 20 && offset_of!(Data, chunk) == 32 && size_of::<Chunk>() == 16);
    assert!(offset_of!(Clock, nsec) == 72 && offset_of!(Clock, rate) == 80 && offset_of!(Clock, duration) == 96);
    assert!(offset_of!(NodeInfo, change_mask) == 16 && offset_of!(NodeInfo, props) == 48);
    assert!(offset_of!(DeviceInfo, change_mask) == 8 && offset_of!(DeviceInfo, props) == 16);
    assert!(offset_of!(LinkInfo, state) == 32 && offset_of!(LinkInfo, error) == 40);
};

// ---- the tables of methods, to the last one used; `skip` are those before it that are not
type Skip = Option<unsafe extern "C" fn()>;
pub type AddListener = unsafe extern "C" fn(*mut c_void, *mut Hook, *const c_void, *mut c_void) -> c_int;

#[repr(C)]
pub struct LoopControlMethods {
    pub version: u32,
    pub get_fd: unsafe extern "C" fn(*mut c_void) -> c_int,
    pub add_hook: Skip,
    pub enter: unsafe extern "C" fn(*mut c_void),
    pub leave: unsafe extern "C" fn(*mut c_void),
    pub iterate: unsafe extern "C" fn(*mut c_void, c_int) -> c_int,
}
/// Every proxy's: version and add_listener come first.
#[repr(C)]
pub struct ProxyMethods {
    pub version: u32,
    pub add_listener: AddListener,
}
#[repr(C)]
pub struct CoreMethods {
    pub proxy: ProxyMethods,
    pub hello: Skip,
    pub sync: unsafe extern "C" fn(*mut c_void, u32, c_int) -> c_int,
    pub pong: Skip,
    pub error: Skip,
    pub get_registry: unsafe extern "C" fn(*mut c_void, u32, usize) -> *mut c_void,
    pub create_object: unsafe extern "C" fn(*mut c_void, *const c_char, *const c_char, u32, *const Dict, usize) -> *mut c_void,
}
#[repr(C)]
pub struct RegistryMethods {
    pub proxy: ProxyMethods,
    pub bind: unsafe extern "C" fn(*mut c_void, u32, *const c_char, u32, usize) -> *mut c_void,
}
#[repr(C)]
pub struct NodeMethods {
    pub proxy: ProxyMethods,
    pub subscribe_params: Skip,
    pub enum_params: unsafe extern "C" fn(*mut c_void, c_int, u32, u32, u32, *const c_void) -> c_int,
}

pub const VERSION_REGISTRY: u32 = 3;
pub const VERSION_OBJECT: u32 = 3; // of a node, a device, a link and a metadata

// ---- the tables of events
#[repr(C)]
pub struct CoreEvents {
    pub version: u32,
    pub info: Skip,
    pub done: unsafe extern "C" fn(*mut c_void, u32, c_int),
    pub ping: Skip,
    pub error: unsafe extern "C" fn(*mut c_void, u32, c_int, c_int, *const c_char),
    pub others: [Skip; 5],
}
#[repr(C)]
pub struct RegistryEvents {
    pub version: u32,
    pub global: unsafe extern "C" fn(*mut c_void, u32, u32, *const c_char, u32, *const Dict),
    pub global_remove: unsafe extern "C" fn(*mut c_void, u32),
}
#[repr(C)]
pub struct NodeEvents {
    pub version: u32,
    pub info: unsafe extern "C" fn(*mut c_void, *const NodeInfo),
    pub param: unsafe extern "C" fn(*mut c_void, c_int, u32, u32, u32, *const c_void),
}
#[repr(C)]
pub struct DeviceEvents {
    pub version: u32,
    pub info: unsafe extern "C" fn(*mut c_void, *const DeviceInfo),
    pub param: Skip,
}
#[repr(C)]
pub struct LinkEvents {
    pub version: u32,
    pub info: unsafe extern "C" fn(*mut c_void, *const LinkInfo),
}
#[repr(C)]
pub struct MetadataEvents {
    pub version: u32,
    pub property: unsafe extern "C" fn(*mut c_void, u32, *const c_char, *const c_char, *const c_char) -> c_int,
}
#[repr(C)]
pub struct StreamEvents {
    pub version: u32,
    pub destroy: Skip,
    pub state_changed: unsafe extern "C" fn(*mut c_void, c_int, c_int, *const c_char),
    pub control_info: Skip,
    pub io_changed: Skip,
    pub param_changed: unsafe extern "C" fn(*mut c_void, u32, *const c_void),
    pub add_buffer: Skip,
    pub remove_buffer: Skip,
    pub process: unsafe extern "C" fn(*mut c_void),
    pub others: [Skip; 3],
}
#[repr(C)]
pub struct FilterEvents {
    pub version: u32,
    pub destroy: Skip,
    pub state_changed: unsafe extern "C" fn(*mut c_void, c_int, c_int, *const c_char),
    pub io_changed: Skip,
    pub param_changed: Skip,
    pub add_buffer: Skip,
    pub remove_buffer: Skip,
    pub process: unsafe extern "C" fn(*mut c_void, *const Clock),
    pub others: [Skip; 2],
}

pub const NODE_PROPS: u64 = 1 << 3;
pub const DEVICE_PROPS: u64 = 1 << 0;
pub const ID_ANY: u32 = u32::MAX;
pub const INPUT: c_int = 0;
pub const OUTPUT: c_int = 1;
pub const STREAM_AUTOCONNECT: u32 = 1 << 0;
pub const STREAM_MAP_BUFFERS: u32 = 1 << 2;
pub const STREAM_RT_PROCESS: u32 = 1 << 4;
pub const FILTER_RT_PROCESS: u32 = 1 << 2;
pub const FILTER_MAP_BUFFERS: u32 = 1 << 0;

dl::library! { Library = c"libpipewire-0.3.so.0";
    fn pw_init(argc: *mut c_int, argv: *mut *mut *mut c_char);
    fn pw_loop_new(props: *const Dict) -> *mut Loop;
    fn pw_loop_destroy(l: *mut Loop);
    fn pw_context_new(l: *mut Loop, props: *mut c_void, user: usize) -> *mut c_void;
    fn pw_context_destroy(context: *mut c_void);
    fn pw_context_connect(context: *mut c_void, props: *mut c_void, user: usize) -> *mut c_void;
    fn pw_context_connect_fd(context: *mut c_void, fd: c_int, properties: *mut c_void, user_data: usize) -> *mut c_void;
    fn pw_core_disconnect(core: *mut c_void) -> c_int;
    fn pw_properties_new_dict(dict: *const Dict) -> *mut c_void;
    fn pw_proxy_destroy(proxy: *mut c_void);
    fn pw_stream_new(core: *mut c_void, name: *const c_char, props: *mut c_void) -> *mut c_void;
    fn pw_stream_destroy(stream: *mut c_void);
    fn pw_stream_add_listener(stream: *mut c_void, hook: *mut Hook, events: *const StreamEvents, data: *mut c_void);
    fn pw_stream_connect(stream: *mut c_void, direction: c_int, target: u32, flags: u32, params: *mut *const c_void, count: u32) -> c_int;
    fn pw_stream_update_params(stream: *mut c_void, params: *mut *const c_void, count: u32) -> c_int;
    fn pw_stream_set_active(stream: *mut c_void, active: bool) -> c_int;
    fn pw_stream_flush(stream: *mut c_void, drain: bool) -> c_int;
    fn pw_stream_get_time_n(stream: *mut c_void, time: *mut Time, size: usize) -> c_int;
    fn pw_stream_dequeue_buffer(stream: *mut c_void) -> *mut Buffer;
    fn pw_stream_queue_buffer(stream: *mut c_void, buffer: *mut Buffer) -> c_int;
    fn pw_filter_new(core: *mut c_void, name: *const c_char, props: *mut c_void) -> *mut c_void;
    fn pw_filter_destroy(filter: *mut c_void);
    fn pw_filter_add_listener(filter: *mut c_void, hook: *mut Hook, events: *const FilterEvents, data: *mut c_void);
    fn pw_filter_connect(filter: *mut c_void, flags: u32, params: *mut *const c_void, count: u32) -> c_int;
    fn pw_filter_get_node_id(filter: *mut c_void) -> u32;
    fn pw_filter_add_port(filter: *mut c_void, direction: c_int, flags: u32, size: usize, props: *mut c_void, params: *mut *const c_void, count: u32) -> *mut c_void;
    fn pw_filter_dequeue_buffer(port: *mut c_void) -> *mut Buffer;
    fn pw_filter_queue_buffer(port: *mut c_void, buffer: *mut Buffer) -> c_int;
}

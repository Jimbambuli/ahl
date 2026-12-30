//! The calls of the kernel for which rustix has no safe form: the program's only unsafe code.
#![allow(unsafe_code)]

use std::ffi::{c_int, c_long, c_ulong, c_void};
use std::io;
use std::os::fd::{AsFd, AsRawFd};

/// struct seccomp_notif: a system call that waits for its answer.
#[repr(C)]
#[derive(Clone, Copy, Default, Debug)]
pub struct Notice {
    pub id: u64,
    /// the thread, by its number in this process' pid namespace
    pub thread: u32,
    flags: u32,
    pub number: i32,
    arch: u32,
    /// where the program called
    pub at: u64,
    pub args: [u64; 6],
}

#[repr(C)]
struct Answer {
    id: u64,
    value: i64,
    error: i32,
    flags: u32,
}

#[repr(C)]
struct Given {
    id: u64,
    flags: u32,
    from: u32,
    to: u32,
    to_flags: u32,
}

#[repr(C)]
struct Piece {
    at: *mut c_void,
    size: usize,
}

/// struct msghdr
#[repr(C)]
struct Header {
    address: *const c_void,
    address_size: u32,
    pieces: *const Piece,
    count: usize,
    control: *const c_void,
    control_size: usize,
    flags: i32,
}

#[repr(C)]
struct Filter {
    length: u16,
    instructions: *const c_void,
}

const RECEIVE: c_ulong = 0xc050_2100;
const SEND: c_ulong = 0xc018_2101;
const IS_VALID: c_ulong = 0x4008_2102;
const GIVE: c_ulong = 0x4018_2103;
const CONTINUE: u32 = 1; // SECCOMP_USER_NOTIF_FLAG_CONTINUE
const AND_ANSWER: u32 = 2; // SECCOMP_ADDFD_FLAG_SEND
const PR_SET_NO_NEW_PRIVS: c_int = 38;
const PR_SET_SECCOMP: c_int = 22;
const SECCOMP_MODE_FILTER: c_ulong = 2;

extern "C" {
    fn ioctl(fd: c_int, request: c_ulong, ...) -> c_int;
    fn connect(fd: c_int, address: *const c_void, size: u32) -> c_int;
    fn bind(fd: c_int, address: *const c_void, size: u32) -> c_int;
    fn sendmsg(fd: c_int, message: *const Header, flags: c_int) -> isize;
    fn process_vm_readv(process: c_int, to: *const Piece, tos: c_ulong, from: *const Piece, froms: c_ulong, flags: c_ulong) -> isize;
    fn prctl(option: c_int, ...) -> c_int;
}

/// What a call of the kernel said: a count, or its error.
fn said(r: c_long) -> io::Result<usize> {
    usize::try_from(r).map_err(|_| io::Error::last_os_error())
}

/// The next call that waits at LISTENER; an error if it has gone meanwhile. (The kernel wants zeros.)
pub fn receive(listener: impl AsFd) -> io::Result<Notice> {
    let mut n = Notice::default();
    // SAFETY: the kernel writes a struct seccomp_notif, numbers all
    said(unsafe { ioctl(listener.as_fd().as_raw_fd(), RECEIVE, &mut n) }.into())?;
    Ok(n)
}

/// Whether the caller still waits; if so, what was read of its thread since it called is its own and no later thread's of the same number.
pub fn waits(listener: impl AsFd, id: u64) -> bool {
    // SAFETY: the kernel reads a number
    unsafe { ioctl(listener.as_fd().as_raw_fd(), IS_VALID, &id) == 0 }
}

/// Whether FD is a filter's listener: it knows no call 0.
pub fn is_listener(fd: impl AsFd) -> bool {
    !waits(fd, 0) && io::Error::last_os_error().raw_os_error() == Some(rustix::io::Errno::NOENT.raw_os_error())
}

fn answer(listener: impl AsFd, a: &Answer) -> io::Result<()> {
    // SAFETY: the kernel reads a struct seccomp_notif_resp
    said(unsafe { ioctl(listener.as_fd().as_raw_fd(), SEND, a) }.into()).map(drop)
}

/// The caller gets RESULT, a value or an error of the kernel's. Fails if it no longer waits.
pub fn tell(listener: impl AsFd, id: u64, result: &io::Result<usize>) -> io::Result<()> {
    let (value, error) = match result {
        Ok(v) => (*v as i64, 0),
        Err(e) => (0, -e.raw_os_error().unwrap_or(5)),
    };
    answer(listener, &Answer { id, value, error, flags: 0 })
}

/// The kernel does the call as it is. What it finds in the caller's memory and behind its descriptors may be other than what was seen here.
pub fn go_on(listener: impl AsFd, id: u64) -> io::Result<()> {
    answer(listener, &Answer { id, value: 0, error: 0, flags: CONTINUE })
}

/// The caller gets a descriptor of FILE as its call's result.
pub fn give(listener: impl AsFd, id: u64, file: impl AsFd, close_on_exec: bool) -> io::Result<()> {
    let g = Given { id, flags: AND_ANSWER, from: file.as_fd().as_raw_fd() as u32, to: 0, to_flags: if close_on_exec { 0o200_0000 } else { 0 } };
    // SAFETY: the kernel reads a struct seccomp_notif_addfd
    said(unsafe { ioctl(listener.as_fd().as_raw_fd(), GIVE, &g) }.into()).map(drop)
}

/// SIZE bytes at AT of the memory of THREAD's process.
pub fn read(thread: u32, at: u64, size: usize) -> io::Result<Vec<u8>> {
    let mut b = vec![0u8; size];
    if size == 0 {
        return Ok(b);
    }
    let to = Piece { at: b.as_mut_ptr().cast(), size };
    let from = Piece { at: at as *mut c_void, size };
    // SAFETY: the kernel writes at most SIZE bytes to B; an address of the other process that is none is its error
    let n = said(unsafe { process_vm_readv(thread as c_int, &to, 1, &from, 1, 0) } as c_long)?;
    if n == size {
        Ok(b)
    } else {
        Err(rustix::io::Errno::FAULT.into())
    }
}

/// connect() with the bytes of a sockaddr as the caller had them.
pub fn connect_to(socket: impl AsFd, address: &[u8]) -> io::Result<usize> {
    // SAFETY: the kernel reads ADDRESS and no more
    said(unsafe { connect(socket.as_fd().as_raw_fd(), address.as_ptr().cast(), address.len() as u32) }.into())
}

pub fn bind_to(socket: impl AsFd, address: &[u8]) -> io::Result<usize> {
    // SAFETY: as above
    said(unsafe { bind(socket.as_fd().as_raw_fd(), address.as_ptr().cast(), address.len() as u32) }.into())
}

/// What a caller sends in one datagram, or in several of one size (UDP_SEGMENT), as it was in its memory.
#[derive(Default, Debug)]
pub struct Message {
    pub data: Vec<u8>,
    /// a sockaddr; empty: to the socket's peer
    pub address: Vec<u8>,
    /// struct cmsghdr...: ECN, segments, the address it comes from. The kernel checks them
    pub control: Vec<u8>,
}

pub fn send(socket: impl AsFd, m: &Message, flags: i32) -> io::Result<usize> {
    let at = |b: &[u8]| if b.is_empty() { std::ptr::null() } else { b.as_ptr().cast::<c_void>() };
    let data = Piece { at: m.data.as_ptr().cast_mut().cast(), size: m.data.len() };
    let h = Header {
        address: at(&m.address),
        address_size: m.address.len() as u32,
        pieces: &data,
        count: 1,
        control: at(&m.control),
        control_size: m.control.len(),
        flags: 0,
    };
    // SAFETY: the kernel reads H and the bytes it names, which M keeps, and writes none
    said(unsafe { sendmsg(socket.as_fd().as_raw_fd(), &h, flags) } as c_long)
}

/// From here on this process has the system calls that FILTER (struct sock_filter) lets it have.
pub fn confine(filter: &[u8]) -> io::Result<()> {
    let f = Filter { length: (filter.len() / 8) as u16, instructions: filter.as_ptr().cast() };
    // SAFETY: the kernel copies the instructions, LENGTH of them, and checks them
    unsafe {
        said(prctl(PR_SET_NO_NEW_PRIVS, 1 as c_ulong, 0 as c_ulong, 0 as c_ulong, 0 as c_ulong).into())?;
        said(prctl(PR_SET_SECCOMP, SECCOMP_MODE_FILTER, &f).into())?;
    }
    Ok(())
}

//! The kernel's list of sockets (sock_diag), which any user may read: who is there to receive at a port of this computer.

use crate::rule::receives;
use rustix::net::netlink::{SocketAddrNetlink, SOCK_DIAG};
use rustix::net::{recv, sendto, socket_with, AddressFamily, RecvFlags, SendFlags, SocketFlags, SocketType};
use std::collections::HashSet;
use std::io;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};
use std::os::fd::OwnedFd;

/// A socket's number, which the kernel gives to no other while the computer runs (SO_COOKIE).
pub type Cookie = u64;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Protocol {
    Tcp = 6,
    Udp = 17,
}

#[derive(PartialEq, Eq, Debug)]
struct Found {
    port: u16,
    ip: IpAddr,
    cookie: Cookie,
}

const DUMP: u16 = 0x301; // NLM_F_REQUEST | NLM_F_DUMP
const BY_FAMILY: u16 = 20;
const ERROR: u16 = 2;
const DONE: u16 = 3;
const HEAD: usize = 16;

/// The cookies of all sockets that may get what comes to IP:PORT; for UDP those with a peer too, which is not looked at.
pub fn receivers(protocol: Protocol, ip: IpAddr, port: u16) -> io::Result<Vec<Cookie>> {
    let mut all = Vec::new();
    each(protocol, port, |f| {
        if f.port == port && receives(f.ip, ip) {
            all.push(f.cookie);
        }
    })?;
    Ok(all)
}

/// The cookies of all TCP sockets that listen and all UDP sockets with a port.
pub fn living() -> io::Result<HashSet<Cookie>> {
    let mut all = HashSet::new();
    for p in [Protocol::Tcp, Protocol::Udp] {
        each(p, 0, |f| all.extend([f.cookie]))?;
    }
    Ok(all)
}

fn each(protocol: Protocol, port: u16, mut found: impl FnMut(Found)) -> io::Result<()> {
    let s: OwnedFd = socket_with(AddressFamily::NETLINK, SocketType::RAW, SocketFlags::CLOEXEC, Some(SOCK_DIAG))?;
    let mut b = vec![0u8; 32 << 10];
    for family in [AddressFamily::INET, AddressFamily::INET6] {
        sendto(&s, &request(protocol, family.as_raw() as u8, port), SendFlags::empty(), &SocketAddrNetlink::new(0, 0))?;
        loop {
            let (n, _) = recv(&s, &mut b[..], RecvFlags::empty())?;
            if parse(&b[..n], &mut found)? {
                break;
            }
        }
    }
    Ok(())
}

/// struct nlmsghdr, struct inet_diag_req_v2
fn request(protocol: Protocol, family: u8, port: u16) -> Vec<u8> {
    let states: u32 = if protocol == Protocol::Tcp { 1 << 10 } else { !0 }; // TCP_LISTEN
    let mut r = Vec::with_capacity(72);
    r.extend(72u32.to_ne_bytes());
    r.extend(BY_FAMILY.to_ne_bytes());
    r.extend(DUMP.to_ne_bytes());
    r.extend([0; 8]);
    r.extend([family, protocol as u8, 0, 0]);
    r.extend(states.to_ne_bytes());
    r.extend(port.to_be_bytes());
    r.resize(72, 0);
    r
}

/// The sockets of one message; whether it was the last. What is not understood is an error: nobody may be overlooked.
fn parse(mut b: &[u8], found: &mut impl FnMut(Found)) -> io::Result<bool> {
    let odd = || io::Error::other("an odd answer of the kernel's list of sockets");
    while !b.is_empty() {
        let size = u32::from_ne_bytes(b.get(..4).and_then(|n| n.try_into().ok()).ok_or_else(odd)?) as usize;
        let m = b.get(..size).filter(|m| m.len() >= HEAD).ok_or_else(odd)?;
        match u16::from_ne_bytes([m[4], m[5]]) {
            DONE => return Ok(true),
            ERROR => return Err(m.get(16..20).and_then(|e| e.try_into().ok()).map_or_else(odd, |e| io::Error::from_raw_os_error(-i32::from_ne_bytes(e)))),
            _ => found(socket(&m[HEAD..]).ok_or_else(odd)?),
        }
        b = b.get(size.next_multiple_of(4)..).unwrap_or_default();
    }
    Ok(false)
}

/// struct inet_diag_msg
fn socket(m: &[u8]) -> Option<Found> {
    let ip = match u16::from(*m.first()?) {
        2 => Ipv4Addr::from(<[u8; 4]>::try_from(m.get(8..12)?).ok()?).into(),
        10 => Ipv6Addr::from(<[u8; 16]>::try_from(m.get(8..24)?).ok()?).into(),
        _ => return None,
    };
    let half = |at: usize| Some(Cookie::from(u32::from_ne_bytes(m.get(at..at + 4)?.try_into().ok()?)));
    Some(Found { port: u16::from_be_bytes([m[4], m[5]]), ip, cookie: half(48)? << 32 | half(44)? })
}

#[cfg(test)]
mod tests {
    use super::*;
    use rustix::net::sockopt::socket_cookie;
    use std::net::{TcpListener, TcpStream, UdpSocket};

    #[test]
    fn finds_who_listens() {
        let t = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = t.local_addr().unwrap().port();
        let mine = socket_cookie(&t).unwrap();
        let one = IpAddr::from([127, 0, 0, 1]);
        let _connected = TcpStream::connect(("127.0.0.1", port)).unwrap();
        assert_eq!(receivers(Protocol::Tcp, one, port).unwrap(), [mine]);
        assert_eq!(receivers(Protocol::Tcp, [127, 0, 0, 2].into(), port).unwrap(), []);
        assert_eq!(receivers(Protocol::Udp, one, port).unwrap(), []);
        assert!(living().unwrap().contains(&mine));
        drop(t);
        assert_eq!(receivers(Protocol::Tcp, one, port).unwrap(), []);
    }

    #[test]
    fn finds_who_receives() {
        let u = UdpSocket::bind("[::]:0").unwrap();
        let port = u.local_addr().unwrap().port();
        let mine = socket_cookie(&u).unwrap();
        assert!(receivers(Protocol::Udp, [127, 0, 0, 1].into(), port).unwrap().contains(&mine)); // (both families)
        assert!(living().unwrap().contains(&mine));
    }

    #[test]
    fn an_odd_answer_is_an_error() {
        let mut none = |_: Found| panic!();
        assert!(parse(&[1, 0, 0], &mut none).is_err());
        assert!(parse(&[4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0], &mut none).is_err());
        let mut short = request(Protocol::Tcp, 2, 1);
        short.truncate(20);
        short[0] = 20;
        assert!(parse(&short, &mut none).is_err());
        let mut refused = vec![20, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
        refused.extend((-2i32).to_ne_bytes());
        assert_eq!(parse(&refused, &mut none).unwrap_err().raw_os_error(), Some(2));
    }
}

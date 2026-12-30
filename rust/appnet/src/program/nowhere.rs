//! Where a TCP connection that may not be is sent instead: a port of this program's own that nobody listens at. The kernel then refuses it as it does any other, at once or, to
//! a caller that does not wait, by the socket's error; no service of the computer hears of it, not one either that begins to listen just then.

use rustix::net::{bind, getsockname, socket_with, AddressFamily, SocketAddr, SocketAddrV4, SocketAddrV6, SocketFlags, SocketType};
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};
use std::os::fd::OwnedFd;

pub struct Nowhere {
    /// sockets with a port, which no other gets, and that do not listen; IPv6's is missing where the computer has none
    four: Option<(OwnedFd, u16)>,
    six: Option<(OwnedFd, u16)>,
}

impl Nowhere {
    pub fn new() -> Nowhere {
        Nowhere { four: held(SocketAddrV4::new(Ipv4Addr::LOCALHOST, 0).into()), six: held(SocketAddrV6::new(Ipv6Addr::LOCALHOST, 0, 0, 0).into()) }
    }

    /// ADDRESS (a sockaddr to IP, a loopback one) with such a port in its place. None: there is none.
    pub fn instead_of(&self, address: &[u8], ip: IpAddr) -> Option<Vec<u8>> {
        let (_, port) = if ip.is_ipv4() { &self.four } else { &self.six }.as_ref()?;
        let mut a = address.to_vec();
        a.get_mut(2..4)?.copy_from_slice(&port.to_be_bytes());
        // (all of 127.0.0.0/8 and 0.0.0.0 lead to this computer, the port is held at one address)
        match ip {
            IpAddr::V4(_) if a.len() >= 24 && a[0] == AddressFamily::INET6.as_raw() as u8 => a[20..24].copy_from_slice(&[127, 0, 0, 1]),
            IpAddr::V4(_) => a.get_mut(4..8)?.copy_from_slice(&[127, 0, 0, 1]),
            IpAddr::V6(_) => a.get_mut(8..24)?.copy_from_slice(&Ipv6Addr::LOCALHOST.octets()),
        }
        Some(a)
    }
}

fn held(at: SocketAddr) -> Option<(OwnedFd, u16)> {
    let s = socket_with(if at.is_ipv4() { AddressFamily::INET } else { AddressFamily::INET6 }, SocketType::STREAM, SocketFlags::CLOEXEC, None).ok()?;
    bind(&s, &at).ok()?;
    let port = SocketAddr::try_from(getsockname(&s).ok()?).ok()?.port();
    Some((s, port))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::ErrorKind;
    use std::net::{TcpListener, TcpStream};

    #[test]
    fn the_kernel_refuses_and_nobody_gets_the_port() {
        let n = Nowhere::new();
        let mut a = vec![2, 0, 0, 80, 127, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0];
        a = n.instead_of(&a, [127, 0, 1, 1].into()).unwrap();
        assert_eq!(a[4..8], [127, 0, 0, 1]);
        let port = u16::from_be_bytes([a[2], a[3]]);
        assert_eq!(TcpStream::connect(("127.0.0.1", port)).unwrap_err().kind(), ErrorKind::ConnectionRefused);
        assert_eq!(TcpListener::bind(("127.0.0.1", port)).unwrap_err().kind(), ErrorKind::AddrInUse);
        assert_eq!(TcpListener::bind(("0.0.0.0", port)).unwrap_err().kind(), ErrorKind::AddrInUse);
    }

    #[test]
    fn an_ipv4_address_in_an_ipv6_one_keeps_its_form() {
        let mut a = vec![10, 0, 0, 80, 0, 0, 0, 0];
        a.extend("::ffff:127.0.0.7".parse::<Ipv6Addr>().unwrap().octets());
        a.extend([0; 4]);
        let b = Nowhere::new().instead_of(&a, [127, 0, 0, 7].into()).unwrap();
        assert_eq!(b[8..24], "::ffff:127.0.0.1".parse::<Ipv6Addr>().unwrap().octets());
        assert_eq!(Nowhere { four: None, six: None }.instead_of(&a, [127, 0, 0, 7].into()), None);
    }
}

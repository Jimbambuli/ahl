//! Where an address leads. The computer's own services at its loopback addresses are what it keeps to itself; everything else is open to an app as to a phone in
//! the same network, the computer's address there too.

use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Target {
    /// to whoever listens on this computer at its loopback address (0.0.0.0 and :: lead there too)
    Loopback(IpAddr, u16),
    Elsewhere,
}

const UNSPEC: u16 = 0;
const INET: u16 = 2;
const INET6: u16 = 10;

/// ADDRESS: a sockaddr of whatever length the caller said. SENT: sendto's, for which the kernel takes one of no family as IPv4 (for connect it ends the connection).
pub fn target(address: &[u8], sent: bool) -> Target {
    let word = |at: usize| address.get(at..at + 2).map(|b| [b[0], b[1]]);
    let (Some(family), Some(port)) = (word(0).map(u16::from_ne_bytes), word(2).map(u16::from_be_bytes)) else { return Target::Elsewhere };
    let ip = match family {
        INET => four(address),
        UNSPEC if sent => four(address),
        INET6 => address.get(8..24).and_then(|b| <[u8; 16]>::try_from(b).ok()).map(|b| Ipv6Addr::from(b).to_canonical()),
        _ => None,
    };
    match ip {
        Some(ip) if ip.is_loopback() || ip.is_unspecified() => Target::Loopback(ip, port),
        _ => Target::Elsewhere, // (one that is too short, too: the kernel refuses it)
    }
}

fn four(address: &[u8]) -> Option<IpAddr> {
    address.get(4..8).and_then(|b| <[u8; 4]>::try_from(b).ok()).map(|b| Ipv4Addr::from(b).into())
}

/// Whether a socket bound to LOCAL gets what is sent to TO.
pub fn receives(local: IpAddr, to: IpAddr) -> bool {
    let local = local.to_canonical();
    local.is_unspecified() || to.is_unspecified() || local == to
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::SocketAddr;

    fn address(family: u16, a: &str) -> Vec<u8> {
        let mut b = family.to_ne_bytes().to_vec();
        match a.parse().unwrap() {
            SocketAddr::V4(a) => {
                b.extend(a.port().to_be_bytes());
                b.extend(a.ip().octets());
                b.extend([0; 8]);
            }
            SocketAddr::V6(a) => {
                b.extend(a.port().to_be_bytes());
                b.extend([0; 4]);
                b.extend(a.ip().octets());
                b.extend([0; 4]);
            }
        }
        b
    }

    #[test]
    fn what_the_computer_keeps_to_itself() {
        for (family, a, ip) in [
            (INET, "127.0.0.1:80", "127.0.0.1"),
            (INET, "127.0.1.1:80", "127.0.1.1"), // a Debian computer's own name
            (INET, "127.255.255.255:80", "127.255.255.255"),
            (INET, "0.0.0.0:80", "0.0.0.0"),
            (INET6, "[::1]:80", "::1"),
            (INET6, "[::]:80", "::"),
            (INET6, "[::ffff:127.0.0.1]:80", "127.0.0.1"),
            (INET6, "[::ffff:0.0.0.0]:80", "0.0.0.0"),
        ] {
            for sent in [false, true] {
                assert_eq!(target(&address(family, a), sent), Target::Loopback(ip.parse().unwrap(), 80), "{a}");
            }
        }
    }

    #[test]
    fn what_is_open() {
        for (family, a) in [
            (INET, "192.168.1.20:80"),
            (INET, "9.9.9.9:443"),
            (INET, "224.0.0.251:5353"),
            (INET, "255.255.255.255:9"),
            (INET6, "[2620:fe::fe]:443"),
            (INET6, "[fe80::1]:80"),
            (INET6, "[ff02::fb]:5353"),
            (INET6, "[::ffff:192.168.1.20]:80"),
        ] {
            assert_eq!(target(&address(family, a), false), Target::Elsewhere, "{a}");
        }
        assert_eq!(target(&[], false), Target::Elsewhere);
        assert_eq!(target(&address(INET, "127.0.0.1:80")[..6], false), Target::Elsewhere);
        assert_eq!(target(&address(INET6, "[::1]:80")[..23], false), Target::Elsewhere);
    }

    #[test]
    fn no_family_is_ipv4_when_sent_and_an_end_when_connected() {
        let a = address(UNSPEC, "127.0.0.1:53");
        assert_eq!(target(&a, true), Target::Loopback("127.0.0.1".parse().unwrap(), 53));
        assert_eq!(target(&a, false), Target::Elsewhere);
    }

    #[test]
    fn who_receives() {
        let ip = |s: &str| s.parse::<IpAddr>().unwrap();
        assert!(receives(ip("0.0.0.0"), ip("127.0.0.1")) && receives(ip("::"), ip("127.0.0.1")) && receives(ip("::ffff:127.0.0.1"), ip("127.0.0.1")));
        assert!(receives(ip("192.168.1.20"), ip("0.0.0.0")) && receives(ip("::1"), ip("::1")));
        assert!(!receives(ip("127.0.0.54"), ip("127.0.0.1")) && !receives(ip("::1"), ip("127.0.0.1")));
    }
}

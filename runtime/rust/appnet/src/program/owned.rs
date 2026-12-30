//! The apps' own sockets that can receive: the TCP ones that listen, the UDP ones with a port. Whoever may be reached at a loopback address is in here.

use crate::diag::{self, Cookie, Protocol};
use std::collections::HashSet;
use std::io;
use std::net::IpAddr;

pub struct Owned {
    all: HashSet<Cookie>,
    /// so many, and those that are gone are looked for
    enough: usize,
}

const FEW: usize = 1024;

impl Owned {
    pub fn new() -> Owned {
        Owned { all: HashSet::new(), enough: FEW }
    }

    /// The socket is about to listen or to get a port, or has one.
    pub fn add(&mut self, c: Cookie) {
        if self.all.len() >= self.enough && !self.all.contains(&c) {
            // (without the list all are kept: a cookie is never another socket's)
            if let Ok(living) = diag::living() {
                self.all.retain(|c| living.contains(c));
            }
            self.enough = FEW.max(2 * self.all.len());
        }
        self.all.insert(c);
    }

    /// Who would get what comes to IP:PORT.
    pub fn reached(&self, protocol: Protocol, ip: IpAddr, port: u16) -> io::Result<Reached> {
        let there = diag::receivers(protocol, ip, port)?;
        Ok(match there.iter().all(|c| self.all.contains(c)) {
            true if there.is_empty() => Reached::Nobody,
            true => Reached::Apps,
            false => Reached::Computer,
        })
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Reached {
    Nobody,
    Apps,
    /// one at least that is no app's
    Computer,
}

#[cfg(test)]
mod tests {
    use super::*;
    use rustix::net::sockopt::socket_cookie;
    use std::net::{TcpListener, UdpSocket};

    #[test]
    fn an_app_or_the_computer() {
        let mut o = Owned::new();
        let one = IpAddr::from([127, 0, 0, 1]);
        let t = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = t.local_addr().unwrap().port();
        assert_eq!(o.reached(Protocol::Tcp, one, port).unwrap(), Reached::Computer);
        o.add(socket_cookie(&t).unwrap());
        assert_eq!(o.reached(Protocol::Tcp, one, port).unwrap(), Reached::Apps);
        drop(t);
        assert_eq!(o.reached(Protocol::Tcp, one, port).unwrap(), Reached::Nobody);
    }

    #[test]
    fn those_that_are_gone_are_forgotten() {
        let mut o = Owned::new();
        let kept = UdpSocket::bind("127.0.0.1:0").unwrap();
        o.add(socket_cookie(&kept).unwrap());
        (0..3 * FEW as u64).for_each(|n| o.add(u64::MAX - n));
        assert!(o.all.len() <= FEW + 1 && o.all.contains(&socket_cookie(&kept).unwrap()), "{}", o.all.len());
    }
}

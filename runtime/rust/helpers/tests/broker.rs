//! ahl_desktop between a broker of the test and a bus of its own (AHL's data/bus.conf, which starts no service).

use base::wire::Reader;
use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::os::unix::process::CommandExt;
use std::process::{Child, Command, Stdio};
use std::time::Duration;

const CONNECT: u32 = 1;
const WATCH: u32 = 6;
const ANSWER: u32 = 0;
const ON_NAME: u32 = 102;

struct Killed(Child);

impl Drop for Killed {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

fn text(s: &str) -> Vec<u8> {
    [&(s.len() as i32).to_le_bytes()[..], s.as_bytes()].concat()
}

fn send(broker: &mut UnixStream, id: u32, code: u32, body: &[u8]) {
    let head: Vec<u8> = [body.len() as u32, id, code, 0].iter().flat_map(|v| v.to_le_bytes()).collect();
    broker.write_all(&[&head, body].concat()).unwrap();
}

/// The next frame: its id, its code, its body.
fn next(broker: &mut UnixStream) -> (u32, u32, Vec<u8>) {
    let mut head = [0; 16];
    broker.read_exact(&mut head).expect("a frame in time");
    let mut r = Reader::new(&head);
    let (length, id, code) = (r.u32().unwrap(), r.u32().unwrap(), r.u32().unwrap());
    let mut body = vec![0; length as usize];
    broker.read_exact(&mut body).unwrap();
    (id, code, body)
}

/// Each that watches a name is told at once who has it, also where the helper knows it already and nothing else comes from the bus.
#[test]
fn a_name_watched_twice() {
    let conf = concat!("--config-file=", env!("CARGO_MANIFEST_DIR"), "/../../data/bus.conf");
    let mut daemon = Killed(Command::new("dbus-daemon").args([conf, "--nofork", "--print-address"]).stdout(Stdio::piped()).spawn().expect("dbus-daemon"));
    let mut address = String::new();
    BufReader::new(daemon.0.stdout.take().unwrap()).read_line(&mut address).unwrap();
    let at = std::env::temp_dir().join(format!("ahl-broker-{}", std::process::id()));
    let listener = UnixListener::bind(&at).unwrap();
    let _helper = Killed(Command::new(env!("CARGO_BIN_EXE_ahl_helpers")).arg0("ahl_desktop").arg(&at).spawn().unwrap());
    let mut broker = listener.accept().unwrap().0;
    std::fs::remove_file(at).unwrap();
    broker.set_read_timeout(Some(Duration::from_secs(10))).unwrap();
    let connection = 1i64.to_le_bytes();
    send(&mut broker, 1, CONNECT, &[&connection[..], &[2], &text(address.trim())].concat());
    assert_eq!(next(&mut broker), (1, ANSWER, b"R".to_vec()));
    for registration in [10u32, 11, 12] {
        send(&mut broker, registration, WATCH, &[&connection[..], &registration.to_le_bytes(), &text("org.freedesktop.DBus"), &[0]].concat());
        assert_eq!(next(&mut broker), (registration, ANSWER, b"R".to_vec()));
        assert_eq!(next(&mut broker), (0, ON_NAME, [&registration.to_le_bytes()[..], &[1]].concat()));
    }
}

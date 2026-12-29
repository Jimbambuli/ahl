//! ahl_modem between a ModemManager of the test, on a bus of its own (AHL's data/bus.conf, which starts no service), and a HAL that writes down what it gets.

use base::bus::zvariant::{OwnedObjectPath, Value};
use base::bus::{body, Bus, Call, Event, Which};
use base::wait;
use rustix::net::{socketpair, AddressFamily, SocketFlags, SocketType};
use std::collections::HashMap;
use std::io::{BufRead, BufReader};
use std::os::fd::AsFd;
use std::os::unix::process::CommandExt;
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

const MM: &str = "org.freedesktop.ModemManager1";
const PATH: &str = "/org/freedesktop/ModemManager1";
const MESSAGING: &str = "org.freedesktop.ModemManager1.Modem.Messaging";
const LONG: Duration = Duration::from_secs(20);

struct Killed(Child);

impl Drop for Killed {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

fn path(name: &str) -> OwnedObjectPath {
    OwnedObjectPath::try_from(format!("{PATH}/{name}")).unwrap()
}

/// Two modems without a SIM; every SMS has the text TEXT.
struct ModemManager {
    bus: Bus<()>,
    text: &'static str,
}

impl ModemManager {
    fn new(address: &str, text: &'static str) -> ModemManager {
        let mut bus = Bus::open(Which::At(address), LONG).unwrap();
        bus.take_calls();
        let owned = bus.ask(Call::new("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName"), &(MM, 4u32)).unwrap();
        assert_eq!(body::<u32>(&owned).unwrap(), 1);
        ModemManager { bus, text }
    }

    /// Answers until the call METHOD has come.
    fn serve(&mut self, method: &str) {
        let end = Instant::now() + LONG;
        loop {
            let mut came = false;
            // (first what came while this side asked for its name)
            for e in self.bus.events() {
                let Event::Call(m) = e else { continue };
                let member = m.header().member().unwrap().to_string();
                came |= member == method;
                if member == "GetManagedObjects" {
                    let modem = || HashMap::from([(format!("{MM}.Modem"), HashMap::from([("State", Value::from(8i32))])), (MESSAGING.into(), HashMap::new())]);
                    self.bus.reply(&m, &(HashMap::from([(path("Modem/1"), modem()), (path("Modem/0"), modem())]),)).unwrap();
                } else {
                    let sms = HashMap::from([("State", Value::from(3u32)), ("PduType", 1u32.into()), ("Number", "1".into()), ("Text", self.text.into())]);
                    self.bus.reply(&m, &(sms,)).unwrap();
                }
            }
            if came {
                return;
            }
            wait::any(&[self.bus.as_fd()], Some(end)).unwrap();
            assert!(Instant::now() < end, "no {method}");
        }
    }

    fn received(&self, modem: &str, sms: &str) {
        self.bus.emit(&path(modem), MESSAGING, "Added", &(path(sms), true)).unwrap();
    }
}

#[test]
fn received_sms() {
    let conf = concat!("--config-file=", env!("CARGO_MANIFEST_DIR"), "/../../data/bus.conf");
    let mut daemon = Killed(Command::new("dbus-daemon").args([conf, "--nofork", "--print-address"]).stdout(Stdio::piped()).spawn().expect("dbus-daemon"));
    let mut address = String::new();
    BufReader::new(daemon.0.stdout.take().unwrap()).read_line(&mut address).unwrap();
    let address = address.trim();
    let mut first = ModemManager::new(address, "one");
    // (its end of the socket pair is its standard input)
    let (hal, own) = socketpair(AddressFamily::UNIX, SocketType::SEQPACKET, SocketFlags::CLOEXEC, None).unwrap();
    let mut helper = Command::new(env!("CARGO_BIN_EXE_ahl_helpers"));
    helper.arg0("ahl_modem").arg("serve").env("DBUS_SYSTEM_BUS_ADDRESS", address).stdin(Stdio::from(own)).stderr(Stdio::null());
    let _helper = Killed(helper.spawn().unwrap());
    let (post, lines) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let mut buffer = vec![0; 1 << 16];
        while let Ok(Some((n, _))) = base::message::receive(&hal, &mut buffer) {
            let text = String::from_utf8_lossy(&buffer[..n]).into_owned();
            if !text.lines().all(|l| post.send(l.trim_end_matches('\0').to_string()).is_ok()) {
                return;
            }
        }
    });
    let mut came = vec![];
    let mut until = |line: &str| {
        while came.last().is_none_or(|l| l != line) {
            came.push(lines.recv_timeout(LONG).expect(line));
        }
        came.iter().filter(|l| *l == "sms").count()
    };
    first.serve("GetManagedObjects");
    until("sim=0");
    // the world's modem is the first one
    first.received("Modem/1", "SMS/7");
    first.received("Modem/0", "SMS/0");
    first.serve("GetAll");
    assert_eq!(until("text=6f6e65"), 1);
    // another ModemManager gives its SMS the same paths
    drop(first);
    until("modem=0");
    let mut second = ModemManager::new(address, "two");
    second.serve("GetManagedObjects");
    until("sim=0");
    second.received("Modem/0", "SMS/0");
    second.serve("GetAll");
    assert_eq!(until("text=74776f"), 2);
}

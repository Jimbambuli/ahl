//! ahl_bluetooth: the one process of the world that talks to org.bluez on the system bus, for the stack app through the service ahl.bluetooth
//! (aosp/vendor/ahl/hal/bluetooth; ahl_bluetooth.h has the protocol and this helper's rules towards the desktop). It runs in a sandbox of its own
//! (ahl sandbox helper bluetooth), whose one way out is the world's filtered system bus.
//!
//!   ahl_bluetooth         prints adapter, le, peripheral, powered (a word per line) as the desktop has them
//!   ahl_bluetooth serve   serves the service at the other end of its standard input, until that is closed
//!
//! The adapter is BlueZ's first one; without the system bus or org.bluez there is none. Known limits (BlueZ gives no means to tell): a pairing
//! the desktop removes and makes again while no world runs stays the world's; a link is closed with the world's last use even if the desktop
//! uses it meanwhile.

#![forbid(unsafe_code)]

mod bluez;
mod bonds;
mod helper;
mod offers;
mod protocol;
mod session;
mod view;

use base::bus::{Bus, Call, Objects, Which};
use base::{Failed, Result};
use bluez::SERVICE;
use std::time::Duration;
use view::View;

/// How long the bus may take at the start.
const OPEN: Duration = Duration::from_secs(5);

pub fn main() -> std::process::ExitCode {
    base::ended("ahl_bluetooth", run())
}

fn run() -> Result<()> {
    let args: Vec<_> = std::env::args().skip(1).collect();
    match args.iter().map(String::as_str).collect::<Vec<_>>()[..] {
        [] => probe(),
        ["serve"] => helper::Helper::new(base::helper::socket()?)?.serve(),
        _ => Err(Failed { status: 2, text: "usage: ahl_bluetooth [serve]".into() }),
    }
}

/// Without the bus or BlueZ there is no adapter; that is no failure.
fn probe() -> Result<()> {
    let mut objects = Objects::new(SERVICE, "/");
    let asked = Bus::<()>::open(Which::System, OPEN).map_err(|e| e.text).and_then(|mut bus| {
        let all = bus.ask(Call::new(SERVICE, "/", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects").no_start(), &());
        all.and_then(|m| objects.managed(&m)).map_err(|e| e.to_string())
    });
    if let Err(e) = asked {
        eprintln!("ahl_bluetooth: {e}");
    }
    let v = View(&objects);
    if let Some(a) = v.adapter() {
        let (central, peripheral) = v.roles(a);
        for (is, word) in [(true, "adapter"), (central, "le"), (peripheral, "peripheral"), (v.powered(a), "powered")] {
            if is {
                println!("{word}");
            }
        }
    }
    Ok(())
}

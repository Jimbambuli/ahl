//! ahl_check kernel|vulkan|lacks NUMBER|textures NUMBER|devices|wayland: what AHL's check of the system cannot ask from a shell, a fact a line:
//!   kernel    "userfaultfd yes|no", as ART's garbage collector uses it (user faults only), and "landlock ABI" (0: none)
//!   vulkan    "gpu NAME (DRIVER), Vulkan X.Y" or "cpu NAME" for each device the machine's loader finds; behind it "nvidia VERSION" if its driver is NVIDIA's own
//!   lacks     of the device of that number: "id VENDOR:DEVICE[@SLOT]", "card TEXT", "textures KIND...", "lacks WHOSE: TEXT" (what Android or AHL asks for and the driver has not), "end"
//!   textures  of that device: "textures KIND...", the kinds of compressed textures it takes, of ETC2 and ASTC
//!   devices   "device PATH" for each file below /dev that the drivers of the graphics cards have open once a card is in use
//!   wayland   "global NAME VERSION" for each global of the compositor; exit status 1 without one
//! One subject a call: a driver that crashes or hangs takes only its own answer along.

mod kernel;
mod lacks;
mod vulkan;

use base::{About, Failed, Result};
use std::fmt::Write;
use wayland_client::protocol::wl_registry;
use wayland_client::{Connection, Dispatch, QueueHandle};

fn main() {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    let told = match args.iter().map(|a| a.to_str()).collect::<Vec<_>>()[..] {
        [Some("kernel")] => Ok(kernel::told()),
        [Some("vulkan")] => vulkan::told(),
        [Some("lacks"), Some(number)] => lacks::tell(number).map(|()| String::new()),
        [Some("textures"), Some(number)] => lacks::textures(number),
        [Some("devices")] => vulkan::devices(),
        [Some("wayland")] => globals(),
        _ => Err(Failed { status: 2, text: "usage: ahl_check kernel|vulkan|lacks NUMBER|textures NUMBER|devices|wayland".into() }),
    };
    kernel::end(match told {
        Ok(text) => {
            print!("{text}");
            0
        }
        Err(failed) => {
            eprintln!("ahl_check: {}", failed.text);
            failed.status
        }
    })
}

#[derive(Default)]
struct Globals(String);

impl Dispatch<wl_registry::WlRegistry, ()> for Globals {
    fn event(told: &mut Self, _: &wl_registry::WlRegistry, e: wl_registry::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        if let wl_registry::Event::Global { interface, version, .. } = e {
            let _ = writeln!(told.0, "global {interface} {version}");
        }
    }
}

fn globals() -> Result<String> {
    let connection = base::wayland::connect()?;
    let mut queue = connection.new_event_queue();
    connection.display().get_registry(&queue.handle(), ());
    let mut told = Globals::default();
    queue.roundtrip(&mut told).about("the globals")?;
    Ok(told.0)
}

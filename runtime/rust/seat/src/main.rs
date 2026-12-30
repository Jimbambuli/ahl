//! ahl_seat: what the desktop's seats, its first output and its buffers have now, for what a world starts with (ahl world, ahl.DesktopDensity,
//! ahl.DesktopBuffers): "touch" if a seat has touch; "scale N", the first output's pixels per logical pixel in 1/120 (as the composer HAL finds it);
//! "dmabuf FOURCC MODIFIER...", the DRM format modifiers (hexadecimal) it takes for each format of an Android window. Without a compositor it says
//! nothing. ahl_seat card: MAJOR:MINOR of the graphics card the compositor draws with, alone. Mutter gives a seat touch only after the first touch since the session started; KWin while a touch device is there.

#![forbid(unsafe_code)]

use base::{About, Result};
use std::fmt::Write;
use std::process::ExitCode;
use wayland_client::protocol::{wl_output, wl_registry, wl_seat};
use wayland_client::{delegate_noop, Connection, Dispatch, QueueHandle, WEnum};
use wayland_protocols::wp::linux_dmabuf::zv1::client::{zwp_linux_dmabuf_feedback_v1, zwp_linux_dmabuf_v1};
use wayland_protocols::xdg::xdg_output::zv1::client::{zxdg_output_manager_v1, zxdg_output_v1};

/// The formats of an Android window, by their DRM names.
const FORMATS: [&str; 7] = ["AB24", "XB24", "AR24", "XR24", "RG16", "AB30", "AB4H"];
/// As many modifiers of a format as gralloc reads.
const MODIFIERS: usize = 64;

#[derive(Default)]
struct Desktop {
    touch: bool,
    /// the first output; the size of its mode, its logical one, its own scale
    output: Option<wl_output::WlOutput>,
    pixels: (i32, i32),
    logical: (i32, i32),
    factor: Option<i32>,
    outputs: Option<zxdg_output_manager_v1::ZxdgOutputManagerV1>,
    /// of each of FORMATS
    modifiers: [Vec<u64>; FORMATS.len()],
}

fn main() -> ExitCode {
    let card = std::env::args_os().nth(1).is_some_and(|a| a == "card");
    base::ended("ahl_seat", if card { run_card() } else { run() })
}

/// The compositor's card, as it tells who allocates buffers for it.
#[derive(Default)]
struct Compositor {
    card: Option<u64>,
}

fn run_card() -> Result<()> {
    let Ok(connection) = base::wayland::connect() else { return Ok(()) };
    let mut queue = connection.new_event_queue();
    connection.display().get_registry(&queue.handle(), ());
    let mut compositor = Compositor::default();
    queue.roundtrip(&mut compositor).about("the globals")?;
    queue.roundtrip(&mut compositor).about("the compositor's card")?;
    if let Some(card) = compositor.card {
        println!("{}:{}", rustix::fs::major(card), rustix::fs::minor(card));
    }
    Ok(())
}

impl Dispatch<wl_registry::WlRegistry, ()> for Compositor {
    fn event(_: &mut Self, r: &wl_registry::WlRegistry, e: wl_registry::Event, _: &(), _: &Connection, all: &QueueHandle<Self>) {
        let wl_registry::Event::Global { name, interface, version } = e else { return };
        if interface == "zwp_linux_dmabuf_v1" && version >= 4 {
            r.bind::<zwp_linux_dmabuf_v1::ZwpLinuxDmabufV1, _, _>(name, 4, all, ()).get_default_feedback(all, ());
        }
    }
}

impl Dispatch<zwp_linux_dmabuf_feedback_v1::ZwpLinuxDmabufFeedbackV1, ()> for Compositor {
    fn event(
        c: &mut Self,
        _: &zwp_linux_dmabuf_feedback_v1::ZwpLinuxDmabufFeedbackV1,
        e: zwp_linux_dmabuf_feedback_v1::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        if let zwp_linux_dmabuf_feedback_v1::Event::MainDevice { device } = e {
            c.card = device.try_into().ok().map(u64::from_ne_bytes); // (a dev_t)
        }
    }
}

delegate_noop!(Compositor: ignore zwp_linux_dmabuf_v1::ZwpLinuxDmabufV1);

fn run() -> Result<()> {
    let Ok(connection) = base::wayland::connect() else { return Ok(()) };
    let mut queue = connection.new_event_queue();
    let all = queue.handle();
    connection.display().get_registry(&all, ());
    let mut desktop = Desktop::default();
    queue.roundtrip(&mut desktop).about("the globals")?;
    if let (Some(output), Some(outputs)) = (&desktop.output, &desktop.outputs) {
        outputs.get_xdg_output(output, &all, ());
    }
    // the seats' capabilities, the output's mode and size, the buffers' formats
    queue.roundtrip(&mut desktop).about("the desktop")?;
    print!("{}", desktop.told());
    Ok(())
}

impl Desktop {
    fn told(&self) -> String {
        let mut text = String::new();
        if self.touch {
            text += "touch\n";
        }
        if let Some(scale) = self.scale() {
            let _ = writeln!(text, "scale {scale}");
        }
        for (format, modifiers) in FORMATS.iter().zip(&self.modifiers).filter(|(_, m)| !m.is_empty()) {
            let all: String = modifiers.iter().map(|m| format!(" {m:x}")).collect();
            let _ = writeln!(text, "dmabuf {format}{all}");
        }
        text
    }

    /// In 1/120. (By the longer sides: an output may be turned.)
    fn scale(&self) -> Option<i32> {
        if self.pixels.0 <= 0 || self.pixels.1 <= 0 {
            return None;
        }
        let longer = |size: (i32, i32)| f64::from(size.0.max(size.1));
        Some(match self.logical {
            (1.., _) => (120.0 * longer(self.pixels) / longer(self.logical) + 0.5) as i32,
            _ => 120i32.saturating_mul(self.factor.unwrap_or(1)),
        })
    }
}

impl Dispatch<wl_registry::WlRegistry, ()> for Desktop {
    fn event(d: &mut Self, r: &wl_registry::WlRegistry, e: wl_registry::Event, _: &(), _: &Connection, all: &QueueHandle<Self>) {
        let wl_registry::Event::Global { name, interface, version } = e else { return };
        match interface.as_str() {
            "wl_seat" => drop(r.bind::<wl_seat::WlSeat, _, _>(name, version.min(2), all, ())),
            "wl_output" if d.output.is_none() => d.output = Some(r.bind(name, version.min(2), all, ())),
            "zxdg_output_manager_v1" => d.outputs = Some(r.bind(name, version.min(2), all, ())),
            // (from 4 on another way tells them)
            "zwp_linux_dmabuf_v1" if version >= 3 => drop(r.bind::<zwp_linux_dmabuf_v1::ZwpLinuxDmabufV1, _, _>(name, 3, all, ())),
            _ => {}
        }
    }
}

impl Dispatch<wl_seat::WlSeat, ()> for Desktop {
    fn event(d: &mut Self, _: &wl_seat::WlSeat, e: wl_seat::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        if let wl_seat::Event::Capabilities { capabilities } = e {
            // (the bit, whatever others a newer compositor has)
            d.touch |= u32::from(capabilities) & wl_seat::Capability::Touch.bits() != 0;
        }
    }
}

impl Dispatch<wl_output::WlOutput, ()> for Desktop {
    fn event(d: &mut Self, _: &wl_output::WlOutput, e: wl_output::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        match e {
            wl_output::Event::Mode { flags: WEnum::Value(flags), width, height, .. } if flags.contains(wl_output::Mode::Current) => d.pixels = (width, height),
            wl_output::Event::Scale { factor } if factor > 0 => d.factor = Some(factor),
            _ => {}
        }
    }
}

impl Dispatch<zxdg_output_v1::ZxdgOutputV1, ()> for Desktop {
    fn event(d: &mut Self, _: &zxdg_output_v1::ZxdgOutputV1, e: zxdg_output_v1::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        if let zxdg_output_v1::Event::LogicalSize { width, height } = e {
            d.logical = (width, height);
        }
    }
}

impl Dispatch<zwp_linux_dmabuf_v1::ZwpLinuxDmabufV1, ()> for Desktop {
    fn event(d: &mut Self, _: &zwp_linux_dmabuf_v1::ZwpLinuxDmabufV1, e: zwp_linux_dmabuf_v1::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        if let zwp_linux_dmabuf_v1::Event::Modifier { format, modifier_hi, modifier_lo } = e {
            let known = FORMATS.iter().position(|f| f.as_bytes() == format.to_le_bytes());
            if let Some(i) = known.filter(|i| d.modifiers[*i].len() < MODIFIERS) {
                d.modifiers[i].push((u64::from(modifier_hi) << 32) | u64::from(modifier_lo));
            }
        }
    }
}

delegate_noop!(Desktop: ignore zxdg_output_manager_v1::ZxdgOutputManagerV1);

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_is_told() {
        assert_eq!(Desktop::default().told(), "");
        let scaled = |pixels, logical, factor| Desktop { pixels, logical, factor, ..Desktop::default() }.told();
        assert_eq!(scaled((3840, 2160), (2560, 1440), Some(2)), "scale 180\n");
        assert_eq!(scaled((1080, 2340), (900, 390), Some(3)), "scale 312\n"); // (turned)
        assert_eq!(scaled((3840, 2160), (0, 0), Some(2)), "scale 240\n");
        assert_eq!(scaled((3840, 2160), (0, 0), None), "scale 120\n");
        assert_eq!(scaled((0, 2160), (1, 1), None), "");
        let mut d = Desktop { touch: true, ..Desktop::default() };
        d.modifiers[1] = vec![0, 0x0200_0000_0000_0a01];
        assert_eq!(d.told(), "touch\ndmabuf XB24 0 200000000000a01\n");
    }
}

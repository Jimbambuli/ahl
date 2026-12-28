//! The devices that come and go: of the sound server's sinks and sources those Android is told of, and which one Android's address names.
#![forbid(unsafe_code)]

/// A sink or a source of the sound server's.
#[derive(Clone, PartialEq, Eq, Debug, Default)]
pub struct Node {
    pub name: String,
    pub description: String,
    /// its Bluetooth device's address, "" if none
    pub bluetooth: String,
    /// its ALSA card and PCM device
    pub card: Option<u32>,
    pub pcm: Option<u32>,
    pub input: bool,
    pub usb: bool,
    pub headset: bool,
    pub hdmi: bool,
}

/// ahl_audio_device.kind
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum DeviceKind {
    Usb = 1,
    UsbHeadset = 2,
    Hdmi = 3,
}

#[derive(Clone, PartialEq, Eq, Debug)]
pub struct Device {
    pub input: bool,
    pub kind: DeviceKind,
    pub name: String,
    pub description: String,
    pub address: String,
}

/// An HDMI sink's address: AudioPolicy takes 31 characters, a node's name may have more, alike but for its end: the name's hash (FNV-1a).
fn hdmi_address(name: &str) -> String {
    let hash = name.bytes().fold(2166136261u32, |h, b| (h ^ u32::from(b)).wrapping_mul(16777619));
    format!("hdmi={hash:08x}")
}

fn is_bluetooth(address: &str) -> bool {
    address.len() == 17 && address.split(':').count() == 6 && address.split(':').all(|b| b.len() == 2 && b.bytes().all(|c| c.is_ascii_hexdigit()))
}

impl Node {
    fn usb_address(&self) -> Option<String> {
        self.card.map(|c| format!("card={c};device={}", self.pcm.unwrap_or(0)))
    }

    /// As Android is told of it. None for the others (the desktop's own card, Bluetooth, virtual sinks): the attached speaker and microphone are the
    /// desktop's default ones. A USB device is known by its ALSA card.
    pub fn device(&self) -> Option<Device> {
        let (kind, address) = match (self.usb, self.hdmi && !self.input) {
            (true, _) => (if self.headset { DeviceKind::UsbHeadset } else { DeviceKind::Usb }, self.usb_address()?),
            (_, true) => (DeviceKind::Hdmi, hdmi_address(&self.name)),
            _ => return None,
        };
        Some(Device { input: self.input, kind, name: self.name.clone(), description: self.description.clone(), address })
    }

    /// Is it the device with Android's address ADDRESS?
    pub fn is(&self, address: &str) -> bool {
        match address {
            a if a.starts_with("card=") => self.usb_address().is_some_and(|own| own == a),
            a if is_bluetooth(a) => self.bluetooth.eq_ignore_ascii_case(a),
            a => !self.name.is_empty() && hdmi_address(&self.name) == a,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn addresses() {
        let usb = Node { usb: true, card: Some(2), input: true, ..Node::default() };
        assert_eq!(usb.device().map(|d| (d.kind, d.address)), Some((DeviceKind::Usb, "card=2;device=0".into())));
        assert_eq!(Node { headset: true, ..usb.clone() }.device().unwrap().kind, DeviceKind::UsbHeadset);
        assert_eq!(Node { card: None, ..usb.clone() }.device(), None);
        assert!(usb.is("card=2;device=0") && !usb.is("card=2;device=1") && !usb.is("card=2") && !usb.is(""));
        let hdmi = Node { hdmi: true, name: "alsa_output.hdmi-stereo".into(), ..Node::default() };
        let address = hdmi.device().unwrap().address;
        assert!(address.len() == 13 && hdmi.is(&address) && !Node { name: "alsa_output.hdmi-stereo2".into(), ..hdmi.clone() }.is(&address));
        assert_eq!(Node { input: true, ..hdmi }.device(), None);
        let bt = Node { bluetooth: "00:1a:7d:da:71:0A".into(), ..Node::default() };
        assert!(bt.device().is_none() && bt.is("00:1A:7D:DA:71:0a") && !bt.is("00:1A:7D:DA:71:0b") && !Node::default().is("00:1A:7D:DA:71:0a"));
    }
}

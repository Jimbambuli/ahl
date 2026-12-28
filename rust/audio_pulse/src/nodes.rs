//! The server's sinks and sources as Android is told of them.
#![forbid(unsafe_code)]

use crate::pulse::Info;
use audio::Node;

/// (the server gives a sink and a source its card's properties, too)
pub fn node(i: &Info, input: bool) -> Node {
    let [bus, form, string, profile, card, pcm] = &i.props;
    let is = |v: &Option<String>, what: &str| v.as_deref() == Some(what);
    let has = |v: &Option<String>, what: &str| v.as_ref().is_some_and(|v| v.contains(what));
    let number = |v: &Option<String>| v.as_ref()?.parse().ok();
    Node {
        name: i.name.clone(),
        description: i.description.clone(),
        bluetooth: string.clone().filter(|_| is(bus, "bluetooth")).unwrap_or_default(),
        card: number(card),
        pcm: number(pcm),
        input,
        usb: is(bus, "usb"),
        headset: has(form, "headset") || has(form, "headphone"),
        hdmi: has(profile, "hdmi") || i.name.contains("hdmi"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nodes() {
        let some = |v: &str| (!v.is_empty()).then(|| v.to_owned());
        let info = |name: &str, props: [&str; 6]| Info { name: name.into(), description: "D".into(), props: props.map(some), ..Info::default() };
        let usb = node(&info("in", ["usb", "headset", "hw:2", "input:mono", "2", "0"]), true);
        assert_eq!((usb.device().unwrap().address, usb.headset, &*usb.bluetooth), ("card=2;device=0".into(), true, ""));
        let bt = node(&info("bt", ["bluetooth", "headphone", "00:1A:7D:DA:71:0A", "a2dp-sink", "", ""]), false);
        assert!(bt.device().is_none() && bt.is("00:1a:7d:da:71:0a"));
        assert!(node(&info("alsa.hdmi-stereo", ["pci", "", "", "", "0", "3"]), false).hdmi);
    }
}

//! The messages of the radio HAL's socket (aosp/vendor/ahl/hal/radio/ahl_modem.h): text, its first line the kind, then KEY=VALUE.

use base::{Failed, Result};
use std::collections::HashMap;
use std::fmt::{Display, Write};

/// AHL_MODEM_MAX
pub const MAX: usize = 65536;

/// A message to the HAL. What does not fit any more is left out as a whole line.
pub struct Packet(String);

impl Packet {
    pub fn new(kind: &str) -> Packet {
        Packet(format!("{kind}\n"))
    }

    /// A line of its own whatever VALUE is.
    pub fn put(&mut self, key: &str, value: impl Display) {
        let before = self.0.len();
        let _ = write!(self.0, "{key}=");
        let at = self.0.len();
        let _ = write!(self.0, "{value}");
        if self.0[at..].contains(['\n', '\r']) {
            let line = self.0.split_off(at).replace(['\n', '\r'], " ");
            self.0 += &line;
        }
        self.0.push('\n');
        if self.0.len() > MAX {
            eprintln!("ahl_modem: {key} is too long for the HAL");
            self.0.truncate(before);
        }
    }

    pub fn put_some(&mut self, key: &str, value: Option<impl Display>) {
        if let Some(v) = value {
            self.put(key, v);
        }
    }

    pub fn put_hex(&mut self, key: &str, bytes: &[u8]) {
        let hex = bytes.iter().fold(String::new(), |mut s, b| {
            let _ = write!(s, "{b:02x}");
            s
        });
        self.put(key, hex);
    }

    pub fn bytes(&self) -> &[u8] {
        self.0.as_bytes()
    }
}

#[derive(Debug, PartialEq)]
pub enum Content {
    Text(String),
    Data(Vec<u8>),
}

/// The HAL's "send": an SMS of Android's.
#[derive(Debug, PartialEq)]
pub struct Send {
    pub id: u32,
    pub number: String,
    pub smsc: Option<String>,
    pub report: bool,
    /// none: it is not readable, which is the answer the HAL gets
    pub content: Option<Content>,
}

impl TryFrom<&[u8]> for Send {
    type Error = Failed;

    fn try_from(message: &[u8]) -> Result<Send> {
        let text = std::str::from_utf8(message).map_err(|_| Failed::new("a message of the HAL that is no text"))?;
        let mut lines = text.split('\n');
        let kind = lines.next().unwrap_or_default();
        if kind != "send" {
            return Err(Failed::new("a message of the HAL of a kind that is not known"));
        }
        let mut values: HashMap<&str, &str> = lines.filter_map(|l| l.split_once('=')).collect();
        let id = values.get("id").and_then(|i| i.parse().ok()).ok_or_else(|| Failed::new("an SMS of the HAL without a number of its own"))?;
        let content = match (values.get("text"), values.get("data")) {
            (Some(t), _) => unhex(t).and_then(|t| String::from_utf8(t).ok()).map(Content::Text),
            (None, Some(d)) => unhex(d).map(Content::Data),
            (None, None) => None,
        };
        Ok(Send {
            id,
            number: values.remove("number").unwrap_or_default().into(),
            smsc: values.remove("smsc").filter(|s| !s.is_empty()).map(Into::into),
            report: values.get("report") == Some(&"1"),
            content,
        })
    }
}

fn unhex(hex: &str) -> Option<Vec<u8>> {
    let digit = |b: u8| char::from(b).to_digit(16);
    let pairs = hex.as_bytes().chunks(2);
    pairs.map(|p| if let [hi, lo] = p { u8::try_from(digit(*hi)? * 16 + digit(*lo)?).ok() } else { None }).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn read(m: &str) -> Result<Send> {
        Send::try_from(m.as_bytes())
    }

    #[test]
    fn what_the_hal_sends() {
        let s = read("send\nid=7\nnumber=+41790000000\ntext=c3a4310a\nsmsc=\nreport=1\n").unwrap();
        assert_eq!(s, Send { id: 7, number: "+41790000000".into(), smsc: None, report: true, content: Some(Content::Text("\u{e4}1\n".into())) });
        let s = read("send\nid=8\nnumber=1\ndata=00fF\nsmsc=2\n").unwrap();
        assert_eq!((s.content, s.smsc, s.report), (Some(Content::Data(vec![0, 255])), Some("2".into()), false));
        // not readable is not empty
        for content in ["text=0", "text=0g", "text=ff", "data=+1", "data=\u{e4}\u{e4}", "other=1"] {
            assert_eq!(read(&format!("send\nid=9\nnumber=1\n{content}\n")).unwrap().content, None, "{content}");
        }
        for m in ["", "\n", "other\nid=1\n", "send\n", "send\nid=\n", "send\nid=-1\n", "send\nid=99999999999\n"] {
            assert!(read(m).is_err(), "{m}");
        }
        assert!(Send::try_from(&b"send\nid=1\nnumber=\xff\n"[..]).is_err());
    }

    #[test]
    fn a_value_stays_a_line() {
        let mut p = Packet::new("state");
        p.put("opname", "a\nsim=0\r");
        p.put_some("own", None::<&str>);
        p.put_hex("text", &[0, 0xab]);
        p.put("long", "x".repeat(MAX));
        p.put("tech", 5u32);
        assert_eq!(p.bytes(), b"state\nopname=a sim=0 \ntext=00ab\ntech=5\n");
    }
}

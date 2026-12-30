//! The protocol between the Codec2 HAL and its VA-API helper (aosp/vendor/ahl/hal/codec2/ahl_vaapi.h): what the HAL says as a type of its
//! own, checked while it is read, and what it is answered. The HAL's numbers are nothing to rely on: every size, place and index of a message
//! has its bounds here or, where only the picture or the buffer tells them, where it is used.

#![forbid(unsafe_code)]

use base::wire::Reader;
use base::{Failed, Result};
use std::os::fd::OwnedFd;

/// sizeof(ahl_vaapi_msg)
pub const SIZE: usize = 136;
/// The largest width and height of a picture.
pub const MAX_SIZE: u32 = 4096;
/// Sessions at once.
pub const MAX_DECODERS: usize = 32;
pub const MAX_ENCODERS: usize = 8;

const PROBE: u32 = 1;
const OPEN: u32 = 2;
const INPUT: u32 = 3;
const DECODE: u32 = 4;
const FRAME: u32 = 5;
const OUTPUT: u32 = 6;
const FLUSH: u32 = 7;
const DONE: u32 = 8;
const ENCODE: u32 = 9;
const PACKET: u32 = 10;
const LIMITS: u32 = 11;
const LOST: u32 = 12;

const FLAG_EOS: u32 = 1;
const FLAG_DONE_DELAY: u32 = 1;
const FLAG_FRAME_10BIT: u32 = 1;
const FLAG_OUTPUT_P010: u32 = 1;
const FLAG_OPEN_ENCODER: u32 = 1;
const FLAG_SYNC: u32 = 2;
const FLAG_PACKET_KEY: u32 = 1;
const FLAG_PACKET_CONFIG: u32 = 2;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Kind {
    Avc,
    Hevc,
    Vp9,
    Av1,
}

impl Kind {
    pub const ALL: [Kind; 4] = [Kind::Avc, Kind::Hevc, Kind::Vp9, Kind::Av1];

    pub fn of(number: u32) -> Option<Kind> {
        Kind::ALL.get(number as usize).copied()
    }

    /// Its bits in the answer to PROBE: decoded with 8 bit, decoded with 10 bit, encoded.
    pub fn decoded(self) -> u32 {
        1 << self as u32
    }

    pub fn decoded_10bit(self) -> u32 {
        1 << (4 + self as u32)
    }

    pub fn encoded(self) -> u32 {
        1 << (8 + self as u32)
    }
}

/// A buffer's planes of a picture, by the DRM formats of their samples.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Format {
    Nv12,
    P010,
    /// Y, Cb, Cr
    Yuv420,
    /// bytes R, G, B, A
    Rgba,
    Rgbx,
}

impl Format {
    fn of(fourcc: u32) -> Option<Format> {
        match &fourcc.to_le_bytes() {
            b"NV12" => Some(Format::Nv12),
            b"YU12" => Some(Format::Yuv420),
            b"AB24" => Some(Format::Rgba),
            b"XB24" => Some(Format::Rgbx),
            _ => None,
        }
    }

    /// The bytes of a sample (of a pair of chroma samples) of each plane.
    pub fn samples(self) -> &'static [u32] {
        match self {
            Format::Nv12 => &[1, 2],
            Format::P010 => &[2, 4],
            Format::Yuv420 => &[1, 1, 1],
            Format::Rgba | Format::Rgbx => &[4],
        }
    }
}

/// Where a picture is in a buffer.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Layout {
    pub format: Format,
    pub width: u32,
    pub height: u32,
    pub offset: [u32; 3],
    pub pitch: [u32; 3],
}

impl Layout {
    /// The first plane that does not lie within SIZE bytes.
    pub fn beyond(&self, size: u64) -> Option<usize> {
        let fits = |plane: usize, bytes: u32| {
            let half = |n: u32| if plane == 0 { u64::from(n) } else { u64::from(n).div_ceil(2) };
            let (row, rows, pitch) = (half(self.width) * u64::from(bytes), half(self.height), u64::from(self.pitch[plane]));
            row > 0 && rows > 0 && row <= pitch && u64::from(self.offset[plane]) + (rows - 1) * pitch + row <= size
        };
        self.format.samples().iter().enumerate().position(|(i, bytes)| !fits(i, *bytes))
    }
}

/// The code points of ITU-T H.273 (2: unspecified), range 0 unknown, 1 limited, 2 full.
#[derive(Clone, Copy, PartialEq, Eq, Debug, Default)]
pub struct Colour {
    pub primaries: u8,
    pub transfer: u8,
    pub matrix: u8,
    pub range: u8,
}

/// Static HDR metadata in the units of CTA-861.3 (ahl_vaapi_hdr); all 0: none.
#[derive(Clone, Copy, PartialEq, Eq, Debug, Default)]
pub struct Hdr {
    /// x, y of red, green, blue and white
    pub xy: [u16; 8],
    pub max_luminance: u32,
    pub min_luminance: u32,
    pub max_cll: u16,
    pub max_fall: u16,
}

/// An encoder's bit and frame rate, which every picture may change.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Rates {
    pub bitrate: u32,
    pub num: i32,
    pub den: i32,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Mode {
    Vbr,
    Cbr,
    /// a quantizer (0: the encoder's choice)
    Cqp(u32),
}

/// What an encoder opens with.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Settings {
    pub rates: Rates,
    pub mode: Mode,
    /// pictures from one sync frame to the next; 0: only the first is one
    pub gop: u32,
    /// H.264's profile_idc
    pub profile: u32,
    /// as the bitstream has it; 0: the encoder's choice
    pub level: u32,
    pub colour: Colour,
}

/// What the HAL asks at the control socket.
#[derive(PartialEq, Eq, Debug)]
pub enum Request {
    Probe,
    Limits(Kind),
    Open {
        kind: Kind,
        encoder: bool,
    },
    /// one that is refused
    Unknown,
}

impl Request {
    /// The request and its tag, which its answer has too.
    pub fn read(message: &[u8]) -> Result<(u64, Request)> {
        let m = Message::read(message)?;
        let kind = u32::try_from(m.status).ok().and_then(Kind::of);
        let request = match (m.kind, kind) {
            (PROBE, _) => Request::Probe,
            (LIMITS, Some(kind)) => Request::Limits(kind),
            (OPEN, Some(kind)) => Request::Open { kind, encoder: m.flags & FLAG_OPEN_ENCODER != 0 },
            _ => Request::Unknown,
        };
        Ok((m.tag, request))
    }
}

/// What the HAL asks at a session's socket.
#[derive(Debug)]
pub enum Ask {
    /// a file of that many bytes for the bitstream; no answer
    Input(OwnedFd, u32),
    Decode {
        size: u32,
        tag: u64,
        eos: bool,
    },
    /// the picture into the buffer
    Output {
        id: u32,
        buffer: OwnedFd,
        layout: Layout,
    },
    /// no answer
    Drop {
        id: u32,
    },
    Encode {
        picture: Option<Picture>,
        tag: u64,
        eos: bool,
    },
    Flush,
    /// one that is refused: its numbers are none of an encoder's or a picture's
    Refused,
}

#[derive(Debug)]
pub struct Picture {
    pub buffer: OwnedFd,
    pub layout: Layout,
    pub settings: Settings,
    pub sync: bool,
}

impl Ask {
    /// An error: nothing a session knows, it ends.
    pub fn read(message: &[u8], fds: Vec<OwnedFd>) -> Result<Ask> {
        let m = Message::read(message)?;
        let mut fds = fds.into_iter();
        let fd = fds.next();
        if fds.next().is_some() {
            return Err(Failed::new("a message with more than one descriptor"));
        }
        let eos = m.flags & FLAG_EOS != 0;
        Ok(match (m.kind, fd) {
            (INPUT, Some(file)) => Ask::Input(file, m.size),
            (DECODE, _) => Ask::Decode { size: m.size, tag: m.tag, eos },
            (OUTPUT, None) => Ask::Drop { id: m.id },
            (OUTPUT, Some(buffer)) => {
                let format = if m.flags & FLAG_OUTPUT_P010 != 0 { Format::P010 } else { Format::Nv12 };
                Ask::Output { id: m.id, buffer, layout: m.layout(format) }
            }
            (ENCODE, None) => Ask::Encode { picture: None, tag: m.tag, eos },
            (ENCODE, Some(buffer)) => match (Format::of(m.fourcc), m.settings()) {
                (Some(format), Some(settings)) if m.width <= MAX_SIZE && m.height <= MAX_SIZE => {
                    let picture = Picture { buffer, layout: m.layout(format), settings, sync: m.flags & FLAG_SYNC != 0 };
                    Ask::Encode { picture: Some(picture), tag: m.tag, eos }
                }
                _ => Ask::Refused,
            },
            (FLUSH, _) => Ask::Flush,
            (kind, _) => return Err(Failed::new(format!("a session's message {kind} that is not known"))),
        })
    }
}

/// The picture sizes an encoder takes.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Limits {
    pub min: (u32, u32),
    pub max: (u32, u32),
}

/// What the HAL is told.
#[derive(Debug)]
pub enum Tell {
    /// STATUS: 0, a negative errno, or PROBE's mask
    Done {
        tag: u64,
        status: i32,
    },
    /// a DECODE is done; the inputs its stream has the decoder hold back at most, once that is known
    Decoded {
        delay: Option<u32>,
    },
    Limits {
        tag: u64,
        limits: Limits,
    },
    Frame {
        tag: u64,
        id: u32,
        width: u32,
        height: u32,
        ten_bit: bool,
        colour: Colour,
        hdr: Hdr,
    },
    /// SIZE bytes of the bitstream in the file that comes with it
    Packet {
        tag: u64,
        size: u32,
        key: bool,
    },
    /// the codec's headers, as a packet
    Config {
        tag: u64,
        size: u32,
    },
    /// the codec process crashed, and with it every session and the request it had taken
    Lost,
}

impl Tell {
    pub fn bytes(&self) -> [u8; SIZE] {
        let m = match *self {
            Tell::Done { tag, status } => Message { kind: DONE, tag, status, ..Message::default() },
            Tell::Decoded { delay } => {
                Message { kind: DONE, size: delay.unwrap_or(0), flags: if delay.is_some() { FLAG_DONE_DELAY } else { 0 }, ..Message::default() }
            }
            Tell::Limits { tag, limits: Limits { min, max } } => {
                Message { kind: DONE, tag, width: min.0, height: min.1, max_width: max.0, max_height: max.1, ..Message::default() }
            }
            Tell::Frame { tag, id, width, height, ten_bit, colour, hdr } => {
                let flags = if ten_bit { FLAG_FRAME_10BIT } else { 0 };
                Message { kind: FRAME, tag, id, width, height, flags, colour, hdr, ..Message::default() }
            }
            Tell::Packet { tag, size, key } => Message { kind: PACKET, tag, size, flags: if key { FLAG_PACKET_KEY } else { 0 }, ..Message::default() },
            Tell::Config { tag, size } => Message { kind: PACKET, tag, size, flags: FLAG_PACKET_CONFIG, ..Message::default() },
            Tell::Lost => Message { kind: LOST, ..Message::default() },
        };
        m.bytes()
    }
}

/// ahl_vaapi_msg
#[derive(Default)]
struct Message {
    kind: u32,
    status: i32,
    tag: u64,
    id: u32,
    size: u32,
    flags: u32,
    width: u32,
    height: u32,
    offset: [u32; 3],
    pitch: [u32; 3],
    fourcc: u32,
    /// bitrate, rate, gop, rate_num, rate_den, profile, level, qp
    encoder: [u32; 8],
    max_width: u32,
    max_height: u32,
    colour: Colour,
    hdr: Hdr,
}

impl Message {
    fn read(bytes: &[u8]) -> Result<Message> {
        fn all<const N: usize>(r: &mut Reader) -> Result<[u32; N]> {
            let mut v = [0; N];
            for n in &mut v {
                *n = r.u32()?;
            }
            Ok(v)
        }
        let r = &mut Reader::new(bytes);
        if r.left() != SIZE {
            return Err(Failed::new(format!("a message of {} bytes", r.left())));
        }
        // (what follows the colour description is only for the HAL)
        Ok(Message {
            kind: r.u32()?,
            status: r.i32()?,
            tag: r.u64()?,
            id: r.u32()?,
            size: r.u32()?,
            flags: r.u32()?,
            width: r.u32()?,
            height: r.u32()?,
            offset: all(r)?,
            pitch: all(r)?,
            fourcc: r.u32()?,
            encoder: all(r)?,
            max_width: r.u32()?,
            max_height: r.u32()?,
            colour: Colour { primaries: r.u8()?, transfer: r.u8()?, matrix: r.u8()?, range: r.u8()? },
            hdr: Hdr::default(),
        })
    }

    fn bytes(&self) -> [u8; SIZE] {
        let mut b = Vec::with_capacity(SIZE);
        b.extend(self.kind.to_le_bytes());
        b.extend(self.status.to_le_bytes());
        b.extend(self.tag.to_le_bytes());
        let numbers = [self.id, self.size, self.flags, self.width, self.height];
        let numbers = numbers.iter().chain(&self.offset).chain(&self.pitch).chain([&self.fourcc]).chain(&self.encoder);
        b.extend(numbers.chain([&self.max_width, &self.max_height]).flat_map(|n| n.to_le_bytes()));
        b.extend([self.colour.primaries, self.colour.transfer, self.colour.matrix, self.colour.range]);
        b.extend(self.hdr.xy.iter().flat_map(|n| n.to_le_bytes()));
        b.extend([self.hdr.max_luminance, self.hdr.min_luminance].iter().flat_map(|n| n.to_le_bytes()));
        b.extend([self.hdr.max_cll, self.hdr.max_fall].iter().flat_map(|n| n.to_le_bytes()));
        let mut message = [0; SIZE];
        message.copy_from_slice(&b);
        message
    }

    fn layout(&self, format: Format) -> Layout {
        Layout { format, width: self.width, height: self.height, offset: self.offset, pitch: self.pitch }
    }

    fn settings(&self) -> Option<Settings> {
        let [bitrate, rate, gop, num, den, profile, level, qp] = self.encoder;
        let (num, den) = if num == 0 || den == 0 { (30, 1) } else { (i32::try_from(num).ok()?, i32::try_from(den).ok()?) };
        let mode = match rate {
            0 => Mode::Vbr,
            1 => Mode::Cbr,
            2 => Mode::Cqp(qp),
            _ => return None,
        };
        Some(Settings { rates: Rates { bitrate, num, den }, mode, gop, profile, level, colour: self.colour })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A message of numbers at places of the structure.
    fn message(kind: u32, numbers: &[(usize, u32)]) -> Vec<u8> {
        let mut m = vec![0; SIZE];
        for (at, n) in [(0, kind)].iter().chain(numbers) {
            m[*at..at + 4].copy_from_slice(&n.to_le_bytes());
        }
        m
    }

    fn null() -> OwnedFd {
        std::fs::File::open("/dev/null").unwrap().into()
    }

    #[test]
    fn requests() {
        let read = |m: &[u8]| Request::read(m).unwrap();
        assert_eq!(read(&message(PROBE, &[(8, 7), (12, 1)])), (7 + (1 << 32), Request::Probe));
        assert_eq!(read(&message(LIMITS, &[(4, 1)])).1, Request::Limits(Kind::Hevc));
        assert_eq!(read(&message(OPEN, &[(4, 3), (24, 1)])).1, Request::Open { kind: Kind::Av1, encoder: true });
        for m in [message(OPEN, &[(4, 4)]), message(LIMITS, &[(4, u32::MAX)]), message(DECODE, &[]), message(0, &[])] {
            assert_eq!(read(&m).1, Request::Unknown);
        }
        let whole = message(PROBE, &[]);
        assert!(Request::read(&whole[1..]).is_err() && Request::read(&[&whole[..], b"x"].concat()).is_err() && Request::read(b"").is_err());
    }

    #[test]
    fn of_a_session() {
        let read = |m: Vec<u8>, fds: usize| Ask::read(&m, (0..fds).map(|_| null()).collect());
        assert!(matches!(read(message(INPUT, &[(20, 9)]), 1).unwrap(), Ask::Input(_, 9)));
        assert!(matches!(read(message(DECODE, &[(20, 9), (24, 1)]), 0).unwrap(), Ask::Decode { size: 9, tag: 0, eos: true }));
        assert!(matches!(read(message(OUTPUT, &[(16, 64)]), 0).unwrap(), Ask::Drop { id: 64 }));
        let Ask::Output { id: 3, layout, .. } = read(message(OUTPUT, &[(16, 3), (24, 1), (28, 64), (32, 48), (40, 5), (48, 6)]), 1).unwrap() else { panic!() };
        assert_eq!(layout, Layout { format: Format::P010, width: 64, height: 48, offset: [0, 5, 0], pitch: [6, 0, 0] });
        // (no file, two descriptors, a type of the control socket, another size)
        assert!(read(message(INPUT, &[]), 0).is_err() && read(message(DECODE, &[]), 2).is_err() && read(message(PROBE, &[]), 0).is_err());
        assert!(read(message(FLUSH, &[])[..SIZE - 4].to_vec(), 0).is_err());
    }

    #[test]
    fn of_an_encoder() {
        const NV12: (usize, u32) = (60, u32::from_le_bytes(*b"NV12"));
        let read = |numbers: &[(usize, u32)]| Ask::read(&message(ENCODE, numbers), vec![null()]).unwrap();
        let Ask::Encode { picture: Some(p), eos: false, .. } = read(&[NV12, (28, 640), (32, 480), (64, 9), (68, 2), (92, 30), (24, 2)]) else { panic!() };
        assert_eq!((p.settings.rates, p.settings.mode, p.sync), (Rates { bitrate: 9, num: 30, den: 1 }, Mode::Cqp(30), true));
        // a format, a mode, a size, a frame rate that is none
        for wrong in [(60, 1), (68, 3), (28, MAX_SIZE + 1), (76, u32::MAX)] {
            assert!(matches!(read(&[NV12, (28, 640), (32, 480), (76, 30), (80, 1), wrong]), Ask::Refused), "{wrong:?}");
        }
        assert!(matches!(Ask::read(&message(ENCODE, &[(24, 1)]), vec![]).unwrap(), Ask::Encode { picture: None, eos: true, .. }));
    }

    #[test]
    fn planes_within_their_buffer() {
        let l = Layout { format: Format::Nv12, width: 640, height: 480, offset: [0, 640 * 480, 0], pitch: [640; 3] };
        let size = 640 * 480 * 3 / 2;
        assert_eq!((l.beyond(size), l.beyond(size - 1), l.beyond(0)), (None, Some(1), Some(0)));
        assert_eq!(Layout { format: Format::P010, ..l }.beyond(size * 4), Some(0)); // rows longer than the pitch
        assert_eq!(Layout { width: 0, ..l }.beyond(size), Some(0));
        let huge = Layout { width: u32::MAX, height: u32::MAX, offset: [u32::MAX; 3], pitch: [u32::MAX; 3], ..l };
        assert_eq!((huge.beyond(size), huge.beyond(u64::MAX)), (Some(0), Some(1)));
        // odd sizes: half a sample more
        let odd = Layout { format: Format::Yuv420, width: 3, height: 3, offset: [0, 12, 16], pitch: [4, 2, 2] };
        assert_eq!((odd.beyond(20), odd.beyond(19)), (None, Some(2)));
    }

    #[test]
    fn answers_where_the_structure_has_them() {
        let at = |b: &[u8], at: usize| u32::from_le_bytes(b[at..at + 4].try_into().unwrap());
        let done = Tell::Done { tag: 5, status: -22 }.bytes();
        assert_eq!((at(&done, 0), at(&done, 4), at(&done, 8)), (DONE, -22i32 as u32, 5));
        let decoded = |delay| Tell::Decoded { delay }.bytes();
        assert_eq!([0, 4, 20, 24].map(|o| at(&decoded(Some(15)), o)), [DONE, 0, 15, 1]);
        assert_eq!([0, 4, 20, 24].map(|o| at(&decoded(None), o)), [DONE, 0, 0, 0]);
        let limits = Tell::Limits { tag: 1, limits: Limits { min: (2, 3), max: (4, 5) } }.bytes();
        assert_eq!([28, 32, 96, 100].map(|o| at(&limits, o)), [2, 3, 4, 5]);
        let hdr = Hdr { xy: [1; 8], max_luminance: 6, min_luminance: 7, max_cll: 8, max_fall: 9 };
        let colour = Colour { primaries: 9, transfer: 16, matrix: 9, range: 1 };
        let frame = Tell::Frame { tag: 1, id: 2, width: 3, height: 4, ten_bit: true, colour, hdr }.bytes();
        assert_eq!([16, 24, 28, 32, 104, 108, 124, 128, 132].map(|o| at(&frame, o)), [2, 1, 3, 4, 0x0109_1009, 0x0001_0001, 6, 7, 8 | (9 << 16)]);
        let config = Tell::Config { tag: 1, size: 2 }.bytes();
        assert_eq!([0, 20, 24].map(|o| at(&config, o)), [PACKET, 2, 2]);
    }

    /// The numbers are the header's.
    #[test]
    fn as_the_header() {
        let header = include_str!("../../../aosp/vendor/ahl/hal/codec2/ahl_vaapi.h");
        let words: Vec<&str> = header.split(|c: char| !(c.is_ascii_alphanumeric() || c == '_')).filter(|w| !w.is_empty()).collect();
        let number = |n: &str| {
            let n = n.trim_end_matches('u');
            n.strip_prefix("0x").map_or_else(|| n.parse().ok(), |hex| u32::from_str_radix(hex, 16).ok())
        };
        let is = |name: &str, value: u32| {
            let name = format!("AHL_VAAPI_{name}");
            assert_eq!(words.windows(2).filter(|w| w[0] == name).find_map(|w| number(w[1])), Some(value), "{name}");
        };
        for (name, value) in [("PROBE", PROBE), ("OPEN", OPEN), ("INPUT", INPUT), ("DECODE", DECODE), ("FRAME", FRAME), ("OUTPUT", OUTPUT)] {
            is(name, value);
        }
        for (name, value) in [("FLUSH", FLUSH), ("DONE", DONE), ("ENCODE", ENCODE), ("PACKET", PACKET), ("LIMITS", LIMITS), ("LOST", LOST)] {
            is(name, value);
        }
        for (name, value) in [("FLAG_EOS", FLAG_EOS), ("FLAG_FRAME_10BIT", FLAG_FRAME_10BIT), ("FLAG_OUTPUT_P010", FLAG_OUTPUT_P010)] {
            is(name, value);
        }
        for (name, value) in [("FLAG_OPEN_ENCODER", FLAG_OPEN_ENCODER), ("FLAG_SYNC", FLAG_SYNC), ("FLAG_PACKET_KEY", FLAG_PACKET_KEY)] {
            is(name, value);
        }
        is("FLAG_PACKET_CONFIG", FLAG_PACKET_CONFIG);
        is("FLAG_DONE_DELAY", FLAG_DONE_DELAY);
        is("MAX_SIZE", MAX_SIZE);
        is("MAX_DECODERS", MAX_DECODERS as u32);
        is("MAX_ENCODERS", MAX_ENCODERS as u32);
        for (name, format) in [("NV12", Format::Nv12), ("YUV420", Format::Yuv420), ("ABGR8888", Format::Rgba), ("XBGR8888", Format::Rgbx)] {
            let name = format!("AHL_VAAPI_FOURCC_{name}");
            assert_eq!(words.windows(2).find(|w| w[0] == name).and_then(|w| number(w[1])).and_then(Format::of), Some(format), "{name}");
        }
        for (name, kind) in [("AVC", Kind::Avc), ("HEVC", Kind::Hevc), ("VP9", Kind::Vp9), ("AV1", Kind::Av1)] {
            is(name, kind as u32);
        }
        assert_eq!((Kind::Av1.decoded(), Kind::Avc.decoded_10bit(), Kind::Avc.encoded()), (8, 1 << 4, 1 << 8));
        is("10BIT", 4);
        is("ENCODES", 8);
    }
}

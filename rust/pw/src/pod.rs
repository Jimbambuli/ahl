//! PipeWire's values ("pods"): u32 size, u32 type, the value, padded to 8 bytes. Those of another program are read with every bound checked;
//! what the real-time thread reads and writes (MIDI) takes no memory.
#![forbid(unsafe_code)]

const ID: u32 = 3;
const INT: u32 = 4;
const BYTES: u32 = 9;
const RECTANGLE: u32 = 10;
const FRACTION: u32 = 11;
const ARRAY: u32 = 13;
const OBJECT: u32 = 15;
const SEQUENCE: u32 = 16;
const CHOICE: u32 = 19;

const OBJECT_FORMAT: u32 = 0x4_0003;
pub const PARAM_ENUM_FORMAT: u32 = 3;
pub const PARAM_FORMAT: u32 = 4;
pub const CONTROL_MIDI: u32 = 2;

/// A value that is read.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Pod<'a> {
    Id(u32),
    Int(i32),
    Rectangle(u32, u32),
    Fraction(u32, u32),
    Object(Object<'a>),
    /// what may be chosen: the first is the default one, the others by the choice's kind
    Choice(u32, Values<'a>),
    Array(Values<'a>),
    /// its type
    Other(u32),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Object<'a> {
    pub kind: u32,
    pub id: u32,
    props: &'a [u8],
}

/// Values of one type behind each other.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Values<'a> {
    kind: u32,
    size: usize,
    bytes: &'a [u8],
}

fn word(b: &[u8], at: usize) -> Option<u32> {
    Some(u32::from_ne_bytes(b.get(at..at.checked_add(4)?)?.try_into().ok()?))
}

/// The value B begins with, its type and body; and what comes behind it.
fn split(b: &[u8]) -> Option<(u32, &[u8], &[u8])> {
    let size = usize::try_from(word(b, 0)?).ok()?;
    let body = b.get(8..size.checked_add(8)?)?;
    // (the last one's padding may lack)
    Some((word(b, 4)?, body, b.get(8 + size.checked_next_multiple_of(8)?..).unwrap_or(&[])))
}

fn value(kind: u32, body: &[u8]) -> Option<Pod<'_>> {
    Some(match kind {
        ID => Pod::Id(word(body, 0)?),
        INT => Pod::Int(word(body, 0)? as i32),
        RECTANGLE => Pod::Rectangle(word(body, 0)?, word(body, 4)?),
        FRACTION => Pod::Fraction(word(body, 0)?, word(body, 4)?),
        OBJECT => Pod::Object(Object { kind: word(body, 0)?, id: word(body, 4)?, props: body.get(8..)? }),
        CHOICE => Pod::Choice(word(body, 0)?, values(body.get(8..)?)?),
        ARRAY => Pod::Array(values(body)?),
        other => Pod::Other(other),
    })
}

fn values(b: &[u8]) -> Option<Values<'_>> {
    let size = usize::try_from(word(b, 0)?).ok()?;
    (size > 0).then_some(Values { kind: word(b, 4)?, size, bytes: b.get(8..)? })
}

pub fn read(b: &[u8]) -> Option<Pod<'_>> {
    let (kind, body, _) = split(b)?;
    value(kind, body)
}

impl<'a> Object<'a> {
    /// Its properties: key and value.
    pub fn props(self) -> impl Iterator<Item = (u32, Pod<'a>)> {
        let mut left = self.props;
        std::iter::from_fn(move || {
            let key = word(left, 0)?; // (and its flags)
            let (kind, body, next) = split(left.get(8..)?)?;
            left = next;
            Some((key, value(kind, body)?))
        })
    }

    pub fn get(self, key: u32) -> Option<Pod<'a>> {
        self.props().find(|p| p.0 == key).map(|p| p.1)
    }
}

impl<'a> Values<'a> {
    pub fn iter(self) -> impl Iterator<Item = Pod<'a>> {
        self.bytes.chunks_exact(self.size).map_while(move |b| value(self.kind, b))
    }
}

/// The MIDI messages of a sequence: each one's frame in the cycle and its bytes.
pub fn midi(b: &[u8]) -> impl Iterator<Item = (u32, &[u8])> {
    let mut left = split(b).filter(|(kind, ..)| *kind == SEQUENCE).and_then(|(_, body, _)| body.get(8..)).unwrap_or(&[]);
    std::iter::from_fn(move || loop {
        let (offset, control) = (word(left, 0)?, word(left, 4)?);
        let (kind, body, next) = split(left.get(8..)?)?;
        left = next;
        if control == CONTROL_MIDI && kind == BYTES {
            return Some((offset, body));
        }
    })
}

/// A sequence of MIDI messages written into TO.
pub struct MidiWriter<'a> {
    to: &'a mut [u8],
    at: usize,
}

impl<'a> MidiWriter<'a> {
    /// None: TO has no room for one.
    pub fn new(to: &'a mut [u8]) -> Option<MidiWriter<'a>> {
        to.get_mut(..16)?.fill(0);
        Some(MidiWriter { to, at: 16 })
    }

    /// Room for a message of LENGTH bytes at the cycle's begin; the caller fills it. None: it does not fit, nothing is written.
    pub fn message(&mut self, length: usize) -> Option<&mut [u8]> {
        let end = self.at.checked_add(16)?.checked_add(length)?.checked_next_multiple_of(8)?;
        let to = self.to.get_mut(self.at..end)?;
        to[..16].fill(0);
        to[4..8].copy_from_slice(&CONTROL_MIDI.to_ne_bytes());
        to[8..12].copy_from_slice(&u32::try_from(length).ok()?.to_ne_bytes());
        to[12..16].copy_from_slice(&BYTES.to_ne_bytes());
        to[16 + length..].fill(0);
        self.at = end;
        Some(&mut to[16..16 + length])
    }

    /// The length of the sequence.
    pub fn end(self) -> usize {
        self.to[..4].copy_from_slice(&((self.at - 8) as u32).to_ne_bytes());
        self.to[4..8].copy_from_slice(&SEQUENCE.to_ne_bytes());
        self.at
    }
}

fn put(to: &mut Vec<u8>, kind: u32, body: &[u8]) {
    to.extend((body.len() as u32).to_ne_bytes());
    to.extend(kind.to_ne_bytes());
    to.extend(body);
    to.resize(to.len().next_multiple_of(8), 0);
}

/// A sample as PipeWire names it (spa_audio_format), of the machine's byte order.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Sample {
    S16 = 0x103,
    S32 = 0x10b,
    S24 = 0x10f,
    F32 = 0x11b,
}

/// An object of plain values: KIND, ID, then each property's key, type and words.
fn object(kind: u32, id: u32, props: &[(u32, u32, &[u32])]) -> Vec<u8> {
    let bytes = |words: &[u32]| words.iter().flat_map(|w| w.to_ne_bytes()).collect::<Vec<u8>>();
    let mut body = bytes(&[kind, id]);
    for (key, kind, words) in props {
        body.extend(bytes(&[*key, 0]));
        put(&mut body, *kind, &bytes(words));
    }
    let mut pod = vec![];
    put(&mut pod, OBJECT, &body);
    pod
}

/// Interleaved PCM as a stream offers it (EnumFormat). One and two channels are the usual ones; more have no positions, they stay in their order.
pub fn audio_format(sample: Sample, rate: u32, channels: u32) -> Vec<u8> {
    let (audio, raw, sample, rate, count) = ([1], [1], [sample as u32], [rate], [channels]);
    let mut props: Vec<(u32, u32, &[u32])> = vec![(1, ID, &audio), (2, ID, &raw), (0x1_0001, ID, &sample), (0x1_0003, INT, &rate), (0x1_0004, INT, &count)];
    match channels {
        1 => props.push((0x1_0005, ARRAY, &[4, ID, 2])),    // MONO
        2 => props.push((0x1_0005, ARRAY, &[4, ID, 3, 4])), // FL, FR
        _ => {}
    }
    object(OBJECT_FORMAT, PARAM_ENUM_FORMAT, &props)
}

/// The keys of a format: its media type and subtype; of video, its size, frame rate and, of raw frames, format and range.
pub const MEDIA_TYPE: u32 = 1;
pub const MEDIA_SUBTYPE: u32 = 2;
pub const VIDEO_FORMAT: u32 = 0x2_0001;
pub const VIDEO_SIZE: u32 = 0x2_0003;
pub const VIDEO_FRAMERATE: u32 = 0x2_0004;
pub const VIDEO_RANGE: u32 = 0x2_000c;
/// Values of MEDIA_TYPE and MEDIA_SUBTYPE.
pub const TYPE_VIDEO: u32 = 2;
pub const SUBTYPE_RAW: u32 = 1;
pub const SUBTYPE_MJPG: u32 = 0x2_0002;

/// Video as a stream asks for it (EnumFormat): raw frames of FORMAT (spa_video_format), or Motion-JPEG.
pub fn video_format(format: Option<u32>, size: (u32, u32), rate: Option<(u32, u32)>) -> Vec<u8> {
    let subtype = [if format.is_some() { SUBTYPE_RAW } else { SUBTYPE_MJPG }];
    let (size, raw, rate) = ([size.0, size.1], format.map(|f| [f]), rate.map(|r| [r.0, r.1]));
    let mut props: Vec<(u32, u32, &[u32])> = vec![(MEDIA_TYPE, ID, &[TYPE_VIDEO]), (MEDIA_SUBTYPE, ID, &subtype), (VIDEO_SIZE, RECTANGLE, &size)];
    props.extend(raw.as_ref().map(|f| (VIDEO_FORMAT, ID, &f[..])));
    props.extend(rate.as_ref().map(|r| (VIDEO_FRAMERATE, FRACTION, &r[..])));
    object(OBJECT_FORMAT, PARAM_ENUM_FORMAT, &props)
}

/// Buffers in memory the program can read, the answer to a format (Stream::update_params).
pub fn readable_buffers() -> Vec<u8> {
    const OBJECT_BUFFERS: u32 = 0x4_0004;
    const PARAM_BUFFERS: u32 = 5;
    const DATA_TYPE: u32 = 6;
    const FLAGS: u32 = 4;
    const MEMORY: u32 = (1 << 1) | (1 << 2); // MemPtr, MemFd
    object(OBJECT_BUFFERS, PARAM_BUFFERS, &[(DATA_TYPE, CHOICE, &[FLAGS, 0, 4, INT, MEMORY])])
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hex(b: &[u8]) -> String {
        b.iter().map(|b| format!("{b:02x}")).collect()
    }

    // (the bytes are those of PipeWire's own builder, spa_format_audio_raw_build and spa_pod_builder_*, of 1.4.2)
    const MONO: &str = "a00000000f00000003000400030000000100000000000000040000000300000001000000000000000200000000000000040000000300000001000000000000000100010000000000040000000300000003010000000000000300010000000000040000000400000080bb00000000000004000100000000000400000004000000010000000000000005000100000000000c0000000d00000004000000030000000200000000000000";
    const STEREO: &str = "a00000000f00000003000400030000000100000000000000040000000300000001000000000000000200000000000000040000000300000001000000000000000100010000000000040000000300000003010000000000000300010000000000040000000400000080bb0000000000000400010000000000040000000400000002000000000000000500010000000000100000000d00000004000000030000000300000004000000";
    const THREE: &str = "800000000f00000003000400030000000100000000000000040000000300000001000000000000000200000000000000040000000300000001000000000000000100010000000000040000000300000003010000000000000300010000000000040000000400000080bb000000000000040001000000000004000000040000000300000000000000";

    const RAW_VIDEO: &str = "800000000f00000003000400030000000100000000000000040000000300000002000000000000000200000000000000040000000300000001000000000000000300020000000000080000000a00000080020000e00100000100020000000000040000000300000004000000000000000400020000000000080000000b0000001e00000001000000";
    const MJPG_VIDEO: &str = "500000000f00000003000400030000000100000000000000040000000300000002000000000000000200000000000000040000000300000002000200000000000300020000000000080000000a00000080020000e0010000";
    const BUFFERS: &str = "300000000f000000040004000500000006000000000000001400000013000000040000000000000004000000040000000600000000000000";

    #[test]
    fn formats_as_pipewires() {
        for (channels, expected) in [(1, MONO), (2, STEREO), (3, THREE)] {
            assert_eq!(hex(&audio_format(Sample::S16, 48000, channels)), expected);
        }
    }

    #[test]
    fn a_format_read() {
        let b = audio_format(Sample::S24, 44100, 2);
        let Some(Pod::Object(o)) = read(&b) else { panic!() };
        assert_eq!((o.kind, o.id), (OBJECT_FORMAT, PARAM_ENUM_FORMAT));
        assert_eq!((o.get(0x1_0001), o.get(0x1_0003)), (Some(Pod::Id(0x10f)), Some(Pod::Int(44100))));
        let Some(Pod::Array(positions)) = o.get(0x1_0005) else { panic!() };
        assert_eq!(positions.iter().collect::<Vec<_>>(), [Pod::Id(3), Pod::Id(4)]);
        // cut anywhere it is read as less, or as nothing
        for n in 0..b.len() {
            if let Some(Pod::Object(o)) = read(&b[..n]) {
                assert!(o.props().count() <= 6);
            }
        }
    }

    #[test]
    fn a_choice() {
        let mut body: Vec<u8> = [1u32, 0, 8, FRACTION, 30, 1, 5, 1, 60, 1].iter().flat_map(|w| w.to_ne_bytes()).collect();
        let mut b = vec![];
        put(&mut b, CHOICE, &body);
        let Some(Pod::Choice(1, v)) = read(&b) else { panic!() };
        assert_eq!(v.iter().collect::<Vec<_>>(), [Pod::Fraction(30, 1), Pod::Fraction(5, 1), Pod::Fraction(60, 1)]);
        body[8..12].fill(0); // values of no size
        b.clear();
        put(&mut b, CHOICE, &body);
        assert_eq!(read(&b), None);
    }

    #[test]
    fn midi_there_and_back() {
        let mut b = [0xff; 200];
        let mut w = MidiWriter::new(&mut b).unwrap();
        w.message(3).unwrap().copy_from_slice(&[0x90, 60, 64]);
        w.message(2).unwrap().copy_from_slice(&[0x90, 60]);
        assert!(w.message(200).is_none());
        let n = w.end();
        let expected = "38000000100000000000000000000000" // (its second word is the unit, 0)
            .to_owned()
            + "00000000020000000300000009000000903c400000000000"
            + "00000000020000000200000009000000903c000000000000";
        assert_eq!(hex(&b[..n]), expected);
        assert_eq!(midi(&b[..n]).collect::<Vec<_>>(), [(0, &[0x90, 60, 64][..]), (0, &[0x90, 60])]);
        assert_eq!(midi(&b[..n - 20]).count(), 0);
        for wrong in [&b[..7], &[0xff; 64], &[]] {
            assert_eq!(midi(wrong).count(), 0);
        }
        assert_eq!(MidiWriter::new(&mut b).unwrap().end(), 16); // an empty one
        assert!(MidiWriter::new(&mut [0; 8]).is_none());
    }

    // (as above: spa_pod_builder_add_object with the camera helper's values, of 1.4.2)
    #[test]
    fn video_as_pipewires() {
        assert_eq!(hex(&video_format(Some(4), (640, 480), Some((30, 1)))), RAW_VIDEO);
        assert_eq!(hex(&video_format(None, (640, 480), None)), MJPG_VIDEO);
        assert_eq!(hex(&readable_buffers()), BUFFERS);
    }
}

//! The messages between the HAL and this helper: ahl_nfc.h (aosp/vendor/ahl/hal/nfc).

/// The longest message.
pub const MAX: usize = HEADER + MAX_DATA;
/// The most data of one: a frame, an answer.
pub const MAX_DATA: usize = 1024;
const HEADER: usize = 12;

const POLL: u32 = 1;
const EXCHANGE: u32 = 2;
const TAG: u32 = 16;
const GONE: u32 = 17;
const REPLY: u32 = 18;

/// What the HAL wants.
#[derive(PartialEq, Eq, Debug)]
pub enum Request<'a> {
    /// a tag in the field is wanted, or none any more
    Poll(bool),
    /// a frame for the tag; answered by one reply of this number
    Exchange { seq: u32, frame: &'a [u8] },
}

impl<'a> TryFrom<&'a [u8]> for Request<'a> {
    type Error = &'static str;

    fn try_from(message: &'a [u8]) -> Result<Self, Self::Error> {
        let (header, data) = message.split_first_chunk::<HEADER>().ok_or("a message without its header")?;
        let word = |i: usize| u32::from_ne_bytes([header[i], header[i + 1], header[i + 2], header[i + 3]]);
        match word(0) {
            POLL => Ok(Request::Poll(word(8) != 0)),
            EXCHANGE => Ok(Request::Exchange { seq: word(4), frame: data }),
            _ => Err("a message of no known type"),
        }
    }
}

/// How a tag answered.
#[derive(PartialEq, Eq, Debug, Clone)]
pub enum Reply {
    Data(Vec<u8>),
    /// a type 2 tag's 4 bits
    Ack(u8),
    /// not at all: it is gone, does not know the command, or the reader cannot send it
    Timeout,
    /// it was a command no tag answers
    Silent,
}

impl Reply {
    pub fn message(&self, seq: u32) -> Vec<u8> {
        match self {
            Reply::Data(d) if d.len() <= MAX_DATA => message(REPLY, seq, 0, d),
            Reply::Ack(bits) => message(REPLY, seq, 1, &[*bits]),
            Reply::Data(_) | Reply::Timeout => message(REPLY, seq, 2, &[]),
            Reply::Silent => message(REPLY, seq, 3, &[]),
        }
    }
}

#[derive(PartialEq, Eq, Debug, Clone, Copy)]
pub enum Kind {
    /// ISO 14443-4 on type A and B
    IsoDepA = 1,
    IsoDepB = 2,
    /// NFC Forum type 2: NTAG, MIFARE Ultralight
    Type2 = 3,
    MifareClassic = 4,
    /// ISO 15693
    Type5 = 5,
}

/// What Android learns of a tag (struct ahl_nfc_tag).
#[derive(PartialEq, Eq, Debug, Clone)]
pub struct Tag {
    pub kind: Kind,
    /// at most 10 bytes; ISO 15693: the least significant first, as in its frames
    pub uid: Vec<u8>,
    /// type A
    pub sens_res: [u8; 2],
    pub sel_res: u8,
    /// type B: SENSB_RES without its first byte, the first byte of the answer to ATTRIB
    pub sensb: [u8; 11],
    pub attrib: u8,
    /// ISO-DEP on type A: at most 15 bytes
    pub historical: Vec<u8>,
}

impl Tag {
    pub fn message(&self) -> Vec<u8> {
        let mut d = vec![self.kind as u8, self.uid.len() as u8];
        d.extend(padded::<10>(&self.uid));
        d.extend(self.sens_res);
        d.push(self.sel_res);
        d.extend(self.sensb);
        d.push(self.attrib);
        d.push(self.historical.len() as u8);
        d.extend(padded::<15>(&self.historical));
        message(TAG, 0, 0, &d)
    }
}

/// The tag left the field.
pub fn gone() -> Vec<u8> {
    message(GONE, 0, 0, &[])
}

fn padded<const N: usize>(from: &[u8]) -> [u8; N] {
    std::array::from_fn(|i| from.get(i).copied().unwrap_or(0))
}

fn message(kind: u32, seq: u32, value: u32, data: &[u8]) -> Vec<u8> {
    let mut m = Vec::with_capacity(HEADER + data.len());
    [kind, seq, value].iter().for_each(|w| m.extend(w.to_ne_bytes()));
    m.extend(data);
    m
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn requests() {
        let m = |kind: u32, seq: u32, value: u32, data: &[u8]| message(kind, seq, value, data);
        assert_eq!(Request::try_from(&m(1, 0, 1, &[])[..]), Ok(Request::Poll(true)));
        assert_eq!(Request::try_from(&m(1, 0, 0, &[])[..]), Ok(Request::Poll(false)));
        assert_eq!(Request::try_from(&m(2, 7, 0, &[0x30, 4])[..]), Ok(Request::Exchange { seq: 7, frame: &[0x30, 4] }));
        assert_eq!(Request::try_from(&m(2, 8, 0, &[])[..]), Ok(Request::Exchange { seq: 8, frame: &[] }));
        assert!(Request::try_from(&m(3, 0, 0, &[])[..]).is_err());
        assert!(Request::try_from(&m(16, 0, 0, &[])[..]).is_err()); // the helper's own
        for n in 0..HEADER {
            assert!(Request::try_from(&m(1, 0, 1, &[])[..n]).is_err());
        }
    }

    #[test]
    fn what_the_hal_reads() {
        assert_eq!(Reply::Data(vec![1, 2]).message(5), message(18, 5, 0, &[1, 2]));
        assert_eq!(Reply::Ack(0x0A).message(5), message(18, 5, 1, &[0x0A]));
        assert_eq!(Reply::Data(vec![0; MAX_DATA + 1]).message(5), message(18, 5, 2, &[]));
        let t = Tag { kind: Kind::Type5, uid: vec![9; 8], sens_res: [1, 2], sel_res: 3, sensb: [4; 11], attrib: 5, historical: vec![6; 2] };
        let m = t.message();
        // struct ahl_nfc_tag: 43 bytes without a gap
        assert_eq!(m.len(), HEADER + 43);
        assert_eq!(m[HEADER..][..12], [5, 8, 9, 9, 9, 9, 9, 9, 9, 9, 0, 0]);
        assert_eq!(m[HEADER + 12..], [&[1, 2, 3][..], &[4; 11], &[5, 2, 6, 6], &[0; 13]].concat());
    }
}

//! What the decoder's bitstreams are looked at for before FFmpeg has them, each for a named deviation that goes away when FFmpeg does it itself.
//! The bytes are an app's or a web page's.

/// FFmpeg's HEVC decoder keeps an alternative transfer SEI message (HLG's) for all later sequences. This one, prefix SEI message 147,
/// alternative_transfer_characteristics, names none (2: unspecified) and goes before each SPS; the stream's own follows it.
pub const NO_TRANSFER: [u8; 10] = [0, 0, 0, 1, 39 << 1, 1, 147, 1, 2, 0x80];

/// What H.264's first SPS (Annex B) says of its pictures: whether they may be coded as fields. None without an SPS, or of a broken one.
pub fn fields(stream: &[u8]) -> Option<bool> {
    const SPS: u8 = 7;
    let sps = stream.windows(4).position(|w| w[..3] == [0, 0, 1] && w[3] & 31 == SPS)? + 4;
    let mut b = Bits { bytes: &stream[sps..], at: 0 };
    let profile = b.bits(8)?;
    b.bits(16)?; // constraints, level
    b.number()?;
    if matches!(profile, 100 | 110 | 122 | 244 | 44 | 83 | 86 | 118 | 128 | 138 | 139 | 134 | 135) {
        const PLANES: u32 = 3; // 4:4:4
        let chroma = b.number()?;
        if chroma == PLANES {
            b.bits(1)?;
        }
        b.number()?;
        b.number()?;
        b.bits(1)?;
        if b.bits(1)? == 1 {
            for list in 0..if chroma == PLANES { 12 } else { 8 } {
                if b.bits(1)? == 1 {
                    b.scaling_list(if list < 6 { 16 } else { 64 })?;
                }
            }
        }
    }
    b.number()?;
    match b.number()? {
        0 => {
            b.number()?;
        }
        1 => {
            b.bits(1)?;
            b.number()?;
            b.number()?;
            for _ in 0..b.number()?.min(255) {
                b.number()?;
            }
        }
        _ => {}
    }
    b.number()?; // reference pictures
    b.bits(1)?;
    b.number()?;
    b.number()?;
    Some(b.bits(1)? == 0) // frame_mbs_only_flag
}

/// The bits of a NAL unit, without its emulation prevention bytes.
struct Bits<'a> {
    bytes: &'a [u8],
    /// the next bit
    at: usize,
}

impl Bits<'_> {
    fn bit(&mut self) -> Option<u32> {
        let i = self.at / 8;
        if self.at % 8 == 0 && i >= 2 && self.bytes[i - 2..].starts_with(&[0, 0, 3]) {
            self.bytes = &self.bytes[i + 1..];
            self.at = 0;
        }
        let bit = self.bytes.get(self.at / 8)? >> (7 - self.at % 8) & 1;
        self.at += 1;
        Some(bit.into())
    }

    fn bits(&mut self, n: u32) -> Option<u32> {
        (0..n).try_fold(0, |v, _| Some(v << 1 | self.bit()?))
    }

    /// ue(v)
    fn number(&mut self) -> Option<u32> {
        let mut zeros = 0;
        while self.bit()? == 0 {
            zeros += 1;
        }
        (zeros < 32).then_some(())?;
        Some((1u32 << zeros) - 1 + self.bits(zeros)?)
    }

    fn scaling_list(&mut self, size: u32) -> Option<()> {
        let mut last = 8u32;
        for _ in 0..size {
            // se(v): 1, -1, 2, -2, ...
            let n = self.number()?;
            let delta = if n % 2 == 1 { n / 2 + 1 } else { (n / 2).wrapping_neg() };
            last = last.wrapping_add(delta) % 256;
            if last == 0 {
                break; // the rest is the last one
            }
        }
        Some(())
    }
}

/// Whether an SPS is among HEVC's NAL units before the first slice (Annex B).
pub fn has_sps(stream: &[u8]) -> bool {
    const SPS: u8 = 33;
    const LAST_SLICE: u8 = 31;
    let mut left = stream;
    while let Some(start) = left.windows(3).position(|w| w == [0, 0, 1]) {
        let Some((head, after)) = left[start + 3..].split_first() else { return false };
        match (head >> 1) & 63 {
            SPS => return true,
            ..=LAST_SLICE => return false,
            _ => left = after,
        }
    }
    false
}

/// FFmpeg's AV1 decoder keeps its surfaces when a sequence of another size or bit depth begins (av1dec.c, get_pixel_format: the format is
/// VA-API already): larger pictures failed, 10-bit ones went into 8-bit surfaces and ended this process; and it keeps the HDR metadata of the
/// sequence before. So a new sequence header flushes it and takes the format from it first.
#[derive(Default)]
pub struct Sequence(Vec<u8>);

impl Sequence {
    /// Whether the temporal unit has a sequence header (OBU) other than the last one.
    pub fn changes(&mut self, unit: &[u8]) -> bool {
        const HEADER: u8 = 1;
        let mut left = unit;
        while let Some((kind, body, rest)) = obu(left) {
            if kind == HEADER {
                let new = body != self.0;
                if new {
                    self.0 = body.to_vec();
                }
                return new;
            }
            left = rest;
        }
        false
    }
}

/// The first OBU: its type, its content, what follows it.
fn obu(unit: &[u8]) -> Option<(u8, &[u8], &[u8])> {
    let (head, rest) = unit.split_first()?;
    let (extended, sized) = (head & 4 != 0, head & 2 != 0);
    let mut rest = rest.get(usize::from(extended)..)?;
    let mut size = rest.len();
    if sized {
        // leb128, at most 8 bytes
        let n = rest.iter().take(8).position(|b| b & 128 == 0)? + 1;
        let (bytes, body) = rest.split_at(n);
        let told = bytes.iter().rev().fold(0u64, |n, b| (n << 7) | u64::from(b & 127));
        rest = body;
        size = usize::try_from(told).unwrap_or(usize::MAX).min(rest.len());
    }
    let (body, rest) = rest.split_at(size);
    Some(((head >> 3) & 15, body, rest))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sps_before_the_first_slice() {
        let nal = |types: &[u8]| types.iter().flat_map(|t| [0, 0, 1, t << 1, 1, 9]).collect::<Vec<u8>>();
        assert!(has_sps(&nal(&[33])) && has_sps(&nal(&[35, 32, 33, 1])));
        assert!(!has_sps(&nal(&[1, 33])) && !has_sps(&nal(&[32, 34, 19])));
        assert!(!has_sps(&[0, 0, 1]) && !has_sps(b"") && !has_sps(&[0, 0]));
        assert!(has_sps(&[&[0][..], &nal(&[33])].concat()) && !has_sps(&NO_TRANSFER));
    }

    #[test]
    fn pictures_as_fields() {
        // x264's: baseline, high, high with interlaced=1, 4:4:4
        let base: &[u8] = &[0x67, 0x42, 0xc0, 0x0d, 0xd9, 1, 0x41, 0xfb, 1, 0x10, 0, 0, 3, 0, 0x10, 0, 0, 3, 3, 0x20, 0xf1, 0x42, 0xa4, 0x80];
        let high: &[u8] = &[0x67, 0x64, 0, 0x0d, 0xac, 0xd9, 0x41, 0x41, 0xfb, 1, 0x10, 0, 0, 3, 0, 0x10, 0, 0, 3, 3, 0x20, 0xf1, 0x42, 0x99, 0x60];
        let both: &[u8] = &[0x67, 0x64, 0, 0x15, 0xac, 0xd9, 0x41, 0x41, 0x0f, 0xcb, 0x80, 0x88, 0, 0, 3, 0, 8, 0, 0, 3, 1, 0x90, 0xf8, 0xa1, 0x4c, 0xb0];
        let full: &[u8] = &[0x67, 0xf4, 0, 0x0d, 0x91, 0x96, 0x81, 0x41, 0xfb, 1, 0x10, 0, 0, 3, 0, 0x10, 0, 0, 3, 3, 0x20, 0xf1, 0x42, 0xaa];
        let of = |sps: &[u8]| fields(&[&[0, 0, 0, 1, 9, 0x10, 0, 0, 1][..], sps].concat());
        assert_eq!([base, high, both, full].map(of), [Some(false), Some(false), Some(true), Some(false)]);
        assert_eq!((fields(b""), fields(&[0, 0, 1, 0x65, 9, 9]), of(&high[..6])), (None, None, None));
        // 4:2:0 with scaling lists: 16 times delta 0, one that ends at once (8 - 8), none; then an emulation prevention byte within the numbers
        let lists = ["1", &"1".repeat(16), "1", "000010001", "000000"].concat();
        let (wide, more) = ("0".repeat(24), "0".repeat(23));
        let bits = |only: &str| ["1", "010", "1", "1", "0", "1", &lists, "1", "1", "1", "1", "0", &wide, "1", &more, "1", "1", only, "1"].concat();
        let made = |only| {
            let bits = bits(only);
            let mut sps = vec![0x67, 100, 0, 30];
            for byte in bits.as_bytes().chunks(8) {
                let byte = byte.iter().enumerate().fold(0, |b, (i, bit)| b | (bit - b'0') << (7 - i));
                if sps.ends_with(&[0, 0]) && byte <= 3 {
                    sps.push(3);
                }
                sps.push(byte);
            }
            sps
        };
        assert!(made("1").windows(3).any(|w| w == [0, 0, 3]));
        assert_eq!((of(&made("1")), of(&made("0"))), (Some(false), Some(true)));
    }

    #[test]
    fn sequences() {
        let mut s = Sequence::default();
        let unit = |header: &[u8]| [&[(2 << 3) | 2, 0, (1 << 3) | 2, header.len() as u8][..], header, &[(6 << 3) | 2, 1, 7]].concat();
        assert!(s.changes(&unit(b"one")) && !s.changes(&unit(b"one")) && s.changes(&unit(b"two")));
        // without a header, one of the rest of the unit, one with an extension
        assert!(!s.changes(&[(6 << 3) | 2, 1, 7]) && s.changes(&[&[1 << 3][..], b"one"].concat()));
        assert!(!s.changes(&[&[(1 << 3) | 6, 0, 3][..], b"one"].concat()));
        // cut within its size, a size beyond the unit, one that does not end
        assert!(
            !s.changes(&[(1 << 3) | 2])
                && !s.changes(&[(1 << 3) | 2, 200, 1, b'o', b'n', b'e'])
                && !s.changes(&[(1 << 3) | 2, 255, 255, 255, 255, 255, 255, 255, 255, 1])
        );
    }

    #[test]
    fn any_bytes() {
        let mut n = 1u32;
        let mut random = || {
            n = n.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            (n >> 24) as u8
        };
        let mut s = Sequence::default();
        for length in 0..2000 {
            let bytes: Vec<u8> = (0..length % 97).map(|_| random() & if length % 2 == 0 { 255 } else { 3 }).collect();
            has_sps(&bytes);
            fields(&bytes);
            fields(&[&[0, 0, 1, 7, 100][..], &bytes].concat());
            s.changes(&bytes);
        }
    }
}

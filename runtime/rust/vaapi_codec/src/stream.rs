//! What the decoder's bitstreams are looked at for before FFmpeg has them, each for a named deviation that goes away when FFmpeg does it itself.
//! The bytes are an app's or a web page's.

/// FFmpeg's HEVC decoder keeps an alternative transfer SEI message (HLG's) for all later sequences. This one, prefix SEI message 147,
/// alternative_transfer_characteristics, names none (2: unspecified) and goes before each SPS; the stream's own follows it.
pub const NO_TRANSFER: [u8; 10] = [0, 0, 0, 1, 39 << 1, 1, 147, 1, 2, 0x80];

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
            s.changes(&bytes);
        }
    }
}

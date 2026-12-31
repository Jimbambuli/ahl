// Description: a new AV1 sequence gets surfaces of its own
//  FFmpeg's AV1 decoder keeps its surfaces when a sequence of another size or
//  bit depth begins (av1dec.c, get_pixel_format: the format is VA-API already):
//  larger pictures failed, 10-bit ones went into 8-bit surfaces and ended this
//  process. It also keeps the HDR metadata of the sequence before. So a new
//  sequence header flushes it and takes the format from it first.
// Author: Jimbambuli <30672094+Jimbambuli@users.noreply.github.com>
// Bug: none known
// Applied-Upstream: size and bit depth: FFmpeg master (commit:d48459f0f7c0), in no release up to 9.1; HDR metadata: not fixed
// Affects: FFmpeg up to 9.1, libavcodec
// Test: tests/smoke/parts/mediaswitch.part

/// The last sequence header.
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
            s.changes(&bytes);
        }
    }
}

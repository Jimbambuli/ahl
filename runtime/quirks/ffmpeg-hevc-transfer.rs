// Description: a HEVC stream's alternative transfer (HLG) ends with its sequence
//  FFmpeg's HEVC decoder keeps an alternative transfer SEI message for all
//  later sequences: after an HLG video SDR ones came out as HLG. A message that
//  names none goes before each SPS; the stream's own follows it.
// Author: Jimbambuli <30672094+Jimbambuli@users.noreply.github.com>
// Bug: none known
// Applied-Upstream: FFmpeg master (December 2026), in no release up to 9.1
// Affects: FFmpeg up to 9.1, libavcodec
// Test: tests/smoke/parts/mediaswitch.part

/// Prefix SEI message 147, alternative_transfer_characteristics, that names none (2: unspecified).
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
    fn any_bytes() {
        let mut n = 1u32;
        let mut random = || {
            n = n.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            (n >> 24) as u8
        };
        for length in 0..2000 {
            let bytes: Vec<u8> = (0..length % 97).map(|_| random() & if length % 2 == 0 { 255 } else { 3 }).collect();
            has_sps(&bytes);
        }
    }
}

//! What H.264's bitstreams are looked at for before FFmpeg has them.
//! The bytes are an app's or a web page's.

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

#[cfg(test)]
mod tests {
    use super::*;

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
    fn any_bytes() {
        let mut n = 1u32;
        let mut random = || {
            n = n.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            (n >> 24) as u8
        };
        for length in 0..2000 {
            let bytes: Vec<u8> = (0..length % 97).map(|_| random() & if length % 2 == 0 { 255 } else { 3 }).collect();
            fields(&bytes);
            fields(&[&[0, 0, 1, 7, 100][..], &bytes].concat());
        }
    }
}

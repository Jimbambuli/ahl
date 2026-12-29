//! An icon that comes out of the world: the desktop's programs read it, so it is a PNG of the one form the broker writes, or it is none.

/// A side of an app's icon.
const SIZE: u32 = 256;
/// The picture's own parts; whatever else a file has (texts, profiles, unknown ones) is left out.
const PARTS: [&[u8; 4]; 6] = [b"IHDR", b"sRGB", b"sBIT", b"PLTE", b"tRNS", b"IDAT"];
const SIGNATURE: &[u8] = b"\x89PNG\r\n\x1a\n";

/// The icon with nothing but its picture; none: it is not whole, or of another size.
pub fn icon(file: &[u8]) -> Option<Vec<u8>> {
    let mut rest = file.strip_prefix(SIGNATURE)?;
    let mut out = SIGNATURE.to_vec();
    let mut first = true;
    loop {
        let (length, after) = rest.split_first_chunk::<4>()?;
        let length = u32::from_be_bytes(*length) as usize;
        let (typed, after) = after.split_at_checked(length.checked_add(4)?)?;
        let (crc, after) = after.split_first_chunk::<4>()?;
        if !crc_on(!0, typed) != u32::from_be_bytes(*crc) {
            return None;
        }
        let (kind, content) = typed.split_at(4);
        if first != (kind == b"IHDR") || first && (length != 13 || content[..4] != SIZE.to_be_bytes() || content[4..8] != SIZE.to_be_bytes()) {
            return None;
        }
        first = false;
        let end = kind == b"IEND";
        if end || PARTS.iter().any(|p| kind == *p) {
            out.extend(&rest[..length + 12]);
        }
        if end {
            return (length == 0).then_some(out);
        }
        rest = after;
    }
}

/// CRC-32, of PNG and ZIP: goes on with CRC over DATA (begun with !0, its result inverted).
pub fn crc_on(crc: u32, data: &[u8]) -> u32 {
    data.iter().fold(crc, |c, b| (c >> 8) ^ CRC[usize::from(c as u8 ^ b)])
}

const CRC: [u32; 256] = {
    let mut table = [0; 256];
    let mut i = 0;
    while i < 256 {
        let (mut c, mut bit) = (i as u32, 0);
        while bit < 8 {
            c = if c & 1 == 1 { (c >> 1) ^ 0xedb8_8320 } else { c >> 1 };
            bit += 1;
        }
        table[i] = c;
        i += 1;
    }
    table
};

#[cfg(test)]
pub mod tests {
    use super::*;

    fn part(kind: &[u8], content: &[u8]) -> Vec<u8> {
        let typed = [kind, content].concat();
        [&(content.len() as u32).to_be_bytes()[..], &typed, &(!crc_on(!0, &typed)).to_be_bytes()].concat()
    }
    pub fn picture(side: u32, more: &[u8]) -> Vec<u8> {
        let head = [&side.to_be_bytes()[..], &side.to_be_bytes(), &[8, 6, 0, 0, 0]].concat();
        [SIGNATURE, &part(b"IHDR", &head), more, &part(b"IDAT", b"data"), &part(b"IEND", b"")].concat()
    }

    #[test]
    fn the_picture_alone() {
        let plain = picture(256, b"");
        assert_eq!(icon(&plain).as_ref(), Some(&plain));
        assert_eq!(icon(&picture(256, &[part(b"tEXt", b"x"), part(b"iCCP", b"y")].concat())), Some(plain.clone()));
        assert_eq!(icon(&[&plain[..], b"behind it"].concat()), Some(plain.clone()));
        assert!(icon(&picture(255, b"")).is_none() && icon(b"<svg/>").is_none() && icon(&plain[8..]).is_none());
        for i in 0..plain.len() {
            assert!(icon(&plain[..i]).is_none());
            let mut other = plain.clone();
            other[i] ^= 1;
            assert_ne!(icon(&other), Some(plain.clone()));
        }
    }
}

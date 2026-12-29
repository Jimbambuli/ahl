//! The raw frames of a camera: where their rows are in the buffers PipeWire gives, and their JPEG. A camera is any program that has a node of its
//! role: what it says of its buffers is measured against them for each frame.

use crate::turbo::{Chroma, Compressor, Pixels};

/// The raw formats that are read, the one a stream asks for first in front.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Format {
    Yuy2,
    Uyvy,
    I420,
    Nv12,
    Rgb,
    Bgr,
    Rgbx,
    Bgrx,
    Rgba,
    Bgra,
}

impl Format {
    pub const ALL: [Format; 10] =
        [Format::Yuy2, Format::Uyvy, Format::I420, Format::Nv12, Format::Rgb, Format::Bgr, Format::Rgbx, Format::Bgrx, Format::Rgba, Format::Bgra];

    /// PipeWire's number (spa_video_format).
    pub fn id(self) -> u32 {
        match self {
            Format::I420 => 2,
            Format::Yuy2 => 4,
            Format::Uyvy => 5,
            Format::Rgbx => 7,
            Format::Bgrx => 8,
            Format::Rgba => 11,
            Format::Bgra => 12,
            Format::Rgb => 15,
            Format::Bgr => 16,
            Format::Nv12 => 23,
        }
    }

    pub fn of(id: u32) -> Option<Format> {
        Format::ALL.into_iter().find(|f| f.id() == id)
    }

    /// Of each plane: the bytes of a row of WIDTH, how many rows of the picture one of it is for.
    fn planes(self, width: usize) -> Vec<(usize, usize)> {
        let pairs = width.div_ceil(2);
        match self {
            Format::Yuy2 | Format::Uyvy => vec![(pairs * 4, 1)],
            Format::I420 => vec![(width, 1), (pairs, 2), (pairs, 2)],
            Format::Nv12 => vec![(width, 1), (pairs * 2, 2)],
            Format::Rgb | Format::Bgr => vec![(width * 3, 1)],
            Format::Rgbx | Format::Bgrx | Format::Rgba | Format::Bgra => vec![(width * 4, 1)],
        }
    }
}

/// The format a stream agreed on.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Raw {
    pub format: Format,
    pub width: u16,
    pub height: u16,
    /// YUV of 0 to 255; else, and where a camera does not say, luma of 16 to 235, chroma of 16 to 240
    pub full: bool,
}

/// One block of a buffer: its bytes and what it says of its rows.
#[derive(Clone, Copy)]
pub struct Block<'a> {
    pub bytes: &'a [u8],
    pub stride: i32,
}

#[derive(Clone, Copy)]
struct Plane<'a> {
    bytes: &'a [u8],
    stride: usize,
    /// what a row has
    row: usize,
    rows_each: usize,
}

impl Plane<'_> {
    fn row(&self, y: usize) -> &[u8] {
        &self.bytes[y / self.rows_each * self.stride..][..self.row]
    }
}

struct Picture<'a> {
    raw: Raw,
    planes: Vec<Plane<'a>>,
}

impl<'a> Picture<'a> {
    /// The planes are a block each, or behind each other in the first. None: a row does not fit its stride, or the picture its bytes.
    fn new(raw: Raw, blocks: &[Block<'a>]) -> Option<Picture<'a>> {
        let (width, height) = (usize::from(raw.width), usize::from(raw.height));
        let shapes = raw.format.planes(width);
        let own = blocks.len() >= shapes.len();
        let first = blocks.first()?;
        let mut left = first.bytes;
        let mut planes = vec![];
        for (i, (row, rows_each)) in shapes.into_iter().enumerate() {
            let rows = height.div_ceil(rows_each);
            let block = if own { &blocks[i] } else { first };
            let mut stride = usize::try_from(block.stride).ok()?;
            if !own && i > 0 && raw.format == Format::I420 {
                stride /= 2;
            }
            // (of the last row only what it has)
            let needed = stride.checked_mul(rows.checked_sub(1)?)?.checked_add(row)?;
            if stride < row || row == 0 {
                return None;
            }
            let bytes = if own { block.bytes } else { left };
            planes.push(Plane { bytes: bytes.get(..needed)?, stride, row, rows_each });
            left = left.get(stride * rows..).unwrap_or(&[]);
        }
        Some(Picture { raw, planes })
    }
}

/// Luma of 16 to 235 and chroma of 16 to 240 as JPEG has them, 0 to 255.
fn luma(v: u8) -> u8 {
    ((u32::from(v.clamp(16, 235)) - 16) * 255 / 219) as u8
}

fn chroma(v: u8) -> u8 {
    ((u32::from(v.clamp(16, 240)) - 16) * 255 / 224) as u8
}

/// Rows of W bytes, tight: what the compressor is given of a YUV frame.
struct Tight {
    luma: Vec<u8>,
    chroma: [Vec<u8>; 2],
}

/// The frames of one stream as JPEG.
pub struct Encoder {
    compressor: Compressor,
    tight: Tight,
}

impl Encoder {
    pub fn new() -> Result<Encoder, String> {
        Ok(Encoder { compressor: Compressor::new()?, tight: Tight { luma: vec![], chroma: [vec![], vec![]] } })
    }

    /// The JPEG of the frame in BLOCKS.
    pub fn encode(&mut self, raw: Raw, blocks: &[Block]) -> Result<&[u8], String> {
        let p = Picture::new(raw, blocks).ok_or_else(|| format!("a buffer without the picture it says ({raw:?})"))?;
        let (width, height) = (usize::from(raw.width), usize::from(raw.height));
        let pixels = match raw.format {
            Format::Rgb => Pixels::Rgb,
            Format::Bgr => Pixels::Bgr,
            Format::Rgbx | Format::Rgba => Pixels::Rgbx,
            Format::Bgrx | Format::Bgra => Pixels::Bgrx,
            Format::Yuy2 | Format::Uyvy | Format::I420 | Format::Nv12 => {
                let sampling = self.tight.fill(&p);
                return self.compressor.planes(width, height, sampling, &self.tight.luma, [&self.tight.chroma[0], &self.tight.chroma[1]]);
            }
        };
        self.compressor.pixels(width, height, pixels, p.planes[0].bytes, p.planes[0].stride)
    }
}

impl Tight {
    fn fill(&mut self, p: &Picture) -> Chroma {
        let Tight { luma: l, chroma: [u, v] } = self;
        l.clear();
        u.clear();
        v.clear();
        let (width, height) = (usize::from(p.raw.width), usize::from(p.raw.height));
        let full = p.raw.full;
        let y = |v: u8| if full { v } else { luma(v) };
        let c = |v: u8| if full { v } else { chroma(v) };
        let halves = 0..height.div_ceil(2);
        match p.raw.format {
            Format::Yuy2 | Format::Uyvy => {
                let (at, other) = if p.raw.format == Format::Yuy2 { (0, 1) } else { (1, 0) };
                for row in (0..height).map(|i| p.planes[0].row(i)) {
                    l.extend(row.chunks_exact(2).take(width).map(|p| y(p[at])));
                    u.extend(row.chunks_exact(4).map(|p| c(p[other])));
                    v.extend(row.chunks_exact(4).map(|p| c(p[other + 2])));
                }
                return Chroma::Half;
            }
            Format::Nv12 => {
                for row in halves.map(|i| p.planes[1].row(i * 2)) {
                    u.extend(row.chunks_exact(2).map(|p| c(p[0])));
                    v.extend(row.chunks_exact(2).map(|p| c(p[1])));
                }
            }
            _ => {
                for i in halves {
                    u.extend(p.planes[1].row(i * 2).iter().map(|b| c(*b)));
                    v.extend(p.planes[2].row(i * 2).iter().map(|b| c(*b)));
                }
            }
        }
        for row in (0..height).map(|i| p.planes[0].row(i)) {
            l.extend(row.iter().map(|b| y(*b)));
        }
        Chroma::Quarter
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn raw(format: Format, width: u16, height: u16) -> Raw {
        Raw { format, width, height, full: true }
    }

    fn tight(raw: Raw, blocks: &[Block]) -> Option<(Vec<u8>, [Vec<u8>; 2])> {
        let mut t = Tight { luma: vec![9], chroma: [vec![9], vec![]] };
        t.fill(&Picture::new(raw, blocks)?);
        Some((t.luma, t.chroma))
    }

    #[test]
    fn numbers_there_and_back() {
        assert!(Format::ALL.into_iter().all(|f| Format::of(f.id()) == Some(f)));
        assert_eq!((Format::of(0), Format::of(3)), (None, None));
    }

    /// 3x3, rows with a byte more than they need; the same picture from each format.
    #[test]
    fn rows_of_each_format() {
        let b = |bytes, stride| Block { bytes, stride };
        let (y, u, v) = (vec![1, 2, 3, 4, 5, 6, 7, 8, 9], vec![11, 12, 13, 14], vec![21, 22, 23, 24]);
        let expected = Some((y, [u, v]));
        let i420 = [1, 2, 3, 0, 4, 5, 6, 0, 7, 8, 9, 0, 11, 12, 13, 14, 21, 22, 23, 24];
        assert_eq!(tight(raw(Format::I420, 3, 3), &[b(&i420, 4)]), expected);
        assert_eq!(tight(raw(Format::I420, 3, 3), &[b(&i420[..11], 4), b(&[11, 12, 0, 13, 14], 3), b(&i420[16..], 2)]), expected);
        let nv12 = [&i420[..12], &[11, 21, 12, 22, 13, 23, 14, 24]].concat();
        assert_eq!(tight(raw(Format::Nv12, 3, 3), &[b(&nv12, 4)]), expected);
        let yuy2 = [1, 11, 2, 21, 3, 12, 0, 22, 0, 4, 13, 5, 23, 6, 14, 0, 24];
        assert_eq!(tight(raw(Format::Yuy2, 3, 2), &[b(&yuy2, 9)]), Some((vec![1, 2, 3, 4, 5, 6], [vec![11, 12, 13, 14], vec![21, 22, 23, 24]])));
        let uyvy: Vec<u8> = yuy2[..8].chunks(2).flat_map(|p| [p[1], p[0]]).collect();
        assert_eq!(tight(raw(Format::Uyvy, 3, 1), &[b(&uyvy, 8)]), Some((vec![1, 2, 3], [vec![11, 12], vec![21, 22]])));
    }

    /// Each format needs its own bytes a row: a stride of less, or a buffer that ends before the last row does, is refused.
    #[test]
    fn a_picture_within_its_buffer() {
        for f in Format::ALL {
            let r = raw(f, 5, 4);
            let bytes = [0; 200];
            let (row, stride) = match f {
                Format::Yuy2 | Format::Uyvy => (12, 12),
                Format::I420 | Format::Nv12 => (6, 6),
                Format::Rgb | Format::Bgr => (15, 15),
                _ => (20, 20),
            };
            let size = match f {
                Format::I420 | Format::Nv12 => 6 * 4 + 6 * 2,
                _ => row * 4,
            };
            let new = |n: usize, stride: i32| Picture::new(r, &[Block { bytes: &bytes[..n], stride }]).is_some();
            assert!(new(size, stride), "{f:?}");
            assert!(!new(size - 1, stride) && !new(200, stride - 2) && !new(200, 0) && !new(200, -stride) && !new(200, i32::MAX), "{f:?}");
        }
        assert!(Picture::new(raw(Format::Yuy2, 0, 4), &[Block { bytes: &[0; 9], stride: 9 }]).is_none());
        assert!(Picture::new(raw(Format::Yuy2, 4, 0), &[Block { bytes: &[0; 9], stride: 9 }]).is_none() && Picture::new(raw(Format::Rgb, 1, 1), &[]).is_none());
    }

    #[test]
    fn ranges() {
        assert_eq!([0, 16, 126, 235, 255].map(luma), [0, 0, 128, 255, 255]);
        assert_eq!([0, 16, 128, 240, 255].map(chroma), [0, 0, 127, 255, 255]);
    }
}

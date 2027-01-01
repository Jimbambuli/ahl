//! A session: one decoder or one encoder and its socket, of which it owns everything until the HAL closes its end.

use crate::ffi::{within, Decoder, Device, Display, Encoder, Frame, Mapped, Packet, Planes, Processor, Surface, LIMIT};
use crate::sequence::Sequence;
use crate::stream::fields;
use crate::transfer::{has_sps, NO_TRANSFER};
use base::message;
use rustix::fs::{memfd_create, MemfdFlags};
use rustix::io::Errno;
use std::io::Write;
use std::os::fd::{AsFd, BorrowedFd, OwnedFd};
use vaapi::{Ask, Format, Kind, Layout, Picture, Tell, SIZE};

type Result<T> = std::result::Result<T, Errno>;

/// Why a session ends.
struct End;

fn tell(socket: &OwnedFd, tell: &Tell, fd: Option<BorrowedFd>) -> std::result::Result<(), End> {
    message::send(socket, &tell.bytes(), fd.as_slice()).map_err(|_| End)
}

fn done(result: Result<()>) -> Tell {
    Tell::Done { tag: 0, status: result.map_or_else(|e| -e.raw_os_error(), |()| 0) }
}

/// ANSWER to each message, until the HAL closes the socket or says what a session does not know.
fn serve(socket: &OwnedFd, mut answer: impl FnMut(Ask) -> Option<Tell>) {
    let mut buffer = [0; SIZE];
    // (an error: a message that is too long)
    while let Ok(Some((n, fds))) = message::receive(socket, &mut buffer) {
        let ask = match Ask::read(&buffer[..n], fds) {
            Ok(ask) => ask,
            Err(e) => {
                eprintln!("ahl_vaapi: {}", e.text);
                return;
            }
        };
        let Some(said) = answer(ask) else { continue };
        if tell(socket, &said, None).is_err() {
            return;
        }
    }
}

/// The video processor, from the first picture on.
struct Copier<'a> {
    display: Display<'a>,
    processor: Option<Processor<'a>>,
    /// the driver takes no buffer of the HAL's (one on top of Vulkan only those its GPU decodes into), or has no processor
    refuses: bool,
    /// a picture has arrived in one: a driver may take it, name no error and write elsewhere (NVDEC's)
    arrives: bool,
}

impl<'a> Copier<'a> {
    fn new(device: &'a Device) -> Copier<'a> {
        Copier { display: device.display(), processor: None, refuses: !device.display().processes(), arrives: false }
    }

    /// From now on the processor copies.
    fn refused(&mut self) {
        if !self.refuses {
            eprintln!("ahl_vaapi: the driver takes no buffer of AHL's: the processor copies the pictures");
            self.refuses = true;
        }
    }

    fn copy(&mut self, from: u32, at: (u32, u32), to: u32, (width, height): (u32, u32)) -> Result<()> {
        let p = match self.processor.take() {
            Some(p) => p,
            None => Processor::new(self.display, width, height)?,
        };
        self.processor.insert(p).copy(from, at, to, width, height)
    }
}

/// The pictures the HAL knows by their numbers.
const PICTURES: usize = 64;

struct Decoding<'a> {
    socket: &'a OwnedFd,
    kind: Kind,
    decoder: Decoder<'a>,
    copier: Copier<'a>,
    /// the file the bitstream comes in, and its size
    input: Option<(OwnedFd, u32)>,
    pictures: [Option<Frame>; PICTURES],
    next: usize,
    sequence: Sequence,
    /// H.264: a picture may come as two fields, each an input of its own
    fields: bool,
}

pub fn decoder(socket: &OwnedFd, device: &Device, kind: Kind) {
    let decoder = match Decoder::open(device, kind) {
        Ok(d) => d,
        Err(e) => return eprintln!("ahl_vaapi: no decoder {kind:?}: {e}"),
    };
    let mut d = Decoding {
        socket,
        kind,
        decoder,
        copier: Copier::new(device),
        input: None,
        pictures: [const { None }; PICTURES],
        next: 0,
        sequence: Sequence::default(),
        fields: false,
    };
    serve(socket, |ask| match ask {
        Ask::Input(file, size) => {
            d.input = Some((file, size));
            None
        }
        Ask::Decode { size, tag, eos } => Some(d.decode(size, tag, eos).map_or_else(|e| done(Err(e)), |()| Tell::Decoded { delay: d.delay() })),
        Ask::Output { id, buffer, layout } => Some(done(d.output(id, &buffer, &layout))),
        Ask::Drop { id } => {
            d.take(id);
            None
        }
        Ask::Flush => {
            d.pictures = [const { None }; PICTURES];
            d.decoder.flush();
            Some(done(Ok(())))
        }
        Ask::Encode { .. } | Ask::Refused => Some(done(Err(Errno::INVAL))),
    });
}

impl Decoding<'_> {
    fn decode(&mut self, size: u32, tag: u64, eos: bool) -> Result<()> {
        if size > 0 {
            let packet = self.packet(size, tag)?;
            if self.kind == Kind::Avc {
                self.fields = fields(packet.data()).unwrap_or(self.fields);
            }
            if self.kind == Kind::Av1 && self.sequence.changes(packet.data()) {
                self.decoder.flush(); // (every picture before is out)
                self.decoder.forget_format();
            }
            self.decoder.send(Some(&packet))?;
            self.frames()?;
        }
        if eos {
            self.decoder.send(None)?;
            self.frames()?;
            self.decoder.flush(); // ready for more input after the end
        }
        Ok(())
    }

    /// The inputs the stream has the decoder hold back at most.
    fn delay(&self) -> Option<u32> {
        match self.kind {
            Kind::Avc | Kind::Hevc => self.decoder.reorders().map(|n| if self.fields { 2 * n } else { n }),
            Kind::Vp9 | Kind::Av1 => None,
        }
    }

    /// The first SIZE bytes of the input: a copy, which the HAL cannot change while it is read.
    fn packet(&self, size: u32, tag: u64) -> Result<Packet> {
        let Some((file, _)) = self.input.as_ref().filter(|(_, most)| size <= *most) else { return Err(Errno::INVAL) };
        let head = if self.kind == Kind::Hevc { NO_TRANSFER.len() } else { 0 };
        let mut packet = Packet::new(size.checked_add(head as u32).ok_or(Errno::INVAL)?, tag)?;
        let (before, data) = packet.data_mut().split_at_mut(head);
        let mut done = 0;
        while done < data.len() {
            match rustix::io::pread(file, &mut data[done..], done as u64)? {
                0 => return Err(Errno::INVAL), // the file is shorter than the HAL said
                n => done += n,
            }
        }
        if has_sps(data) {
            before.copy_from_slice(&NO_TRANSFER[..head]);
        } else {
            packet.skip(head);
        }
        Ok(packet)
    }

    fn frames(&mut self) -> Result<()> {
        while let Some(frame) = self.decoder.receive()? {
            let id = self.next;
            self.next = (id + 1) % PICTURES;
            let (width, height) = frame.size();
            let mut colour = frame.colour();
            // VP9 names a whole colour space, FFmpeg gives only its matrix: BT.709, BT.601 (625, 525) or BT.2020. H.273 has the same number for both
            const UNSPECIFIED: u8 = 2;
            if self.kind == Kind::Vp9 && colour.primaries == UNSPECIFIED && matches!(colour.matrix, 1 | 5 | 6 | 9) {
                colour.primaries = colour.matrix;
            }
            let frame_is = Tell::Frame { tag: frame.tag(), id: id as u32, width, height, ten_bit: frame.ten_bit(), colour, hdr: frame.hdr() };
            self.pictures[id] = Some(frame); // (one the HAL never took is dropped)
            tell(self.socket, &frame_is, None).map_err(|End| Errno::PIPE)?;
        }
        Ok(())
    }

    fn take(&mut self, id: u32) -> Option<Frame> {
        self.pictures.get_mut(id as usize)?.take()
    }

    fn output(&mut self, id: u32, buffer: &OwnedFd, layout: &Layout) -> Result<()> {
        let frame = self.pictures.get(id as usize).and_then(Option::as_ref).ok_or(Errno::NOENT)?;
        if (layout.width, layout.height) != frame.size() {
            return Err(Errno::INVAL);
        }
        let even = to_even(layout);
        let mut copied = Err(Errno::INVAL);
        if !self.copier.refuses {
            copied = Surface::new(self.copier.display, buffer, &even)
                .and_then(|to| self.copier.copy(frame.surface(), frame.place(), to.id(), (even.width, even.height)));
            if copied.is_ok() && !self.copier.arrives {
                // (one that cannot be read is no proof against the driver)
                self.copier.arrives = frame.fetch().and_then(|picture| same(&picture, frame.place(), buffer, layout)).unwrap_or(true);
                if !self.copier.arrives {
                    copied = Err(Errno::IO);
                }
            }
        }
        if copied.is_err() {
            copied = frame.fetch().and_then(|picture| write(&picture, frame.place(), buffer, layout));
            if copied.is_ok() {
                self.copier.refused();
            }
        }
        self.take(id);
        copied
    }
}

/// The picture in the buffer as NV12. RGB becomes BT.709 in limited range, as the video processor makes it and the HAL says in the stream.
fn read(buffer: &OwnedFd, layout: &Layout) -> Result<Frame> {
    let size = rustix::fs::seek(buffer, rustix::fs::SeekFrom::End(0))?;
    if layout.beyond(size).is_some() {
        return Err(Errno::INVAL);
    }
    let mut map = Mapped::new(buffer, size)?;
    let all = map.bytes();
    let mut picture = Frame::plain(layout.width, layout.height)?;
    let (luma, chroma, pitch) = picture.planes_mut().ok_or(Errno::IO)?;
    let (width, height) = (layout.width as usize, layout.height as usize);
    // the row Y of the plane I: N bytes
    let row = |i: usize, y: usize, n: usize| {
        let at = layout.offset[i] as usize + y * layout.pitch[i] as usize;
        all.get(at..at + n).ok_or(Errno::INVAL)
    };
    let (half, rows) = (width.div_ceil(2), height.div_ceil(2));
    match layout.format {
        Format::Nv12 | Format::Yuv420 => {
            for y in 0..height {
                luma[y * pitch[0]..][..width].copy_from_slice(row(0, y, width)?);
            }
            for y in 0..rows {
                let to = &mut chroma[y * pitch[1]..][..2 * half];
                if layout.format == Format::Nv12 {
                    // (of an odd width the last sample may end with the buffer)
                    let n = width.next_multiple_of(2).min(layout.pitch[1] as usize);
                    to[..n].copy_from_slice(row(1, y, n)?);
                } else {
                    let (cb, cr) = (row(1, y, half)?, row(2, y, half)?);
                    to.chunks_exact_mut(2).zip(cb.iter().zip(cr)).for_each(|(t, (b, r))| t.copy_from_slice(&[*b, *r]));
                }
            }
        }
        Format::Rgba | Format::Rgbx => {
            let rgb = |p: &[u8]| [i32::from(p[0]), i32::from(p[1]), i32::from(p[2])];
            for y in 0..height {
                let to = &mut luma[y * pitch[0]..][..width];
                to.iter_mut().zip(row(0, y, 4 * width)?.chunks_exact(4)).for_each(|(t, p)| {
                    let [r, g, b] = rgb(p);
                    *t = (((47 * r + 157 * g + 16 * b + 128) >> 8) + 16) as u8;
                });
            }
            for y in 0..rows {
                let (above, below) = (row(0, 2 * y, 4 * width)?, row(0, (2 * y + 1).min(height - 1), 4 * width)?);
                for (x, t) in chroma[y * pitch[1]..][..2 * half].chunks_exact_mut(2).enumerate() {
                    let next = (2 * x + 1).min(width - 1);
                    let mut sum = [0; 3];
                    for p in [&above[8 * x..], &above[4 * next..], &below[8 * x..], &below[4 * next..]] {
                        sum.iter_mut().zip(rgb(p)).for_each(|(s, c)| *s += c);
                    }
                    let [r, g, b] = sum;
                    t[0] = (((-26 * r - 86 * g + 112 * b + 512) >> 10) + 128) as u8;
                    t[1] = (((112 * r - 102 * g - 10 * b + 512) >> 10) + 128) as u8;
                }
            }
        }
        Format::P010 => return Err(Errno::INVAL),
    }
    drop(map);
    Ok(picture)
}

/// Whether the buffer has the part of PICTURE from (X, Y) on, by samples all over it.
fn same(picture: &Frame, (x, y): (u32, u32), buffer: &OwnedFd, layout: &Layout) -> Result<bool> {
    const SIDE: usize = 16;
    const ROUNDED: u8 = 2;
    let size = rustix::fs::seek(buffer, rustix::fs::SeekFrom::End(0))?;
    let Planes { luma, pitch, wide, .. } = picture.planes().ok_or(Errno::IO)?;
    let mut map = Mapped::new(buffer, size)?;
    let all = map.bytes();
    // the upper byte of a sample of two
    let (from, to) = (usize::from(wide), usize::from(layout.format == Format::P010));
    for i in 0..SIDE * SIDE {
        let (w, h) = ((i % SIDE) * layout.width as usize / SIDE, (i / SIDE) * layout.height as usize / SIDE);
        let is = luma.get((y as usize + h) * pitch[0] + (x as usize + w) * (1 + from) + from).ok_or(Errno::INVAL)?;
        let has = all.get(layout.offset[0] as usize + h * layout.pitch[0] as usize + w * (1 + to) + to).ok_or(Errno::INVAL)?;
        if is.abs_diff(*has) > ROUNDED {
            return Ok(false);
        }
    }
    Ok(true)
}

/// The part of PICTURE from (X, Y) on, as large as LAYOUT, into the buffer.
fn write(picture: &Frame, (x, y): (u32, u32), buffer: &OwnedFd, layout: &Layout) -> Result<()> {
    let size = rustix::fs::seek(buffer, rustix::fs::SeekFrom::End(0))?;
    let Planes { luma, chroma, pitch, wide } = picture.planes().ok_or(Errno::IO)?;
    let to_wide = match layout.format {
        Format::Nv12 => false,
        Format::P010 if wide => true,
        _ => return Err(Errno::INVAL),
    };
    if layout.beyond(size).is_some() {
        return Err(Errno::INVAL);
    }
    let mut map = Mapped::new(buffer, size)?;
    let (from, to) = (1 + usize::from(wide), 1 + usize::from(to_wide));
    let planes = [(luma, x, y, layout.width, layout.height), (chroma, x & !1, y / 2, layout.width.next_multiple_of(2), layout.height.div_ceil(2))];
    for (i, (data, x, y, width, height)) in planes.into_iter().enumerate() {
        let (x, width) = (x as usize * from, width as usize);
        for row in 0..height as usize {
            let source = data.get((y as usize + row) * pitch[i] + x..).and_then(|d| d.get(..width * from)).ok_or(Errno::INVAL)?;
            let at = layout.offset[i] as usize + row * layout.pitch[i] as usize;
            let target = map.bytes().get_mut(at..at + width * to).ok_or(Errno::INVAL)?;
            if from == to {
                target.copy_from_slice(source);
            } else {
                // 10 bits in the upper ones of 16, little endian, rounded to 8
                target.iter_mut().zip(source.chunks_exact(2)).for_each(|(t, s)| *t = (u16::from_le_bytes([s[0], s[1]]).saturating_add(0x80) >> 8) as u8);
            }
        }
    }
    Ok(())
}

/// A picture of an odd size is copied up to the even one, if the buffer has the row for it: else the video processor scales the chroma plane.
fn to_even(l: &Layout) -> Layout {
    let rows = |n: u32| u64::from(l.offset[0]) + u64::from(l.pitch[0]) * u64::from(n);
    let height = l.height.next_multiple_of(2);
    Layout { width: l.width.next_multiple_of(2), height: if u64::from(l.offset[1]) >= rows(height) { height } else { l.height }, ..*l }
}

/// An encoder encodes one stream: what comes after its end is another session's.
enum Stream {
    /// opens with its first picture's settings
    Before,
    Open(Encoder),
    Ended,
}

struct Encoding<'a> {
    socket: &'a OwnedFd,
    device: &'a Device,
    kind: Kind,
    stream: Stream,
    copier: Copier<'a>,
}

pub fn encoder(socket: &OwnedFd, device: &Device, kind: Kind) {
    let mut e = Encoding { socket, device, kind, stream: Stream::Before, copier: Copier::new(device) };
    serve(socket, |ask| {
        let result = match ask {
            Ask::Encode { picture, tag, eos } => within(LIMIT, || e.encode(picture, tag, eos)),
            Ask::Flush => {
                if let Stream::Open(_) = e.stream {
                    e.stream = Stream::Ended;
                }
                Ok(())
            }
            Ask::Drop { .. } | Ask::Input(..) => return None,
            Ask::Decode { .. } | Ask::Output { .. } | Ask::Refused => Err(Errno::INVAL),
        };
        if let Err(e) = result {
            eprintln!("ahl_vaapi: encode: {e}");
        }
        Some(done(result))
    });
}

impl Encoding<'_> {
    fn encode(&mut self, picture: Option<Picture>, tag: u64, eos: bool) -> Result<()> {
        if let Some(p) = picture {
            self.picture(&p, tag)?;
        }
        if let (true, Stream::Open(encoder)) = (eos, &mut self.stream) {
            let packets = encoder.encode(None);
            self.stream = Stream::Ended;
            self.packets(&packets?)?;
        }
        Ok(())
    }

    fn picture(&mut self, p: &Picture, tag: u64) -> Result<()> {
        if let Stream::Ended = self.stream {
            return Err(Errno::STALE);
        }
        let size = (p.layout.width, p.layout.height);
        let from = if self.copier.refuses { None } else { Surface::new(self.copier.display, &p.buffer, &p.layout).ok() };
        if let Stream::Before = self.stream {
            let encoder = Encoder::open(self.device, self.kind, size, &p.settings)?;
            let headers = encoder.headers();
            let file = file(headers)?;
            tell(self.socket, &Tell::Config { tag, size: headers.len() as u32 }, Some(file.as_fd())).map_err(|End| Errno::PIPE)?;
            self.stream = Stream::Open(encoder);
        }
        let Stream::Open(encoder) = &mut self.stream else { return Err(Errno::STALE) };
        if encoder.size() != size {
            return Err(Errno::INVAL); // its surfaces have the first picture's
        }
        let to = encoder.picture(tag, p.sync)?;
        let copied = from.ok_or(Errno::INVAL).and_then(|from| self.copier.copy(from.id(), (0, 0), to.surface(), size));
        if copied.is_err() {
            to.store(&read(&p.buffer, &p.layout)?)?;
            self.copier.refused();
        }
        let packets = encoder.encode(Some((&to, p.settings.rates)))?;
        self.packets(&packets)
    }

    fn packets(&self, packets: &[Packet]) -> Result<()> {
        for p in packets {
            let file = file(p.data())?;
            tell(self.socket, &Tell::Packet { tag: p.tag(), size: p.data().len() as u32, key: p.key() }, Some(file.as_fd())).map_err(|End| Errno::PIPE)?;
        }
        Ok(())
    }
}

/// BYTES in a file of their own.
fn file(bytes: &[u8]) -> Result<OwnedFd> {
    let mut f = std::fs::File::from(memfd_create(c"ahl-vaapi-packet", MemfdFlags::CLOEXEC)?);
    f.write_all(bytes).map_err(|_| Errno::IO)?;
    Ok(f.into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use vaapi::Format;

    #[test]
    fn even_where_there_is_room() {
        let l = Layout { format: Format::Nv12, width: 5, height: 3, offset: [0, 32, 0], pitch: [8, 8, 0] };
        let even = to_even(&l);
        assert_eq!((even.width, even.height), (6, 4));
        assert_eq!(to_even(&Layout { offset: [0, 24, 0], ..l }).height, 3);
        assert_eq!(to_even(&Layout { width: 4, height: 2, ..l }), Layout { width: 4, height: 2, ..l });
    }
}

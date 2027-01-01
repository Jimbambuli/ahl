//! FFmpeg: its decoders and encoders on VA-API, hardware only.

use super::context::{keeping, Kept};
use super::rates::changing;
use super::raw::*;
use super::va::Display;
use rustix::io::Errno;
use std::ffi::CStr;
use std::ptr::{null, null_mut, NonNull};
use vaapi::{Colour, Hdr, Kind, Mode, Rates, Settings, MAX_SIZE};

const EAGAIN: i32 = AVERROR_EAGAIN as i32;
const EOF: i32 = AVERROR_EOF as i32;
const INVALIDDATA: i32 = AVERROR_INVALIDDATA as i32;
const VAAPI: i32 = AV_PIX_FMT_VAAPI as i32;

/// A counted reference to something of FFmpeg's.
struct Buffer(NonNull<AVBufferRef>);

// SAFETY: FFmpeg counts atomically.
unsafe impl Send for Buffer {}

impl Buffer {
    fn new(b: *mut AVBufferRef) -> Result<Buffer, Errno> {
        NonNull::new(b).map(Buffer).ok_or(Errno::NOMEM)
    }

    /// One more, which who gets it ends.
    fn another(&self) -> Result<*mut AVBufferRef, Errno> {
        // SAFETY: a live reference.
        let b = unsafe { av_buffer_ref(self.0.as_ptr()) };
        if b.is_null() {
            Err(Errno::NOMEM)
        } else {
            Ok(b)
        }
    }
}

impl Drop for Buffer {
    fn drop(&mut self) {
        let mut b = self.0.as_ptr();
        // SAFETY: this one's own reference.
        unsafe { av_buffer_unref(&mut b) };
    }
}

/// The VA-API device of the render node. libva's display may be used by several threads.
pub struct Device {
    context: Buffer,
    vulkan: bool,
}

impl Device {
    /// With the card's VA-API driver, or if that does not decode with "vulkan", the one on top of any card's Vulkan driver, which libva never takes by itself.
    pub fn open() -> Option<Device> {
        let decodes = |d: &Device| d.decodes(Kind::Avc);
        let own = Device::load(false);
        if own.as_ref().is_some_and(decodes) {
            return own;
        }
        Device::load(true).filter(decodes).or(own)
    }

    /// Whether it decodes the kind, 8 bit: a driver may name a profile and fail with every picture, so one is tried. A grey one.
    pub fn decodes(&self, kind: Kind) -> bool {
        const GREY: std::ops::RangeInclusive<u8> = 160..=176; // (limited range: 0xb4)
        let sample: &[u8] = match kind {
            Kind::Avc => include_bytes!("../probe/h264"),
            Kind::Hevc => include_bytes!("../probe/hevc"),
            Kind::Vp9 => include_bytes!("../probe/vp9"),
            Kind::Av1 => include_bytes!("../probe/av1"),
        };
        let first = || {
            let mut packet = Packet::new(sample.len() as u32, 0)?;
            packet.data_mut().copy_from_slice(sample);
            let mut decoder = Decoder::open(self, kind)?;
            decoder.send(Some(&packet))?;
            decoder.send(None)?;
            decoder.receive()?.ok_or(Errno::NODATA)?.fetch()
        };
        let named = self.display().decodes(kind, false);
        let is = named && has_decoder(kind) && first().is_ok_and(|p| p.planes().is_some_and(|p| p.luma.first().is_some_and(|y| GREY.contains(y))));
        if named && !is {
            eprintln!("ahl_vaapi: {}: names {kind:?}, but does not decode it", self.display().vendor());
        }
        is
    }

    /// Whether the driver names an encoder of the kind. None is tried: after a picture for a try VCN of AMD's hangs.
    pub fn encodes(&self, kind: Kind) -> bool {
        has_encoder(kind) && self.display().encodes(kind)
    }

    /// Is it the driver "vulkan"?
    pub fn vulkan(&self) -> bool {
        self.vulkan
    }

    /// With the driver "vulkan", or the one of the desktop's choice. Nothing is tried.
    pub fn load(vulkan: bool) -> Option<Device> {
        let (mut b, mut options) = (null_mut(), null_mut());
        // SAFETY: places for the new reference and the list of options, which is copied; names.
        let r = unsafe {
            if vulkan {
                av_dict_set(&mut options, c"driver".as_ptr(), c"vulkan".as_ptr(), 0);
            }
            let r = av_hwdevice_ctx_create(&mut b, AV_HWDEVICE_TYPE_VAAPI as i32, null(), options, 0);
            av_dict_free(&mut options);
            r
        };
        if r < 0 {
            None
        } else {
            Buffer::new(b).ok().map(|context| Device { context, vulkan })
        }
    }

    pub fn another(&self) -> Result<Device, Errno> {
        Buffer::new(self.context.another()?).map(|context| Device { context, vulkan: self.vulkan })
    }

    pub fn display(&self) -> Display<'_> {
        // SAFETY: the reference's data is an AVHWDeviceContext, whose own one is VA-API's; it lives as long as SELF.
        unsafe {
            let context: *const AVHWDeviceContext = AVBufferRef::DATA.get(self.context.0.as_ptr()).cast();
            Display::of(AVVAAPIDeviceContext::DISPLAY.get(AVHWDeviceContext::HWCTX.get(context)))
        }
    }
}

/// The planes of a picture in the process's memory.
pub struct Planes<'a> {
    pub luma: &'a [u8],
    pub chroma: &'a [u8],
    /// the bytes a row
    pub pitch: [usize; 2],
    /// a sample has two
    pub wide: bool,
}

/// A picture on the GPU.
pub struct Frame(NonNull<AVFrame>);

impl Frame {
    fn new() -> Result<Frame, Errno> {
        // SAFETY: a new one.
        NonNull::new(unsafe { av_frame_alloc() }).map(Frame).ok_or(Errno::NOMEM)
    }

    fn get<T: Copy>(&self, member: Member<AVFrame, T>) -> T {
        // SAFETY: a live frame.
        unsafe { member.get(self.0.as_ptr()) }
    }

    /// Its VA surface.
    pub fn surface(&self) -> u32 {
        self.get(AVFrame::DATA_3) as usize as u32
    }

    /// Where the stream's picture begins in the surface: of a hardware decoder's FFmpeg crops only the right and the bottom itself.
    pub fn place(&self) -> (u32, u32) {
        (self.get(AVFrame::CROP_LEFT) as u32, self.get(AVFrame::CROP_TOP) as u32)
    }

    pub fn size(&self) -> (u32, u32) {
        let (left, top) = self.place();
        ((self.get(AVFrame::WIDTH).max(0) as u32).saturating_sub(left), (self.get(AVFrame::HEIGHT).max(0) as u32).saturating_sub(top))
    }

    /// The tag of its input.
    pub fn tag(&self) -> u64 {
        self.get(AVFrame::PTS) as u64
    }

    pub fn ten_bit(&self) -> bool {
        // SAFETY: a frame of VA-API (receive) has the reference, whose data is an AVHWFramesContext.
        unsafe {
            let reference = self.get(AVFrame::HW_FRAMES_CTX);
            let frames: *const AVHWFramesContext = AVBufferRef::DATA.get(reference).cast();
            i64::from(AVHWFramesContext::SW_FORMAT.get(frames)) == AV_PIX_FMT_P010
        }
    }

    /// One of NV12 in the process's memory.
    pub fn plain(width: u32, height: u32) -> Result<Frame, Errno> {
        let f = Frame::new()?;
        // SAFETY: a new frame, which says how large its planes are to be.
        unsafe {
            AVFrame::FORMAT.set(f.0.as_ptr(), AV_PIX_FMT_NV12 as i32);
            AVFrame::WIDTH.set(f.0.as_ptr(), i32::try_from(width).map_err(|_| Errno::INVAL)?);
            AVFrame::HEIGHT.set(f.0.as_ptr(), i32::try_from(height).map_err(|_| Errno::INVAL)?);
            if av_frame_get_buffer(f.0.as_ptr(), 0) < 0 {
                return Err(Errno::NOMEM);
            }
        }
        Ok(f)
    }

    /// PICTURE, of the same size, into this one on the GPU.
    pub fn store(&self, picture: &Frame) -> Result<(), Errno> {
        // SAFETY: both are live.
        if unsafe { av_hwframe_transfer_data(self.0.as_ptr(), picture.0.as_ptr(), 0) } < 0 {
            return Err(Errno::IO);
        }
        Ok(())
    }

    /// The picture in the process's memory, NV12 or P010.
    pub fn fetch(&self) -> Result<Frame, Errno> {
        let to = Frame::new()?;
        // SAFETY: both are live; one without data gets them.
        let r = unsafe { av_hwframe_transfer_data(to.0.as_ptr(), self.0.as_ptr(), 0) };
        let format = i64::from(to.get(AVFrame::FORMAT));
        if r < 0 || (format != AV_PIX_FMT_NV12 && format != AV_PIX_FMT_P010) {
            return Err(Errno::IO);
        }
        Ok(to)
    }

    /// Of a fetched one.
    pub fn planes(&self) -> Option<Planes<'_>> {
        let wide = i64::from(self.get(AVFrame::FORMAT)) == AV_PIX_FMT_P010;
        let rows = usize::try_from(self.get(AVFrame::HEIGHT)).ok()?;
        let pitch = [usize::try_from(self.get(AVFrame::LINESIZE_0)).ok()?, usize::try_from(self.get(AVFrame::LINESIZE_1)).ok()?];
        let (luma, chroma) = (self.get(AVFrame::DATA_0), self.get(AVFrame::DATA_1));
        if luma.is_null() || chroma.is_null() {
            return None;
        }
        // SAFETY: FFmpeg made planes of so many rows, which live with the frame.
        let of = |plane, size| unsafe { std::slice::from_raw_parts(plane, size) };
        Some(Planes { luma: of(luma, pitch[0] * rows), chroma: of(chroma, pitch[1] * rows.div_ceil(2)), pitch, wide })
    }

    /// As planes(), of one that nothing else has.
    pub fn planes_mut(&mut self) -> Option<(&mut [u8], &mut [u8], [usize; 2])> {
        let Planes { luma, chroma, pitch, .. } = self.planes()?;
        let (luma, chroma) = ((luma.as_ptr().cast_mut(), luma.len()), (chroma.as_ptr().cast_mut(), chroma.len()));
        // SAFETY: two planes that do not overlap, for as long as SELF is borrowed.
        unsafe { Some((std::slice::from_raw_parts_mut(luma.0, luma.1), std::slice::from_raw_parts_mut(chroma.0, chroma.1), pitch)) }
    }

    pub fn colour(&self) -> Colour {
        // (H.273's numbers, which have 8 bits)
        let [primaries, transfer, matrix, range] =
            [AVFrame::COLOR_PRIMARIES, AVFrame::COLOR_TRC, AVFrame::COLORSPACE, AVFrame::COLOR_RANGE].map(|m| self.get(m) as u8);
        Colour { primaries, transfer, matrix, range }
    }

    /// FFmpeg gives a stream's to each picture they are for.
    pub fn hdr(&self) -> Hdr {
        let q = |r: AVRational| f64::from(r.num) / f64::from(r.den);
        let place = |r: AVRational| (q(r).min(1.0) * 50000.0 + 0.5) as u16;
        let light = |r: AVRational| (q(r) * 10000.0 + 0.5) as u32;
        let mut hdr = Hdr::default();
        // SAFETY: side data of a kind is the structure of that kind and lives with the frame.
        unsafe {
            let data = |kind: i64| {
                let d = av_frame_get_side_data(self.0.as_ptr(), kind as i32);
                if d.is_null() {
                    null()
                } else {
                    AVFrameSideData::DATA.get(d).cast_const()
                }
            };
            let m: *const AVMasteringDisplayMetadata = data(AV_FRAME_DATA_MASTERING_DISPLAY_METADATA).cast();
            if !m.is_null() {
                if AVMasteringDisplayMetadata::HAS_PRIMARIES.get(m) != 0 {
                    let [r, g, b] = AVMasteringDisplayMetadata::DISPLAY_PRIMARIES.get(m);
                    let w = AVMasteringDisplayMetadata::WHITE_POINT.get(m);
                    hdr.xy = [r[0], r[1], g[0], g[1], b[0], b[1], w[0], w[1]].map(place);
                }
                if AVMasteringDisplayMetadata::HAS_LUMINANCE.get(m) != 0 {
                    hdr.max_luminance = light(AVMasteringDisplayMetadata::MAX_LUMINANCE.get(m));
                    hdr.min_luminance = light(AVMasteringDisplayMetadata::MIN_LUMINANCE.get(m));
                }
            }
            let l: *const AVContentLightMetadata = data(AV_FRAME_DATA_CONTENT_LIGHT_LEVEL).cast();
            if !l.is_null() {
                hdr.max_cll = AVContentLightMetadata::MAXCLL.get(l) as u16;
                hdr.max_fall = AVContentLightMetadata::MAXFALL.get(l) as u16;
            }
        }
        hdr
    }
}

impl Drop for Frame {
    fn drop(&mut self) {
        let mut f = self.0.as_ptr();
        // SAFETY: this one's own.
        unsafe { av_frame_free(&mut f) };
    }
}

/// A piece of a bitstream.
pub struct Packet(NonNull<AVPacket>);

impl Packet {
    fn empty() -> Result<Packet, Errno> {
        // SAFETY: a new one.
        NonNull::new(unsafe { av_packet_alloc() }).map(Packet).ok_or(Errno::NOMEM)
    }

    /// SIZE bytes, all 0.
    pub fn new(size: u32, tag: u64) -> Result<Packet, Errno> {
        let p = Packet::empty()?;
        // SAFETY: the new packet; its data have the size it was made with.
        unsafe {
            if av_new_packet(p.0.as_ptr(), i32::try_from(size).map_err(|_| Errno::INVAL)?) < 0 {
                return Err(Errno::NOMEM);
            }
            AVPacket::DATA.get(p.0.as_ptr()).write_bytes(0, size as usize);
            AVPacket::PTS.set(p.0.as_ptr(), tag as i64);
        }
        Ok(p)
    }

    fn get<T: Copy>(&self, member: Member<AVPacket, T>) -> T {
        // SAFETY: a live packet.
        unsafe { member.get(self.0.as_ptr()) }
    }

    pub fn data(&self) -> &[u8] {
        // SAFETY: as FFmpeg has them, for as long as the packet lives.
        unsafe { bytes(self.get(AVPacket::DATA), self.get(AVPacket::SIZE)) }
    }

    /// Only of a packet of new().
    pub fn data_mut(&mut self) -> &mut [u8] {
        // SAFETY: new() made them, nothing else has them.
        unsafe { std::slice::from_raw_parts_mut(self.get(AVPacket::DATA), self.get(AVPacket::SIZE) as usize) }
    }

    /// Without its first N bytes.
    pub fn skip(&mut self, n: usize) {
        let n = n.min(self.data().len());
        // SAFETY: the data stay within what they were; FFmpeg ends them by another reference.
        unsafe {
            AVPacket::DATA.set(self.0.as_ptr(), self.get(AVPacket::DATA).add(n));
            AVPacket::SIZE.set(self.0.as_ptr(), self.get(AVPacket::SIZE) - n as i32);
        }
    }

    /// The tag of its picture.
    pub fn tag(&self) -> u64 {
        self.get(AVPacket::PTS) as u64
    }

    pub fn key(&self) -> bool {
        i64::from(self.get(AVPacket::FLAGS)) & AV_PKT_FLAG_KEY != 0
    }
}

impl Drop for Packet {
    fn drop(&mut self) {
        let mut p = self.0.as_ptr();
        // SAFETY: this one's own.
        unsafe { av_packet_free(&mut p) };
    }
}

/// SAFETY: DATA has SIZE bytes, or it is none.
unsafe fn bytes<'a>(data: *mut u8, size: i32) -> &'a [u8] {
    if data.is_null() || size <= 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(data, size as usize) }
    }
}

struct Context(NonNull<AVCodecContext>, *const AVCodec);

impl Context {
    fn new(codec: *const AVCodec) -> Result<Context, Errno> {
        if codec.is_null() {
            return Err(Errno::NOSYS);
        }
        // SAFETY: a codec of FFmpeg's.
        NonNull::new(unsafe { avcodec_alloc_context3(codec) }).map(|c| Context(c, codec)).ok_or(Errno::NOMEM)
    }

    fn raw(&self) -> *mut AVCodecContext {
        self.0.as_ptr()
    }

    fn get<T: Copy>(&self, member: Member<AVCodecContext, T>) -> T {
        // SAFETY: a live context.
        unsafe { member.get(self.raw()) }
    }

    fn set<T: Copy>(&mut self, member: Member<AVCodecContext, T>, value: T) {
        // SAFETY: a live context, this one's own.
        unsafe { member.set(self.raw(), value) }
    }

    /// An option of the codec's own.
    fn option(&mut self, name: &CStr, value: i64) {
        // SAFETY: the codec's options are there from the start.
        unsafe { av_opt_set_int(self.get(AVCodecContext::PRIV_DATA), name.as_ptr(), value, 0) };
    }

    fn open(&mut self) -> Result<(), Errno> {
        // SAFETY: the codec it was made for.
        if unsafe { avcodec_open2(self.raw(), self.1, null_mut()) } < 0 {
            Err(Errno::INVAL)
        } else {
            Ok(())
        }
    }
}

impl Drop for Context {
    fn drop(&mut self) {
        let mut c = self.raw();
        // SAFETY: this one's own.
        unsafe { avcodec_free_context(&mut c) };
    }
}

/// FFmpeg's own by name: those have VA-API (for AV1 the default is libdav1d, without). Null where the desktop's FFmpeg is built without it.
fn decoder(kind: Kind) -> *const AVCodec {
    let name = match kind {
        Kind::Avc => c"h264",
        Kind::Hevc => c"hevc",
        Kind::Vp9 => c"vp9",
        Kind::Av1 => c"av1",
    };
    // SAFETY: a name.
    unsafe { avcodec_find_decoder_by_name(name.as_ptr()) }
}

fn encoder(kind: Kind) -> *const AVCodec {
    let name = match kind {
        Kind::Avc => c"h264_vaapi",
        Kind::Hevc => c"hevc_vaapi",
        Kind::Vp9 | Kind::Av1 => return null(),
    };
    // SAFETY: a name.
    unsafe { avcodec_find_encoder_by_name(name.as_ptr()) }
}

/// Whether the desktop's FFmpeg has them: a distribution may leave out H.264 and HEVC (Fedora's libavcodec-free), whatever the GPU can.
pub fn has_decoder(kind: Kind) -> bool {
    !decoder(kind).is_null()
}

fn has_encoder(kind: Kind) -> bool {
    !encoder(kind).is_null()
}

pub struct Decoder<'a> {
    context: Context,
    kept: Option<Kept>,
    display: Display<'a>,
}

impl<'a> Decoder<'a> {
    pub fn open(device: &'a Device, kind: Kind) -> Result<Decoder<'a>, Errno> {
        let mut c = Context::new(decoder(kind))?;
        c.set(AVCodecContext::HW_DEVICE_CTX, device.context.another()?);
        c.set(AVCodecContext::GET_FORMAT, hardware as GetFormat);
        c.set(AVCodecContext::EXTRA_HW_FRAMES, 8); // pictures the HAL has not taken yet
        c.set(AVCodecContext::THREAD_COUNT, 1); // (quirks/: FFmpeg calls libva in the thread that calls it)
                                                // else the bitstream alone says how much of the GPU's memory it takes
        c.set(AVCodecContext::MAX_PIXELS, i64::from(MAX_SIZE) * i64::from(MAX_SIZE));
        c.open()?;
        let display = device.display();
        let kept = Kept::of(kind, &display.vendor());
        Ok(Decoder { context: c, kept, display })
    }

    /// PACKET, or the end of the stream. Broken data are skipped, as a device's decoder does.
    pub fn send(&mut self, packet: Option<&Packet>) -> Result<(), Errno> {
        let p = packet.map_or(null(), |p| p.0.as_ptr().cast_const());
        // SAFETY: both are live.
        match keeping(&mut self.kept, || unsafe { avcodec_send_packet(self.context.raw(), p) }) {
            0.. | INVALIDDATA => Ok(()),
            _ => Err(Errno::IO),
        }
    }

    /// The next picture that is ready.
    pub fn receive(&mut self) -> Result<Option<Frame>, Errno> {
        const BROKEN: usize = 64; // (a packet may have several pictures, each broken for itself)
        for _ in 0..BROKEN {
            let f = Frame::new()?;
            // SAFETY: both are live.
            match keeping(&mut self.kept, || unsafe { avcodec_receive_frame(self.context.raw(), f.0.as_ptr()) }) {
                // (hardware() lets no others come)
                0.. if f.get(AVFrame::FORMAT) != VAAPI || f.get(AVFrame::HW_FRAMES_CTX).is_null() => return Err(Errno::IO),
                0.. => return Ok(Some(f)),
                EAGAIN | EOF => return Ok(None),
                INVALIDDATA => {}
                _ => return Err(Errno::IO),
            }
        }
        Err(Errno::IO)
    }

    /// The pictures it holds back at most to put them in order, as the stream says or, where it does not, as they came; none before the first one.
    pub fn reorders(&self) -> Option<u32> {
        let begun = i64::from(self.context.get(AVCodecContext::PIX_FMT)) != AV_PIX_FMT_NONE;
        begun.then(|| self.context.get(AVCodecContext::HAS_B_FRAMES).max(0) as u32)
    }

    /// Ready for another stream; pictures that are not out are dropped.
    pub fn flush(&mut self) {
        // SAFETY: a live decoder.
        unsafe { avcodec_flush_buffers(self.context.raw()) };
    }

    /// The next sequence asks for its surfaces anew.
    pub fn forget_format(&mut self) {
        self.context.set(AVCodecContext::PIX_FMT, AV_PIX_FMT_NONE as i32);
    }
}

impl Drop for Decoder<'_> {
    fn drop(&mut self) {
        if let Some(kept) = self.kept.take() {
            kept.destroy(self.display.raw());
        }
    }
}

unsafe extern "C" fn hardware(_: *mut AVCodecContext, formats: *const i32) -> i32 {
    // SAFETY: FFmpeg's list ends with AV_PIX_FMT_NONE.
    let mut formats = (0..).map(|i| unsafe { formats.add(i).read() }).take_while(|f| i64::from(*f) != AV_PIX_FMT_NONE);
    formats.find(|f| *f == VAAPI).unwrap_or_else(|| {
        eprintln!("ahl_vaapi: the stream needs a format VA-API does not decode");
        AV_PIX_FMT_NONE as i32
    })
}

pub struct Encoder {
    context: Context,
    /// its pictures, NV12 surfaces
    frames: Buffer,
    opened: Rates,
    /// the driver has had other rates since
    changed: bool,
    constant: bool,
}

impl Encoder {
    pub fn open(device: &Device, kind: Kind, (width, height): (u32, u32), s: &Settings) -> Result<Encoder, Errno> {
        let side = |n: u32| i32::try_from(n).map_err(|_| Errno::INVAL);
        let (width, height) = (side(width)?, side(height)?);
        let mut c = Context::new(encoder(kind))?;
        // SAFETY: a new AVHWFramesContext, not used before its init.
        let frames = unsafe {
            let frames = Buffer::new(av_hwframe_ctx_alloc(device.context.0.as_ptr()))?;
            let f: *mut AVHWFramesContext = AVBufferRef::DATA.get(frames.0.as_ptr()).cast();
            AVHWFramesContext::FORMAT.set(f, VAAPI);
            AVHWFramesContext::SW_FORMAT.set(f, AV_PIX_FMT_NV12 as i32);
            AVHWFramesContext::WIDTH.set(f, width);
            AVHWFramesContext::HEIGHT.set(f, height);
            if av_hwframe_ctx_init(frames.0.as_ptr()) < 0 {
                return Err(Errno::INVAL);
            }
            frames
        };
        c.set(AVCodecContext::WIDTH, width);
        c.set(AVCodecContext::HEIGHT, height);
        c.set(AVCodecContext::PIX_FMT, VAAPI);
        c.set(AVCodecContext::HW_FRAMES_CTX, frames.another()?);
        let Rates { bitrate, num, den } = s.rates;
        c.set(AVCodecContext::FRAMERATE, AVRational { num, den });
        c.set(AVCodecContext::TIME_BASE, AVRational { num: den, den: num }); // the tags count pictures
        c.set(AVCodecContext::MAX_B_FRAMES, 0); // as AOSP's software encoders by default: every packet in input order
        const FIRST_ONLY: u32 = 1 << 20;
        let gop = if s.gop == 0 { FIRST_ONLY } else { s.gop.min(i32::MAX as u32) };
        c.set(AVCodecContext::GOP_SIZE, gop as i32);
        // the headers apart: the codec specific data of the format
        c.set(AVCodecContext::FLAGS, c.get(AVCodecContext::FLAGS) | AV_CODEC_FLAG_GLOBAL_HEADER as i32);
        // FFmpeg's numbers are the bitstream's: H.264's profile_idc, constrained baseline with its flag; HEVC's main
        const CONSTRAINED: i32 = 1 << 9;
        let profile = match (kind, s.profile) {
            (Kind::Hevc, _) => 1,
            (_, high_or_main @ (100 | 77)) => high_or_main as i32,
            _ => 66 | CONSTRAINED,
        };
        c.set(AVCodecContext::PROFILE, profile);
        if s.level != 0 {
            c.set(AVCodecContext::LEVEL, side(s.level)?);
        }
        let mode = match s.mode {
            Mode::Vbr => c"VBR",
            Mode::Cbr => c"CBR",
            Mode::Cqp(_) => c"CQP",
        };
        // SAFETY: as in option().
        unsafe { av_opt_set(c.get(AVCodecContext::PRIV_DATA), c"rc_mode".as_ptr(), mode.as_ptr(), 0) };
        match s.mode {
            Mode::Cqp(qp) => c.option(c"qp", if qp == 0 { 26 } else { qp.into() }),
            Mode::Vbr | Mode::Cbr => {
                c.set(AVCodecContext::BIT_RATE, bitrate.into());
                c.set(AVCodecContext::RC_MAX_RATE, bitrate.into());
            }
        }
        c.option(c"async_depth", 1); // each picture's packet before the next picture
        c.set(AVCodecContext::COLOR_PRIMARIES, s.colour.primaries.into());
        c.set(AVCodecContext::COLOR_TRC, s.colour.transfer.into());
        c.set(AVCodecContext::COLORSPACE, s.colour.matrix.into());
        c.set(AVCodecContext::COLOR_RANGE, s.colour.range.into());
        c.open()?;
        let mode = mode.to_string_lossy();
        eprintln!("ahl_vaapi: encoder {kind:?} {width}x{height} {num}/{den} fps, gop {gop}, {mode} {bitrate} bit/s, profile {profile}");
        Ok(Encoder { context: c, frames, opened: s.rates, changed: false, constant: matches!(s.mode, Mode::Cqp(_)) })
    }

    pub fn size(&self) -> (u32, u32) {
        (self.context.get(AVCodecContext::WIDTH) as u32, self.context.get(AVCodecContext::HEIGHT) as u32)
    }

    /// The codec's headers.
    pub fn headers(&self) -> &[u8] {
        // SAFETY: the context's, unchanged while it is open.
        unsafe { bytes(self.context.get(AVCodecContext::EXTRADATA), self.context.get(AVCodecContext::EXTRADATA_SIZE)) }
    }

    /// A surface for a picture; SYNC: as an IDR picture.
    pub fn picture(&self, tag: u64, sync: bool) -> Result<Frame, Errno> {
        let f = Frame::new()?;
        // SAFETY: a new frame.
        unsafe {
            if av_hwframe_get_buffer(self.frames.0.as_ptr(), f.0.as_ptr(), 0) < 0 {
                return Err(Errno::NOMEM);
            }
            AVFrame::PTS.set(f.0.as_ptr(), tag as i64);
            AVFrame::PICT_TYPE.set(f.0.as_ptr(), if sync { AV_PICTURE_TYPE_I } else { AV_PICTURE_TYPE_NONE } as i32);
        }
        Ok(f)
    }

    /// A picture with its rates, or the end of the stream; the packets that are ready.
    pub fn encode(&mut self, picture: Option<(&Frame, Rates)>) -> Result<Vec<Packet>, Errno> {
        let rates = picture.map_or(self.opened, |(_, rates)| rates);
        self.changed |= !self.constant && rates != self.opened;
        let changed = (self.changed && picture.is_some()).then_some(rates);
        let frame = picture.map_or(null(), |(f, _)| f.0.as_ptr().cast_const());
        changing(changed, || {
            // SAFETY: both are live.
            if unsafe { avcodec_send_frame(self.context.raw(), frame) } < 0 {
                return Err(Errno::IO);
            }
            let mut packets = vec![];
            loop {
                let p = Packet::empty()?;
                // SAFETY: both are live.
                match unsafe { avcodec_receive_packet(self.context.raw(), p.0.as_ptr()) } {
                    0.. => packets.push(p),
                    EAGAIN | EOF => return Ok(packets),
                    _ => return Err(Errno::IO),
                }
            }
        })
    }
}

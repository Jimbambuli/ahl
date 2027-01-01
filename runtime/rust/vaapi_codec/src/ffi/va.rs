//! libva: what the driver has, surfaces on the HAL's buffers, the video processor.

use super::raw::*;
use rustix::io::Errno;
use std::ffi::CStr;
use std::mem::zeroed;
use std::os::fd::{AsRawFd, OwnedFd};
use std::ptr::null_mut;
use vaapi::{Format, Kind, Layout, Limits};

const SUCCESS: i32 = VA_STATUS_SUCCESS as i32;
const INVALID: u32 = VA_INVALID_ID as u32;

/// The display of a Device, which lives as long.
#[derive(Clone, Copy)]
pub struct Display<'a>(VADisplay, std::marker::PhantomData<&'a ()>);

impl Display<'_> {
    /// SAFETY: D is initialized, and ended only after 'a.
    pub(super) unsafe fn of(d: VADisplay) -> Self {
        Display(d, std::marker::PhantomData)
    }

    pub(super) fn raw(self) -> VADisplay {
        self.0
    }

    pub fn vendor(self) -> String {
        // SAFETY: libva's text or none.
        unsafe {
            let v = vaQueryVendorString(self.0);
            if v.is_null() {
                String::new()
            } else {
                CStr::from_ptr(v).to_string_lossy().into_owned()
            }
        }
    }

    fn entrypoints(self, profile: i64) -> Vec<i64> {
        // SAFETY: the list has the room libva names.
        unsafe {
            let mut list = vec![0; vaMaxNumEntrypoints(self.0).max(0) as usize];
            let mut n = 0;
            if vaQueryConfigEntrypoints(self.0, profile as i32, list.as_mut_ptr(), &mut n) != SUCCESS {
                return vec![];
            }
            list.truncate(n.max(0) as usize);
            list.into_iter().map(i64::from).collect()
        }
    }

    /// Has it a video processor?
    pub fn processes(self) -> bool {
        self.entrypoints(VAPROFILENONE).contains(&VAENTRYPOINTVIDEOPROC)
    }

    pub fn decodes(self, kind: Kind, ten_bit: bool) -> bool {
        let profile = match (kind, ten_bit) {
            (Kind::Avc, false) => VAPROFILEH264HIGH,
            (Kind::Avc, true) => return false,
            (Kind::Hevc, false) => VAPROFILEHEVCMAIN,
            (Kind::Hevc, true) => VAPROFILEHEVCMAIN10,
            (Kind::Vp9, false) => VAPROFILEVP9PROFILE0,
            (Kind::Vp9, true) => VAPROFILEVP9PROFILE2,
            (Kind::Av1, _) => VAPROFILEAV1PROFILE0,
        };
        self.entrypoints(profile).contains(&VAENTRYPOINTVLD)
    }

    /// The driver's encoder: profile and entry point.
    fn encoder(self, kind: Kind) -> Option<(i64, i64)> {
        let profile = match kind {
            Kind::Avc => VAPROFILEH264MAIN,
            Kind::Hevc => VAPROFILEHEVCMAIN,
            Kind::Vp9 | Kind::Av1 => return None,
        };
        let has = self.entrypoints(profile);
        [VAENTRYPOINTENCSLICE, VAENTRYPOINTENCSLICELP].into_iter().find(|e| has.contains(e)).map(|e| (profile, e))
    }

    pub fn encodes(self, kind: Kind) -> bool {
        self.encoder(kind).is_some()
    }

    /// The picture sizes the driver's encoder takes, as FFmpeg checks them.
    pub fn limits(self, kind: Kind) -> Result<Limits, Errno> {
        let (profile, entrypoint) = self.encoder(kind).ok_or(Errno::NOSYS)?;
        let config = Config::new(self, profile, entrypoint)?;
        let list = config.surface_attributes().ok_or(Errno::IO)?;
        // SAFETY: these attributes are numbers.
        let value = |kind: i64| list.iter().find(|a| i64::from(a.kind) == kind).map(|a| unsafe { a.value.value.i } as u32);
        let min = (value(VASURFACEATTRIBMINWIDTH).unwrap_or(1), value(VASURFACEATTRIBMINHEIGHT).unwrap_or(1));
        match (value(VASURFACEATTRIBMAXWIDTH), value(VASURFACEATTRIBMAXHEIGHT)) {
            (Some(w @ 1..), Some(h @ 1..)) => Ok(Limits { min, max: (w, h) }),
            _ => Err(Errno::NODATA),
        }
    }
}

struct Config<'a>(Display<'a>, u32);

impl<'a> Config<'a> {
    fn new(d: Display<'a>, profile: i64, entrypoint: i64) -> Result<Config<'a>, Errno> {
        let mut config = INVALID;
        // SAFETY: a place for the new one.
        let r = unsafe { vaCreateConfig(d.0, profile as i32, entrypoint as i32, null_mut(), 0, &mut config) };
        if r == SUCCESS {
            Ok(Config(d, config))
        } else {
            Err(Errno::NOSYS)
        }
    }

    fn surface_attributes(&self) -> Option<Vec<VASurfaceAttrib>> {
        // SAFETY: numbers and pointers may be 0; the second call has the room the first one names.
        unsafe {
            let mut n = 0;
            if vaQuerySurfaceAttributes(self.0 .0, self.1, null_mut(), &mut n) != SUCCESS {
                return None;
            }
            let mut list = vec![zeroed::<VASurfaceAttrib>(); n as usize];
            if vaQuerySurfaceAttributes(self.0 .0, self.1, list.as_mut_ptr(), &mut n) != SUCCESS {
                return None;
            }
            list.truncate(n as usize);
            Some(list)
        }
    }
}

impl Drop for Config<'_> {
    fn drop(&mut self) {
        // SAFETY: made by new().
        unsafe { vaDestroyConfig(self.0 .0, self.1) };
    }
}

/// A picture in a linear dma-buf of the HAL's.
pub struct Surface<'a>(Display<'a>, u32);

impl<'a> Surface<'a> {
    /// The planes of LAYOUT have to lie within BUFFER: a driver believes what it is told.
    pub fn new(d: Display<'a>, buffer: &OwnedFd, layout: &Layout) -> Result<Surface<'a>, Errno> {
        let size = rustix::fs::seek(buffer, rustix::fs::SeekFrom::End(0))?;
        if let Some(plane) = layout.beyond(size) {
            let (w, h, at, pitch) = (layout.width, layout.height, layout.offset[plane], layout.pitch[plane]);
            eprintln!("ahl_vaapi: a buffer of {size} bytes has no plane {plane} of {w}x{h} at {at} with {pitch} bytes a row");
            return Err(Errno::INVAL);
        }
        let drm = |name: &[u8; 4]| u32::from_le_bytes(*name);
        let (fourcc, format, layers) = match layout.format {
            Format::Nv12 => (VA_FOURCC_NV12, VA_RT_FORMAT_YUV420, &[drm(b"R8  "), drm(b"GR88")][..]),
            Format::P010 => (VA_FOURCC_P010, VA_RT_FORMAT_YUV420_10, &[drm(b"R16 "), drm(b"GR32")][..]),
            Format::Yuv420 => (VA_FOURCC_I420, VA_RT_FORMAT_YUV420, &[drm(b"R8  "); 3][..]),
            Format::Rgba => (VA_FOURCC_RGBA, VA_RT_FORMAT_RGB32, &[drm(b"AB24")][..]),
            Format::Rgbx => (VA_FOURCC_RGBX, VA_RT_FORMAT_RGB32, &[drm(b"XB24")][..]),
        };
        let mut picture = VADRMPRIMESurfaceDescriptor {
            fourcc: fourcc as u32,
            width: layout.width,
            height: layout.height,
            num_objects: 1,
            num_layers: layers.len() as u32,
            ..Default::default()
        };
        // (the modifier 0: linear)
        picture.objects[0] = Object { fd: buffer.as_raw_fd(), size: u32::try_from(size).map_err(|_| Errno::INVAL)?, drm_format_modifier: 0 };
        for (i, format) in layers.iter().enumerate() {
            let one = |n: u32| [n, 0, 0, 0];
            let layer = Layer { drm_format: *format, num_planes: 1, offset: one(layout.offset[i]), pitch: one(layout.pitch[i]), ..Default::default() };
            picture.layers[i] = layer;
        }
        let attribute = |kind: i64, value_kind: i64, value: Value| VASurfaceAttrib {
            kind: kind as i32,
            flags: VA_SURFACE_ATTRIB_SETTABLE as u32,
            value: VAGenericValue { kind: value_kind as i32, value },
        };
        let memory = Value { i: VA_SURFACE_ATTRIB_MEM_TYPE_DRM_PRIME_2 as i32 };
        let mut attributes = [
            attribute(VASURFACEATTRIBMEMORYTYPE, VAGENERICVALUETYPEINTEGER, memory),
            attribute(VASURFACEATTRIBEXTERNALBUFFERDESCRIPTOR, VAGENERICVALUETYPEPOINTER, Value { p: (&raw mut picture).cast() }),
        ];
        let mut surface = INVALID;
        // SAFETY: the attributes and the picture they point to live for the call; the driver takes the buffer by a descriptor of its own.
        let r = unsafe { vaCreateSurfaces(d.0, format as u32, layout.width, layout.height, &mut surface, 1, attributes.as_mut_ptr(), 2) };
        if r == SUCCESS {
            Ok(Surface(d, surface))
        } else {
            Err(Errno::INVAL)
        }
    }

    pub fn id(&self) -> u32 {
        self.1
    }
}

impl Drop for Surface<'_> {
    fn drop(&mut self) {
        // SAFETY: made by new().
        unsafe { vaDestroySurfaces(self.0 .0, &mut self.1, 1) };
    }
}

/// The GPU's video processor: it copies pictures and converts their formats.
pub struct Processor<'a> {
    context: u32,
    config: Config<'a>,
}

impl<'a> Processor<'a> {
    pub fn new(d: Display<'a>, width: u32, height: u32) -> Result<Processor<'a>, Errno> {
        let config = Config::new(d, VAPROFILENONE, VAENTRYPOINTVIDEOPROC)?;
        let mut context = INVALID;
        // SAFETY: a live display and its configuration; the place for the context.
        let r = unsafe { vaCreateContext(d.0, config.1, width as i32, height as i32, VA_PROGRESSIVE as i32, null_mut(), 0, &mut context) };
        if r == SUCCESS {
            Ok(Processor { context, config })
        } else {
            Err(Errno::NOSYS)
        }
    }

    /// WIDTH x HEIGHT of the surface FROM, from (X, Y) on, into TO, and waits for it.
    pub fn copy(&self, from: u32, (x, y): (u32, u32), to: u32, width: u32, height: u32) -> Result<(), Errno> {
        let side = |n: u32| u16::try_from(n).map_err(|_| Errno::INVAL);
        let place = |n: u32| i16::try_from(n).map_err(|_| Errno::INVAL);
        let region = VARectangle { x: 0, y: 0, width: side(width)?, height: side(height)? };
        let source = VARectangle { x: place(x)?, y: place(y)?, ..region };
        let mut p =
            VAProcPipelineParameterBuffer { surface: from, surface_region: &source, surface_color_standard: 0, output_region: &region, others: [0; 24] };
        let d = self.config.0 .0;
        let mut buffer = INVALID;
        // SAFETY: libva copies the parameters; the region they point to lives until the picture is done.
        unsafe {
            let size = size_of_val(&p) as u32;
            if vaCreateBuffer(d, self.context, VAPROCPIPELINEPARAMETERBUFFERTYPE as i32, size, 1, (&raw mut p).cast(), &mut buffer) != SUCCESS {
                return Err(Errno::NOMEM);
            }
            let done = vaBeginPicture(d, self.context, to) == SUCCESS
                && vaRenderPicture(d, self.context, &mut buffer, 1) == SUCCESS
                && vaEndPicture(d, self.context) == SUCCESS
                && vaSyncSurface(d, to) == SUCCESS;
            vaDestroyBuffer(d, buffer);
            if done {
                Ok(())
            } else {
                Err(Errno::IO)
            }
        }
    }
}

impl Drop for Processor<'_> {
    fn drop(&mut self) {
        // SAFETY: made by new(), ended once.
        unsafe { vaDestroyContext(self.config.0 .0, self.context) };
    }
}

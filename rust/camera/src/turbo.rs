//! libjpeg-turbo's own interface (libturbojpeg), a binding of what is used, the library loaded with the first stream that needs it. It is the
//! one encoder that keeps up: jpeg-encoder, the one in Rust, takes 2.5 times as long for a frame and has nothing for ARM.
#![allow(unsafe_code, non_snake_case)]

use std::ffi::{c_char, c_int, c_uchar, c_ulong, c_void, CStr};
use std::sync::OnceLock;

dl::library! {
    Turbo = c"libturbojpeg.so.0";
    fn tjInitCompress() -> *mut c_void;
    fn tjDestroy(handle: *mut c_void) -> c_int;
    fn tjGetErrorStr2(handle: *mut c_void) -> *mut c_char;
    fn tjBufSize(width: c_int, height: c_int, sampling: c_int) -> c_ulong;
    fn tjCompress2(
        handle: *mut c_void, from: *const c_uchar, width: c_int, pitch: c_int, height: c_int, format: c_int, to: *mut *mut c_uchar,
        size: *mut c_ulong, sampling: c_int, quality: c_int, flags: c_int,
    ) -> c_int;
    fn tjCompressFromYUVPlanes(
        handle: *mut c_void, planes: *const *const c_uchar, width: c_int, strides: *const c_int, height: c_int, sampling: c_int,
        to: *mut *mut c_uchar, size: *mut c_ulong, quality: c_int, flags: c_int,
    ) -> c_int;
}

/// How much chroma there is (TJSAMP).
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Chroma {
    /// one for two pixels of a row, 4:2:2
    Half = 1,
    /// one for four, 4:2:0
    Quarter = 2,
}

/// TJPF
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Pixels {
    Rgb = 0,
    Bgr = 1,
    Rgbx = 2,
    Bgrx = 3,
}

const QUALITY: c_int = 90;
/// TJFLAG_NOREALLOC: the output's memory is the caller's, of tjBufSize() bytes.
const OWN_MEMORY: c_int = 1024;

pub struct Compressor {
    turbo: &'static Turbo,
    handle: *mut c_void,
    out: Vec<u8>,
}

// SAFETY: a handle belongs to no thread; one at a time uses it (&mut).
unsafe impl Send for Compressor {}

impl Compressor {
    pub fn new() -> Result<Compressor, String> {
        static TURBO: OnceLock<Result<Turbo, String>> = OnceLock::new();
        let turbo = TURBO.get_or_init(Turbo::load).as_ref().map_err(String::clone)?;
        // SAFETY: the library is loaded
        let handle = unsafe { (turbo.tjInitCompress)() };
        if handle.is_null() {
            return Err("libjpeg-turbo: no compressor".into());
        }
        Ok(Compressor { turbo, handle, out: vec![] })
    }

    /// Rows of WIDTH luma and of half as many chroma samples, without gaps.
    pub fn planes(&mut self, width: usize, height: usize, sampling: Chroma, luma: &[u8], chroma: [&[u8]; 2]) -> Result<&[u8], String> {
        let half = width.div_ceil(2);
        let rows = if sampling == Chroma::Half { height } else { height.div_ceil(2) };
        assert!(luma.len() == width * height && chroma.iter().all(|c| c.len() == half * rows));
        let (planes, strides) = ([luma.as_ptr(), chroma[0].as_ptr(), chroma[1].as_ptr()], [width as c_int, half as c_int, half as c_int]);
        let (f, handle) = (self.turbo.tjCompressFromYUVPlanes, self.handle);
        self.compress(width, height, sampling, |w, h, to, size| {
            // SAFETY: planes of the sizes their strides and the sampling say
            unsafe { f(handle, planes.as_ptr(), w, strides.as_ptr(), h, sampling as c_int, to, size, QUALITY, OWN_MEMORY) }
        })
    }

    /// Rows of STRIDE bytes, the last one may end with its pixels.
    pub fn pixels(&mut self, width: usize, height: usize, format: Pixels, from: &[u8], stride: usize) -> Result<&[u8], String> {
        let row = width * if matches!(format, Pixels::Rgb | Pixels::Bgr) { 3 } else { 4 };
        assert!(height > 0 && stride >= row && from.len() >= stride * (height - 1) + row);
        let pitch = c_int::try_from(stride).map_err(|e| e.to_string())?;
        let (f, handle) = (self.turbo.tjCompress2, self.handle);
        self.compress(width, height, Chroma::Quarter, |w, h, to, size| {
            // SAFETY: the rows are there (above)
            unsafe { f(handle, from.as_ptr(), w, pitch, h, format as c_int, to, size, Chroma::Quarter as c_int, QUALITY, OWN_MEMORY) }
        })
    }

    fn compress(
        &mut self,
        width: usize,
        height: usize,
        sampling: Chroma,
        f: impl FnOnce(c_int, c_int, *mut *mut c_uchar, *mut c_ulong) -> c_int,
    ) -> Result<&[u8], String> {
        let (w, h) = (c_int::from(u16::try_from(width).map_err(|e| e.to_string())?), c_int::from(u16::try_from(height).map_err(|e| e.to_string())?));
        // SAFETY: numbers
        let most = unsafe { (self.turbo.tjBufSize)(w, h, sampling as c_int) };
        if most == 0 || most == c_ulong::MAX {
            return Err(format!("libjpeg-turbo: no picture of {width}x{height}"));
        }
        self.out.resize(most as usize, 0);
        let (mut to, mut size) = (self.out.as_mut_ptr(), most);
        if f(w, h, &mut to, &mut size) != 0 {
            // SAFETY: the handle's own text, there until its next call
            return Err(unsafe { CStr::from_ptr((self.turbo.tjGetErrorStr2)(self.handle)) }.to_string_lossy().into_owned());
        }
        self.out.get(..size as usize).ok_or_else(|| "libjpeg-turbo: more than it said".into())
    }
}

impl Drop for Compressor {
    fn drop(&mut self) {
        // SAFETY: this one's own
        unsafe { (self.turbo.tjDestroy)(self.handle) };
    }
}

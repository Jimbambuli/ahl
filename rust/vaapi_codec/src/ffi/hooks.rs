//! Three functions of libva as this program has them, which FFmpeg calls instead of libva's. Each goes on to libva's own; what it does before
//! is a named deviation that goes away when FFmpeg does it itself:
//!
//! - FFmpeg's encoders take the bit rate and frame rate only when they open, VA-API with every picture. vaEndPicture adds changed rates to it.
//! - FFmpeg makes a new context when the picture size of a VP9 stream changes; Mesa's (radeonsi) has the references in the context: a picture
//!   predicted from one of another size (WebRTC's streams have them) came out as garbage. vaDestroyContext keeps a VP9 decoder's context for
//!   the next vaCreateContext of the same profile.

use super::raw::*;
use std::cell::Cell;
use std::ffi::{c_void, CStr};
use std::mem::{size_of, transmute};
use std::sync::OnceLock;
use vaapi::Rates;

/// A decoder's context that outlives a change of the picture size.
#[derive(Clone, Copy, Default)]
pub struct Kept {
    /// while FFmpeg has none
    context: Option<u32>,
    /// what it is for
    profile: i32,
}

thread_local! {
    // of the codec this thread is in
    static KEPT: Cell<Option<Kept>> = const { Cell::new(None) };
    static RATES: Cell<Option<Rates>> = const { Cell::new(None) };
}

/// F, FFmpeg's decoding, with the context of KEPT, if it keeps one.
pub fn keeping<T>(kept: &mut Option<Kept>, f: impl FnOnce() -> T) -> T {
    KEPT.set(*kept);
    let r = f();
    *kept = KEPT.take();
    r
}

impl Kept {
    /// With its decoder.
    pub fn destroy(self, d: VADisplay) {
        if let Some(c) = self.context {
            vaDestroyContext(d, c);
        }
    }
}

/// F, FFmpeg's encoding of one picture, with rates other than those it opened with.
pub fn changing<T>(rates: Option<Rates>, f: impl FnOnce() -> T) -> T {
    RATES.set(rates);
    let r = f();
    RATES.set(None);
    r
}

/// libva's own function behind the one here.
fn next(known: &'static OnceLock<usize>, name: &CStr) -> *mut c_void {
    const RTLD_NEXT: *mut c_void = usize::MAX as *mut c_void;
    // SAFETY: a name of a library this program is linked with.
    let f = *known.get_or_init(|| unsafe { dlsym(RTLD_NEXT, name.as_ptr()) } as usize);
    assert!(f != 0, "libva has no {name:?}");
    f as *mut c_void
}

#[no_mangle]
pub extern "C" fn vaDestroyContext(d: VADisplay, context: u32) -> i32 {
    static NEXT: OnceLock<usize> = OnceLock::new();
    if let Some(kept @ Kept { context: None, .. }) = KEPT.get() {
        KEPT.set(Some(Kept { context: Some(context), ..kept }));
        return VA_STATUS_SUCCESS as i32;
    }
    // SAFETY: the function's type is libva's (build.rs); its arguments are the caller's.
    let f: extern "C" fn(VADisplay, u32) -> i32 = unsafe { transmute(next(&NEXT, c"vaDestroyContext")) };
    f(d, context)
}

#[no_mangle]
pub extern "C" fn vaCreateContext(d: VADisplay, config: u32, w: i32, h: i32, flag: i32, targets: *mut u32, n: i32, out: *mut u32) -> i32 {
    static NEXT: OnceLock<usize> = OnceLock::new();
    if let Some(kept) = KEPT.get() {
        let profile = profile(d, config);
        if let Some(context) = kept.context {
            if profile == Some(kept.profile) {
                KEPT.set(Some(Kept { context: None, ..kept }));
                // SAFETY: the caller's place for the new context.
                unsafe { out.write(context) };
                return VA_STATUS_SUCCESS as i32;
            }
            vaDestroyContext(d, context); // (one is kept: for real)
        }
        KEPT.set(Some(Kept { context: None, profile: profile.unwrap_or(VAPROFILENONE as i32) }));
    }
    type F = extern "C" fn(VADisplay, u32, i32, i32, i32, *mut u32, i32, *mut u32) -> i32;
    // SAFETY: as above.
    let f: F = unsafe { transmute(next(&NEXT, c"vaCreateContext")) };
    f(d, config, w, h, flag, targets, n, out)
}

fn profile(d: VADisplay, config: u32) -> Option<i32> {
    let (mut profile, mut entrypoint) = (0, 0);
    // SAFETY: the list has the room libva names.
    unsafe {
        let mut n = vaMaxNumConfigAttributes(d);
        let mut list = vec![VAConfigAttrib::default(); usize::try_from(n).ok()?];
        let r = vaQueryConfigAttributes(d, config, &mut profile, &mut entrypoint, list.as_mut_ptr(), &mut n);
        (r == VA_STATUS_SUCCESS as i32).then_some(profile)
    }
}

/// After FFmpeg's own parameters, which on an IDR picture have the rates it opened with; the values as in its vaapi_encode.c.
#[no_mangle]
pub extern "C" fn vaEndPicture(d: VADisplay, context: u32) -> i32 {
    static NEXT: OnceLock<usize> = OnceLock::new();
    if let Some(rates) = RATES.get() {
        const MB_RATE_CONTROL: u32 = 3; // the place of these bits in rc_flags
        let rc = VAEncMiscParameterRateControl {
            bits_per_second: rates.bitrate,
            target_percentage: 100,
            window_size: 1000,
            ICQ_quality_factor: 1,
            rc_flags: 2 << MB_RATE_CONTROL,
            ..Default::default()
        };
        let full = (u64::from(rates.bitrate) * 3 / 4) as u32;
        let hrd = VAEncMiscParameterHRD { initial_buffer_fullness: full, buffer_size: rates.bitrate, ..Default::default() };
        let (mut num, mut den) = (0, 0);
        // SAFETY: places for two numbers.
        unsafe { av_reduce(&mut num, &mut den, rates.num.into(), rates.den.into(), 65535) };
        let rate = VAEncMiscParameterFrameRate { framerate: ((den as u32) << 16) | num as u32, ..Default::default() };
        let taken = add(d, context, VAENCMISCPARAMETERTYPERATECONTROL, rc)
            && add(d, context, VAENCMISCPARAMETERTYPEHRD, hrd)
            && add(d, context, VAENCMISCPARAMETERTYPEFRAMERATE, rate);
        if !taken {
            eprintln!("ahl_vaapi: the driver takes no new rates");
        }
    }
    // SAFETY: as above.
    let f: extern "C" fn(VADisplay, u32) -> i32 = unsafe { transmute(next(&NEXT, c"vaEndPicture")) };
    f(d, context)
}

/// PARAMETER, one of the structures of numbers above, to the picture the context has begun.
fn add<T>(d: VADisplay, context: u32, kind: i64, parameter: T) -> bool {
    #[repr(C)]
    struct Misc<T> {
        kind: i32,
        parameter: T,
    }
    let mut misc = Misc { kind: kind as i32, parameter };
    let mut buffer = 0;
    // SAFETY: libva copies the bytes of MISC, a structure of numbers without gaps (VAEncMiscParameterBuffer).
    unsafe {
        let size = size_of::<Misc<T>>() as u32;
        if vaCreateBuffer(d, context, VAENCMISCPARAMETERBUFFERTYPE as i32, size, 1, (&raw mut misc).cast(), &mut buffer) != VA_STATUS_SUCCESS as i32 {
            return false;
        }
        let r = vaRenderPicture(d, context, &mut buffer, 1);
        vaDestroyBuffer(d, buffer);
        r == VA_STATUS_SUCCESS as i32
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// FFmpeg finds these, not libva's.
    #[test]
    fn before_libva() {
        let ours = [vaDestroyContext as *const c_void, vaCreateContext as *const c_void, vaEndPicture as *const c_void];
        for (name, ours) in [c"vaDestroyContext", c"vaCreateContext", c"vaEndPicture"].iter().zip(ours) {
            const RTLD_DEFAULT: *mut c_void = std::ptr::null_mut();
            // SAFETY: names.
            let (found, next) = unsafe { (dlsym(RTLD_DEFAULT, name.as_ptr()), dlsym(usize::MAX as *mut c_void, name.as_ptr())) };
            assert!(found.cast_const() == ours && !next.is_null() && next != found, "{name:?}");
        }
    }
}

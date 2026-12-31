// Description: an encoder's bit and frame rate change while it runs
//  FFmpeg's encoders take the bit rate and frame rate only when they open, VA-API
//  with every picture: a video call could not follow its connection. FFmpeg calls
//  this vaEndPicture instead of libva's, which adds changed rates to the picture.
// Author: Jimbambuli <30672094+Jimbambuli@users.noreply.github.com>
// Bug: none known
// Applied-Upstream: not there yet (FFmpeg 9.1)
// Affects: FFmpeg, its VA-API encoders
// Test: tests/smoke/parts/media.part

use super::hooks::next;
use super::raw::*;
use std::cell::Cell;
use std::mem::{size_of, transmute};
use std::sync::OnceLock;
use vaapi::Rates;

thread_local! {
    // of the encoder this thread is in
    static RATES: Cell<Option<Rates>> = const { Cell::new(None) };
}

/// F, FFmpeg's encoding of one picture, with rates other than those it opened with.
pub fn changing<T>(rates: Option<Rates>, f: impl FnOnce() -> T) -> T {
    RATES.set(rates);
    let r = f();
    RATES.set(None);
    r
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
    #[test]
    fn before_libva() {
        assert!(super::super::hooks::before_libva(c"vaEndPicture", super::vaEndPicture as *const _));
    }
}

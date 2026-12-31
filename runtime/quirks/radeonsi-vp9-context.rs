// Description: a VP9 decoder keeps its context when the picture size changes
//  FFmpeg makes a new context when the picture size of a VP9 stream changes;
//  Mesa's (radeonsi) has the references in the context: a picture predicted from
//  one of another size (WebRTC's streams have them) came out as garbage. FFmpeg
//  calls these two functions instead of libva's: the context is kept for the next
//  one of the same profile.
// Author: Jimbambuli <30672094+Jimbambuli@users.noreply.github.com>
// Bug: none known
// Applied-Upstream: not fixed (Mesa 26.3, FFmpeg 9.1)
// Affects: Mesa, radeonsi (AMD), with FFmpeg's VA-API decoder
// Test: tests/smoke/parts/mediaswitch.part

use super::hooks::next;
use super::raw::*;
use std::cell::Cell;
use std::mem::transmute;
use std::sync::OnceLock;
use vaapi::Kind;

/// A decoder's context that outlives a change of the picture size.
#[derive(Clone, Copy, Default)]
pub struct Kept {
    /// while FFmpeg has none
    context: Option<u32>,
    /// what it is for
    profile: i32,
}

thread_local! {
    // of the decoder this thread is in
    static KEPT: Cell<Option<Kept>> = const { Cell::new(None) };
}

/// F, FFmpeg's decoding, with the context of KEPT, if it keeps one.
pub fn keeping<T>(kept: &mut Option<Kept>, f: impl FnOnce() -> T) -> T {
    KEPT.set(*kept);
    let r = f();
    *kept = KEPT.take();
    r
}

impl Kept {
    /// For a decoder of KIND with the driver of VENDOR, if it needs one.
    pub fn of(kind: Kind, vendor: &str) -> Option<Kept> {
        (kind == Kind::Vp9 && vendor.contains("Mesa")).then(Kept::default)
    }

    /// With its decoder.
    pub fn destroy(self, d: VADisplay) {
        if let Some(c) = self.context {
            vaDestroyContext(d, c);
        }
    }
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

#[cfg(test)]
mod tests {
    #[test]
    fn before_libva() {
        assert!(super::super::hooks::before_libva(c"vaDestroyContext", super::vaDestroyContext as *const _));
        assert!(super::super::hooks::before_libva(c"vaCreateContext", super::vaCreateContext as *const _));
    }
}

//! libva's own functions behind those that this program has under the same names, which FFmpeg then calls instead (quirks/).

use super::raw::dlsym;
use std::ffi::{c_void, CStr};
use std::sync::OnceLock;

/// libva's own function behind the one here.
pub fn next(known: &'static OnceLock<usize>, name: &CStr) -> *mut c_void {
    const RTLD_NEXT: *mut c_void = usize::MAX as *mut c_void;
    // SAFETY: a name of a library this program is linked with.
    let f = *known.get_or_init(|| unsafe { dlsym(RTLD_NEXT, name.as_ptr()) } as usize);
    assert!(f != 0, "libva has no {name:?}");
    f as *mut c_void
}

/// Whether FFmpeg finds OURS by this name, not libva's.
#[cfg(test)]
pub fn before_libva(name: &CStr, ours: *const c_void) -> bool {
    // (both libraries are linked only where something calls them)
    std::hint::black_box([super::raw::avcodec_flush_buffers as *const c_void, super::raw::vaMaxNumEntrypoints as *const c_void]);
    const RTLD_DEFAULT: *mut c_void = std::ptr::null_mut();
    // SAFETY: a name.
    let (found, next) = unsafe { (dlsym(RTLD_DEFAULT, name.as_ptr()), dlsym(usize::MAX as *mut c_void, name.as_ptr())) };
    found.cast_const() == ours && !next.is_null() && next != found
}

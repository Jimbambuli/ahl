//! A library of the desktop's that is loaded while the program runs: the program starts on a desktop without it and says so, and neither its
//! headers nor the library are needed to build.
#![allow(unsafe_code)]

use std::ffi::{c_char, c_int, c_void, CStr};

extern "C" {
    fn dlopen(name: *const c_char, flags: c_int) -> *mut c_void;
    fn dlsym(library: *mut c_void, name: *const c_char) -> *mut c_void;
}
const RTLD_NOW: c_int = 2;

/// A library that is loaded, and stays so.
pub struct Loaded {
    handle: *mut c_void,
    name: &'static CStr,
}

impl Loaded {
    /// # Safety
    /// NAME's initialisation is run: a library whose own is harmless.
    pub unsafe fn open(name: &'static CStr) -> Result<Loaded, String> {
        // SAFETY: a name with its end
        let handle = unsafe { dlopen(name.as_ptr(), RTLD_NOW) };
        match handle.is_null() {
            true => Err(format!("no {}", name.to_string_lossy())),
            false => Ok(Loaded { handle, name }),
        }
    }

    /// The address of a function, never null.
    pub fn function(&self, name: &CStr) -> Result<*mut c_void, String> {
        // SAFETY: a library that is loaded, a name with its end
        let f = unsafe { dlsym(self.handle, name.as_ptr()) };
        match f.is_null() {
            true => Err(format!("{} without {}", self.name.to_string_lossy(), name.to_string_lossy())),
            false => Ok(f),
        }
    }
}

/// library! { NAME = c"FILE"; fn FUNCTION(ARGUMENT: TYPE, ...) -> TYPE; ... }: a struct NAME with the functions, as the library's headers declare
/// them, and NAME::load().
#[macro_export]
macro_rules! library {
    ($name:ident = $file:literal; $(fn $f:ident($($a:ident: $t:ty),* $(,)?) $(-> $r:ty)?;)*) => {
        pub struct $name { $(pub $f: unsafe extern "C" fn($($a: $t),*) $(-> $r)?),* }

        impl $name {
            pub fn load() -> Result<$name, String> {
                // SAFETY: a library of the desktop's this crate is a binding of
                let l = unsafe { $crate::Loaded::open($file)? };
                Ok($name { $($f: {
                    const NAME: &std::ffi::CStr = match std::ffi::CStr::from_bytes_with_nul(concat!(stringify!($f), "\0").as_bytes()) {
                        Ok(n) => n,
                        Err(_) => panic!(),
                    };
                    // SAFETY: the library's headers declare the function of this name so
                    unsafe { std::mem::transmute::<*mut std::ffi::c_void, unsafe extern "C" fn($($t),*) $(-> $r)?>(l.function(NAME)?) }
                }),* })
            }
        }
    };
}

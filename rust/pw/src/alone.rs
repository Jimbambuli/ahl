//! A helper in the world's pid namespace takes the way to signal its processes from itself.
#![allow(unsafe_code)]

use std::ffi::{c_int, c_long};

extern "C" {
    fn syscall(number: c_long, ...) -> c_long;
    fn close(fd: c_int) -> c_int;
}
// (the same numbers everywhere)
const CREATE_RULESET: c_long = 444;
const RESTRICT_SELF: c_long = 446;
/// struct landlock_ruleset_attr: handled access to files and to the network, scopes
const SIGNALS: [u64; 3] = [0, 0, 1 << 1]; // LANDLOCK_SCOPE_SIGNAL

/// No signal from here on to a process outside this one, for this thread and those it starts (Landlock): before the first other thread. The kernel has it since
/// 6.12; false: this one has not, then the sandbox's filter is alone (ahl sandbox helper).
pub fn alone() -> bool {
    // SAFETY: a structure that is there for the call and its size; the descriptor is ours
    unsafe {
        let rules = syscall(CREATE_RULESET, SIGNALS.as_ptr(), size_of_val(&SIGNALS), 0 as c_long);
        if rules < 0 {
            return false;
        }
        let r = syscall(RESTRICT_SELF, rules, 0 as c_long);
        close(rules as c_int);
        r == 0
    }
}

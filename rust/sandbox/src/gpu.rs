//! The device files of the graphics drivers.

use base::env;
use std::path::{Path, PathBuf};

/// What the Vulkan driver of the system opens in the render server's process. Drivers of the kernel's DRM need /dev/dri alone (AMD,
/// Intel, NVK, Turnip, Panfrost, V3D, PowerVR, Asahi); those of a vendor's kernel module have devices of their own.
const GPU_DEVICES: [&str; 10] = [
    "/dev/dri",
    "/dev/nvidiactl",
    "/dev/nvidia-modeset",
    "/dev/nvidia-uvm",
    "/dev/nvidia[0-9]*", // NVIDIA
    "/dev/nvmap",
    "/dev/nvhost-*",
    "/dev/nvgpu", // its Tegra
    "/dev/mali[0-9]*",
    "/dev/pvrsrvkm", // Arm Mali, PowerVR
];
const WSL: &str = "/dev/dxg";
/// Adreno with Qualcomm's kernel: Turnip takes its memory from the heap.
const KGSL: [&str; 3] = ["/dev/kgsl-3d0", "/dev/dma_heap/system", "/dev/ion"];

/// ... that are there, and those the user names (AHL_GPU_DEVICES, of host::gpu).
pub fn devices() -> Vec<PathBuf> {
    devices_and(&env("AHL_GPU_DEVICES").and_then(|v| v.into_string().ok()).unwrap_or_default())
}

/// ... with USERS, a list with spaces, for the environment's.
pub fn devices_and(users: &str) -> Vec<PathBuf> {
    let mut names: Vec<&str> = GPU_DEVICES.to_vec();
    names.push(WSL);
    if Path::new(KGSL[0]).exists() {
        names.extend(KGSL);
    }
    names.extend(users.split_whitespace());
    names.iter().flat_map(|n| paths_like(n)).filter(|p| p.exists()).collect()
}

/// The kernel's drivers, by the start of their names, with whose Vulkan drivers a render server's system calls are measured (filter::RENDER); Mesa's names of these and of the one
/// that draws on the processor.
const MEASURED: ([&str; 3], [&str; 4]) = (["amdgpu", "i915", "msm"], ["radeon_icd", "intel_icd", "freedreno_icd", "lvp_icd"]);

/// Are all cards of such a driver? DEVICES: devices(); NAMED: VK_DRIVER_FILES. No card at all: Mesa draws on the processor.
pub fn measured(devices: &[PathBuf], named: Option<&str>) -> bool {
    let drivers = paths_like("/sys/class/drm/renderD*/device/driver").into_iter().map(|d| d.read_link().ok()?.file_name()?.to_str().map(str::to_string));
    known(devices, named, &drivers.collect::<Vec<_>>())
}

fn known(devices: &[PathBuf], named: Option<&str>, drivers: &[Option<String>]) -> bool {
    let kernel = |d: &Option<String>| d.as_ref().is_some_and(|d| MEASURED.0.iter().any(|m| d.starts_with(m)));
    let file = |f: &str| Path::new(f).file_name().and_then(|n| n.to_str()).is_some_and(|n| MEASURED.1.iter().any(|m| n.starts_with(m)));
    devices.iter().all(|d| d.starts_with("/dev/dri")) && drivers.iter().all(kernel) && named.is_none_or(|n| n.split(':').all(file))
}

/// The paths a pattern of the shell (* ? [a-z]) stands for, in order.
pub fn paths_like(pattern: &str) -> Vec<PathBuf> {
    let mut found = vec![PathBuf::from("/")];
    for part in pattern.split('/').filter(|p| !p.is_empty()) {
        if !part.contains(['*', '?', '[']) {
            found.iter_mut().for_each(|p| p.push(part));
            continue;
        }
        let mut next = vec![];
        for dir in &found {
            let names = std::fs::read_dir(dir).into_iter().flatten().flatten().filter_map(|e| e.file_name().into_string().ok());
            let mut names: Vec<String> = names.filter(|n| (part.starts_with('.') || !n.starts_with('.')) && like(part.as_bytes(), n.as_bytes())).collect();
            names.sort();
            next.extend(names.iter().map(|n| dir.join(n)));
        }
        found = next;
    }
    found
}

fn like(pattern: &[u8], name: &[u8]) -> bool {
    match (pattern, name) {
        ([], _) => name.is_empty(),
        ([b'*', rest @ ..], _) => (0..=name.len()).any(|i| like(rest, &name[i..])),
        ([b'?', rest @ ..], [_, more @ ..]) => like(rest, more),
        ([b'[', set @ ..], [c, more @ ..]) => match set.iter().skip(1).position(|b| *b == b']') {
            Some(end) => in_set(&set[..end + 1], *c) && like(&set[end + 2..], more),
            None => *c == b'[' && like(set, more),
        },
        ([p, rest @ ..], [c, more @ ..]) => p == c && like(rest, more),
        _ => false,
    }
}

fn in_set(set: &[u8], c: u8) -> bool {
    match set {
        [from, b'-', to, rest @ ..] => (*from..=*to).contains(&c) || in_set(rest, c),
        [one, rest @ ..] => *one == c || in_set(rest, c),
        [] => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn drivers_that_are_measured() {
        let dri = || vec![PathBuf::from("/dev/dri")];
        let with = |more: &str| [dri(), vec![more.into()]].concat();
        let on = |names: &[&str]| names.iter().map(|n| Some(n.to_string())).collect::<Vec<_>>();
        assert!(known(&dri(), None, &on(&["amdgpu"])) && known(&dri(), None, &on(&["i915", "amdgpu"])) && known(&dri(), None, &on(&["msm_dpu"])));
        assert!(known(&[], None, &[]) && known(&dri(), Some("/usr/share/vulkan/icd.d/lvp_icd.x86_64.json"), &on(&["amdgpu"])));
        assert!(
            !known(&dri(), None, &on(&["amdgpu", "nvidia"]))
                && !known(&with("/dev/nvidiactl"), None, &on(&["i915"]))
                && !known(&with("/dev/kgsl-3d0"), None, &[])
        );
        assert!(!known(&dri(), None, &on(&["xe"])) && !known(&dri(), None, &[None]));
        assert!(!known(&dri(), Some("/usr/share/vulkan/icd.d/radeon_icd.json:/etc/vulkan/icd.d/nvidia_icd.json"), &on(&["amdgpu"])));
    }

    #[test]
    fn patterns_as_the_shell_has_them() {
        for (pattern, name, is) in [
            ("nvidia[0-9]*", "nvidia0", true),
            ("nvidia[0-9]*", "nvidia12", true),
            ("nvidia[0-9]*", "nvidiactl", false),
            ("a?c", "abc", true),
            ("a?c", "ac", false),
            ("*", "", true),
            ("[ab-d]x", "cx", true),
            ("[ab-d]x", "ex", false),
            ("a[", "a[", true),
        ] {
            assert_eq!(like(pattern.as_bytes(), name.as_bytes()), is, "{pattern} {name}");
        }
        assert_eq!(paths_like("/dev/nul[l]"), [PathBuf::from("/dev/null")]);
        assert!(paths_like("/dev/no-such-*").is_empty());
    }
}

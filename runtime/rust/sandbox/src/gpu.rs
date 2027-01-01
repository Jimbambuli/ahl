//! The graphics cards and the device files of their drivers.

use base::env;
use std::path::{Path, PathBuf};

/// The card of the render servers begun here, by its id; none: whatever the drivers find, as on a machine with one. The world's is the desktop's
/// (ahl world), an app's the one its user chose (ahl.Cards).
pub const CARD: &str = "AHL_GPU_CARD";
/// The desktop composes on another card than CARD: it takes the buffers of windows only in memory both reach.
pub const SHOWN_ELSEWHERE: &str = "AHL_GPU_SHOWN_ELSEWHERE";
/// The name of NVIDIA's own driver in the kernel (nouveau: Mesa's).
const NVIDIA: &str = "nvidia";

/// A card that draws, by the kernel: one with a render node.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Card {
    /// VENDOR:DEVICE@SLOT of a PCI card, else its device's name
    pub id: String,
    /// its directory below /sys/devices
    device: PathBuf,
    /// the kernel's driver
    pub driver: Option<String>,
    /// the one the firmware began with
    pub first: bool,
}

pub fn cards() -> Vec<Card> {
    cards_in(Path::new("/sys/class/drm"))
}

fn cards_in(drm: &Path) -> Vec<Card> {
    let mut nodes: Vec<(u32, PathBuf)> = std::fs::read_dir(drm)
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|e| Some((e.file_name().to_str()?.strip_prefix("renderD")?.parse().ok()?, e.path())))
        .collect();
    nodes.sort();
    let mut all: Vec<Card> = vec![];
    for device in nodes.iter().filter_map(|(_, n)| n.join("device").canonicalize().ok()) {
        if all.iter().any(|c| c.device == device) {
            continue;
        }
        let line = |name: &str| std::fs::read_to_string(device.join(name)).map(|l| l.trim().to_string()).ok();
        let slot: String = device.file_name().unwrap_or_default().to_string_lossy().chars().filter(|c| c.is_ascii_graphic()).collect();
        let hex = |name: &str| line(name).and_then(|v| Some(format!("{:04x}", u16::from_str_radix(v.strip_prefix("0x")?, 16).ok()?)));
        let id = match (hex("vendor"), hex("device")) {
            (Some(v), Some(d)) => format!("{v}:{d}@{slot}"),
            _ => slot,
        };
        let driver = device.join("driver").read_link().ok().and_then(|d| Some(d.file_name()?.to_str()?.to_string()));
        all.push(Card { id, first: line("boot_vga").as_deref() == Some("1"), driver, device });
    }
    all
}

/// The card ID names; one in another slot (an external card in another port) if it is the only one of its model.
pub fn find<'a>(all: &'a [Card], id: &str) -> Option<&'a Card> {
    let model = |id: &str| id.split_once('@').map(|(m, _)| m.to_string());
    all.iter().find(|c| c.id == id).or_else(|| {
        let mut same = all.iter().filter(|c| model(id).is_some() && model(&c.id) == model(id));
        same.next().filter(|_| same.next().is_none())
    })
}

/// The card with the device number MAJOR:MINOR.
pub fn by_number<'a>(all: &'a [Card], number: &str) -> Option<&'a Card> {
    let device = Path::new("/sys/dev/char").join(number).join("device").canonicalize().ok()?;
    all.iter().find(|c| c.device == device)
}

/// A card's name; of one in the processor that has none of its own, the processor's (AMD's driver).
#[derive(Debug, PartialEq, Eq)]
pub struct Name {
    pub text: String,
    pub processor: bool,
}

impl std::fmt::Display for Name {
    /// "card NAME" or "processor NAME"
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        write!(f, "{} {}", if self.processor { "processor" } else { "card" }, self.text)
    }
}

/// ... as its maker has it, of what ahl_check vulkan says: "gpu Intel(R) UHD Graphics 630 (CFL GT2) (Intel open-source Mesa driver), Vulkan 1.4".
pub fn name(said: &str) -> Option<Name> {
    let line = said.lines().find_map(|l| l.strip_prefix("gpu "))?;
    // (the driver in brackets, then the chip)
    let (name, _driver) = line.rsplit_once(" (").unwrap_or((line, ""));
    let name = name.split_once(" (").map_or(name, |(n, _)| n);
    let name = ["(R)", "(TM)", "(tm)"].iter().fold(name.to_string(), |n, mark| n.replace(mark, "")).trim().to_string();
    let card = |text: String| Some(Name { text, processor: false });
    // "AMD Ryzen 9 7900X 12-Core Processor", "AMD Ryzen 7 5700G with Radeon Graphics", "AMD Ryzen 7 7840U w/ Radeon 780M Graphics"
    let Some(rest) = name.strip_prefix("AMD ").filter(|r| !r.starts_with("Radeon")) else { return card(name) };
    let (cpu, chip) = [" w/ ", " with "].iter().find_map(|w| rest.split_once(w)).unwrap_or((rest, ""));
    if chip.contains(|c: char| c.is_ascii_digit()) {
        return card(format!("AMD {chip}"));
    }
    let words: Vec<&str> = cpu.split(' ').filter(|w| *w != "Processor" && !w.ends_with("-Core")).collect();
    if chip.is_empty() && words.len() == cpu.split(' ').count() {
        return card(name.clone());
    }
    Some(Name { text: words.join(" "), processor: true })
}

/// What a render server is given.
pub struct Given {
    pub devices: Vec<PathBuf>,
    /// the Vulkan drivers' files (VK_DRIVER_FILES); none: the loader's own search
    pub drivers: Option<String>,
    /// are its system calls measured (filter::render)?
    pub measured: bool,
}

/// ... with the card ID names, else with all; NAMED: the drivers the user names.
pub fn given(id: Option<&str>, named: Option<&str>) -> Given {
    let all = cards();
    // (a single card is given as a machine's always was)
    let card = id.filter(|_| all.len() > 1).and_then(|id| find(&all, id));
    let devices = card.map_or_else(devices, |c| only(c, &all, devices()));
    let used: Vec<&Card> = card.map_or_else(|| all.iter().collect(), |c| vec![c]);
    let kernel: Vec<Option<String>> = used.iter().map(|c| c.driver.clone()).collect();
    let measured = known(&devices, named, &kernel);
    let drivers = named.map(str::to_string).or_else(|| drivers(&kernel, Path::new(WSL).exists()));
    Given { devices, drivers, measured }
}

/// May what draws with the card ID names, else with any, have NVIDIA's own driver?
pub fn nvidia(id: Option<&str>) -> bool {
    let all = cards();
    let own = |c: &Card| c.driver.as_deref() == Some(NVIDIA);
    id.and_then(|id| find(&all, id)).map_or_else(|| all.iter().any(own), own)
}

/// Is there a card of NVIDIA's own driver without its files? Its kernel modules make none: the driver's first user does, with a setuid program, which no sandbox runs.
pub fn without_files() -> bool {
    without_files_in(&cards(), Path::new("/dev"))
}

fn without_files_in(all: &[Card], dev: &Path) -> bool {
    let own = all.iter().filter(|c| c.driver.as_deref() == Some(NVIDIA)).count();
    own > 0 && (!dev.join("nvidiactl").exists() || paths_like(&dev.join("nvidia[0-9]*").to_string_lossy()).len() < own)
}

/// DEVICES without the other cards'. What belongs to none (a display controller that a chip's render node needs) stays.
fn only(card: &Card, all: &[Card], devices: Vec<PathBuf>) -> Vec<PathBuf> {
    let of = |node: &Path| Path::new("/sys/class/drm").join(node.file_name()?).join("device").canonicalize().ok();
    let others = |node: &PathBuf| of(node).is_some_and(|d| d != card.device && all.iter().any(|c| c.device == d));
    let mut mine = vec![];
    for d in devices {
        if d == Path::new("/dev/dri") {
            mine.extend(paths_like("/dev/dri/*[0-9]").into_iter().filter(|n| !others(n)));
        } else if !d.to_string_lossy().starts_with("/dev/nvidia") || card.driver.as_deref() == Some(NVIDIA) {
            mine.push(d);
        }
    }
    // (of two of NVIDIA's cards the other one's file, by the number its driver tells)
    for c in all.iter().filter(|c| *c != card && c.driver.as_deref() == Some(NVIDIA)) {
        let slot = c.device.file_name().unwrap_or_default();
        let told = std::fs::read_to_string(Path::new("/proc/driver/nvidia/gpus").join(slot).join("information")).unwrap_or_default();
        if let Some(n) = told.lines().find_map(|l| l.strip_prefix("Device Minor:")) {
            mine.retain(|d| *d != Path::new(&format!("/dev/nvidia{}", n.trim())));
        }
    }
    mine
}

/// The Vulkan drivers by the kernel's: the start of its name, those of the files. (Mesa's for the processor is in no line: it draws where the card's own cannot)
const VULKAN: [(&str, &[&str]); 12] = [
    ("amdgpu", &["radeon_icd"]),
    ("i915", &["intel_icd", "intel_hasvk_icd"]),
    ("xe", &["intel_icd"]),
    ("nouveau", &["nouveau_icd"]),
    ("nvidia", &["nvidia_icd"]),
    ("msm", &["freedreno_icd"]),
    ("virtio_gpu", &["virtio_icd", "gfxstream_vk_icd"]),
    ("panfrost", &["panfrost_icd"]),
    ("panthor", &["panfrost_icd"]),
    ("v3d", &["broadcom_icd"]),
    ("asahi", &["asahi_icd"]),
    ("powervr", &["powervr_mesa_icd"]),
];
/// Of Windows' cards.
const DZN: &str = "dzn_icd";
/// Where the loader looks in a render server's sandbox, which has no variables of the user.
const DRIVERS: [&str; 5] = ["/etc/xdg", "/etc", "/usr/local/etc", "/usr/local/share", "/usr/share"];

/// The files of the installed drivers without those known to be for other cards than the machine has: the loader loads each and asks it, 50 ms in all, for every
/// process that draws. KERNEL: the cards' drivers; one that is not known here, or no card: none are left out.
fn drivers(kernel: &[Option<String>], wsl: bool) -> Option<String> {
    let files: Vec<PathBuf> = DRIVERS.iter().flat_map(|d| paths_like(&format!("{d}/vulkan/icd.d/*.json"))).collect();
    without_others(&files, kernel, wsl)
}

fn without_others(files: &[PathBuf], kernel: &[Option<String>], wsl: bool) -> Option<String> {
    if kernel.is_empty() || wsl {
        return None;
    }
    let of = |d: &Option<String>| VULKAN.iter().find(|(k, _)| d.as_ref().is_some_and(|d| d.starts_with(k)));
    let wanted: Vec<&&str> = kernel.iter().map(of).collect::<Option<Vec<_>>>()?.into_iter().flat_map(|(_, f)| *f).collect();
    let left_out = |f: &PathBuf| {
        let name = f.file_name().unwrap_or_default().to_string_lossy();
        // (radeon_icd.json, radeon_icd.x86_64.json)
        let is = |stem: &&str| name.split('.').next() == Some(*stem);
        (is(&DZN) || VULKAN.iter().flat_map(|(_, f)| *f).any(is)) && !wanted.iter().any(|w| is(w))
    };
    let left: Vec<&str> = files.iter().filter(|f| !left_out(f)).filter_map(|f| f.to_str()).filter(|f| !f.contains(':')).collect();
    (!left.is_empty()).then(|| left.join(":"))
}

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

/// What NVIDIA's own driver looks for in /sys/module: without nvidia/initstate it takes its kernel module for not loaded and finds no card. All of its modules (firejail and bubblejail
/// do the same), which are there only once they are loaded; none with another driver (nouveau has a name of its own).
pub fn modules() -> Vec<PathBuf> {
    modules_in(Path::new("/sys/module"))
}

fn modules_in(all: &Path) -> Vec<PathBuf> {
    let mut found: Vec<_> =
        std::fs::read_dir(all).into_iter().flatten().flatten().filter(|m| m.file_name().as_encoded_bytes().starts_with(b"nvidia")).map(|m| m.path()).collect();
    found.sort();
    found
}

/// The kernel's drivers, by the start of their names, with whose Vulkan drivers a render server's system calls are measured (filter::RENDER); Mesa's names of these and of the one
/// that draws on the processor.
const MEASURED: ([&str; 3], [&str; 4]) = (["amdgpu", "i915", "msm"], ["radeon_icd", "intel_icd", "freedreno_icd", "lvp_icd"]);

/// Are all cards of such a driver? DEVICES: devices(); NAMED: VK_DRIVER_FILES. No card at all: Mesa draws on the processor.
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

    /// A tree like /sys: the cards as (node, slot, vendor, device, driver, boot_vga).
    fn sys(name: &str, of: &[(&str, &str, &str, &str, &str, &str)]) -> (PathBuf, Vec<Card>) {
        let dir = std::env::temp_dir().join(format!("ahl-gpu-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        for (node, slot, vendor, device, driver, first) in of {
            let (d, n) = (dir.join("devices").join(slot), dir.join("class").join(node));
            std::fs::create_dir_all(&d).unwrap();
            std::fs::create_dir_all(&n).unwrap();
            for (f, v) in [("vendor", vendor), ("device", device), ("boot_vga", first)] {
                if !v.is_empty() {
                    std::fs::write(d.join(f), format!("{v}\n")).unwrap();
                }
            }
            let _ = std::os::unix::fs::symlink(Path::new("/x/drivers").join(driver), d.join("driver"));
            std::os::unix::fs::symlink(&d, n.join("device")).unwrap();
        }
        let cards = cards_in(&dir.join("class"));
        (dir, cards)
    }

    #[test]
    fn cards_and_their_ids() {
        let (dir, all) = sys(
            "two",
            &[
                ("renderD129", "0000:03:00.0", "0x1002", "0x744c", "amdgpu", "0"),
                ("renderD128", "0000:00:02.0", "0x8086", "0x46a6", "i915", "1"),
                ("card0", "0000:00:02.0", "", "", "i915", ""),
                ("renderD130", "3d00000.gpu", "", "", "msm_dpu", ""),
            ],
        );
        std::fs::remove_dir_all(dir).unwrap();
        assert_eq!(all.iter().map(|c| c.id.as_str()).collect::<Vec<_>>(), ["8086:46a6@0000:00:02.0", "1002:744c@0000:03:00.0", "3d00000.gpu"]);
        assert!(all[0].first && !all[1].first && all[1].driver.as_deref() == Some("amdgpu"));
        assert_eq!(find(&all, "1002:744c@0000:03:00.0"), Some(&all[1]));
        assert_eq!(find(&all, "1002:744c@0000:3f:00.0"), Some(&all[1]), "in another port");
        assert_eq!(find(&all, "3d00000.gpu"), Some(&all[2]));
        for gone in ["10de:2684@0000:03:00.0", "4d00000.gpu", ""] {
            assert_eq!(find(&all, gone), None, "{gone}");
        }
        let (dir, twins) = sys(
            "twins",
            &[("renderD128", "0000:01:00.0", "0x1002", "0x744c", "amdgpu", "1"), ("renderD129", "0000:02:00.0", "0x1002", "0x744c", "amdgpu", "0")],
        );
        std::fs::remove_dir_all(dir).unwrap();
        assert_eq!((find(&twins, "1002:744c@0000:02:00.0"), find(&twins, "1002:744c@0000:09:00.0")), (Some(&twins[1]), None));
    }

    #[test]
    fn cards_without_files() {
        let amd = ("renderD128", "0000:03:00.0", "0x1002", "0x744c", "amdgpu", "1");
        let nvidia = ("renderD129", "0000:01:00.0", "0x10de", "0x27b8", "nvidia", "0");
        let second = ("renderD130", "0000:02:00.0", "0x10de", "0x27b8", "nvidia", "0");
        let (dir, mesa) = sys("files-mesa", &[amd, ("renderD131", "0000:04:00.0", "0x10de", "0x2684", "nouveau", "0")]);
        assert!(!without_files_in(&mesa, &dir) && !without_files_in(&[], &dir));
        std::fs::remove_dir_all(dir).unwrap();
        let (dir, one) = sys("files-one", &[amd, nvidia]);
        let (other, two) = sys("files-two", &[nvidia, second]);
        let make = |name: &str| std::fs::write(dir.join(name), "").unwrap();
        assert!(without_files_in(&one, &dir));
        make("nvidiactl");
        make("nvidia-uvm");
        assert!(without_files_in(&one, &dir), "nvidiactl alone");
        make("nvidia0");
        assert!(!without_files_in(&one, &dir) && without_files_in(&two, &dir));
        make("nvidia1");
        assert!(!without_files_in(&two, &dir));
        std::fs::remove_file(dir.join("nvidiactl")).unwrap();
        assert!(without_files_in(&one, &dir));
        std::fs::remove_dir_all(dir).unwrap();
        std::fs::remove_dir_all(other).unwrap();
    }

    #[test]
    fn drivers_of_other_cards_are_left_out() {
        let files: Vec<PathBuf> =
            ["radeon_icd.x86_64", "intel_icd.x86_64", "intel_hasvk_icd.x86_64", "lvp_icd.x86_64", "nvidia_icd", "dzn_icd.x86_64", "my_radeon"]
                .iter()
                .map(|n| format!("/usr/share/vulkan/icd.d/{n}.json").into())
                .collect();
        let left = |kernel: &[Option<&str>], wsl| {
            let all = without_others(&files, &kernel.iter().map(|d| d.map(String::from)).collect::<Vec<_>>(), wsl)?;
            Some(all.split(':').map(|f| f.rsplit('/').next().unwrap().split('.').next().unwrap().to_string()).collect::<Vec<_>>().join(" "))
        };
        assert_eq!(left(&[Some("amdgpu")], false).unwrap(), "radeon_icd lvp_icd my_radeon");
        assert_eq!(left(&[Some("i915"), Some("nvidia")], false).unwrap(), "intel_icd intel_hasvk_icd lvp_icd nvidia_icd my_radeon");
        assert_eq!(left(&[Some("xe")], false).unwrap(), "intel_icd lvp_icd my_radeon");
        for all in [left(&[], false), left(&[Some("amdgpu")], true), left(&[Some("newgpu")], false), left(&[Some("amdgpu"), None], false)] {
            assert_eq!(all, None);
        }
    }

    #[test]
    fn modules_of_nvidia_alone() {
        let dir = std::env::temp_dir().join(format!("ahl-modules-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let load = |names: &[&str]| names.iter().for_each(|n| std::fs::create_dir_all(dir.join(n).join("parameters")).unwrap());
        load(&["amdgpu", "nouveau", "drm", "kvm"]);
        assert!(modules_in(&dir).is_empty() && modules_in(&dir.join("none")).is_empty());
        load(&["nvidia", "nvidia_drm", "nvidia_modeset"]);
        assert_eq!(modules_in(&dir), ["nvidia", "nvidia_drm", "nvidia_modeset"].map(|m| dir.join(m)));
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn names_of_cards() {
        for (said, is) in [
            ("gpu AMD Radeon RX 7900 XT (RADV NAVI31) (radv), Vulkan 1.4\ncpu llvmpipe (LLVM 23.1.6, 256 bits)\n", Some("card AMD Radeon RX 7900 XT")),
            ("gpu Intel(R) UHD Graphics 630 (CFL GT2) (Intel open-source Mesa driver), Vulkan 1.4\n", Some("card Intel UHD Graphics 630")),
            ("gpu NVIDIA GeForce RTX 4070 (NVIDIA), Vulkan 1.4\n", Some("card NVIDIA GeForce RTX 4070")),
            ("gpu AMD Ryzen 9 7900X 12-Core Processor (RADV RAPHAEL_MENDOCINO) (radv), Vulkan 1.4\n", Some("processor Ryzen 9 7900X")),
            ("gpu AMD Ryzen 7 5700G with Radeon Graphics (RADV RENOIR) (radv), Vulkan 1.4\n", Some("processor Ryzen 7 5700G")),
            ("gpu AMD Ryzen 7 7840U w/ Radeon 780M Graphics (RADV PHOENIX) (radv), Vulkan 1.4\n", Some("card AMD Radeon 780M Graphics")),
            ("gpu AMD Custom GPU 0405 (RADV VANGOGH) (radv), Vulkan 1.4\n", Some("card AMD Custom GPU 0405")),
            ("cpu llvmpipe (LLVM 23.1.6, 256 bits)\n", None),
        ] {
            assert_eq!(name(said).map(|n| n.to_string()).as_deref(), is);
        }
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

//! The graphics cards, asked of the machine's Vulkan loader.

#![allow(unsafe_code)]

use ash::vk;
use base::{About, Result};
use std::fmt::Write;
use std::os::unix::ffi::OsStrExt;

/// The loader and what it found; an instance stays to the program's end, as its drivers do.
pub struct Cards {
    _loader: ash::Entry,
    pub instance: ash::Instance,
    pub all: Vec<vk::PhysicalDevice>,
}

struct Card {
    device: vk::PhysicalDevice,
    name: String,
    driver: String,
    version: (u32, u32),
    /// of NVIDIA's own driver, its version
    nvidia: Option<(u32, u32)>,
    /// a driver that draws with the processor
    cpu: bool,
}

impl Cards {
    pub fn find() -> Result<Cards> {
        // SAFETY: the system's Vulkan loader, which has no conditions
        let loader = unsafe { ash::Entry::load() }.about("the Vulkan loader")?;
        let app = vk::ApplicationInfo::default().api_version(vk::API_VERSION_1_2);
        // SAFETY: the structures live during the call
        let instance = unsafe { loader.create_instance(&vk::InstanceCreateInfo::default().application_info(&app), None) }.about("Vulkan")?;
        // SAFETY: a valid instance
        let all = unsafe { instance.enumerate_physical_devices() }.about("the graphics cards")?;
        Ok(Cards { _loader: loader, instance, all })
    }

    fn cards(&self) -> impl Iterator<Item = Card> + '_ {
        self.all.iter().map(|&device| {
            let mut driver = vk::PhysicalDeviceDriverProperties::default();
            let mut both = vk::PhysicalDeviceProperties2::default().push_next(&mut driver);
            // SAFETY: a device of this instance, structures of the types they say
            unsafe { self.instance.get_physical_device_properties2(device, &mut both) };
            let p = both.properties;
            let text = |t: std::result::Result<&std::ffi::CStr, _>| t.map(|t: &std::ffi::CStr| t.to_string_lossy().into_owned()).unwrap_or_default();
            Card {
                device,
                name: text(p.device_name_as_c_str()),
                driver: text(driver.driver_name_as_c_str()),
                version: (vk::api_version_major(p.api_version), vk::api_version_minor(p.api_version)),
                nvidia: (driver.driver_id == vk::DriverId::NVIDIA_PROPRIETARY).then(|| nvidia(p.driver_version)),
                cpu: p.device_type == vk::PhysicalDeviceType::CPU,
            }
        })
    }
}

pub fn told() -> Result<String> {
    let mut told = String::new();
    for c in Cards::find()?.cards() {
        let _ = match c.cpu {
            true => writeln!(told, "cpu {}", c.name),
            false => writeln!(told, "gpu {} ({}), Vulkan {}.{}", c.name, c.driver, c.version.0, c.version.1),
        };
        if let Some((major, minor)) = c.nvidia {
            let _ = writeln!(told, "nvidia {major}.{minor:02}");
        }
    }
    Ok(told)
}

/// NVIDIA has a driverVersion of its own kind: 10 bits, 8, 8 and 6.
fn nvidia(version: u32) -> (u32, u32) {
    (version >> 22, version >> 14 & 0xff)
}

/// What this process has open below /dev, but its standard streams, with every card in use.
pub fn devices() -> Result<String> {
    let cards = Cards::find()?;
    let queue = [vk::DeviceQueueCreateInfo::default().queue_priorities(&[1.0])];
    let mut used = vec![];
    for c in cards.cards().filter(|c| !c.cpu) {
        // SAFETY: a device of this instance; every card has a first queue. (One that cannot be used has its files open as far as it came)
        used.push(unsafe { cards.instance.create_device(c.device, &vk::DeviceCreateInfo::default().queue_create_infos(&queue), None) });
    }
    let mut told = String::new();
    for e in std::fs::read_dir("/proc/self/fd").about("/proc/self/fd")?.flatten() {
        let standard = e.file_name().to_str().and_then(|n| n.parse::<u32>().ok()).is_none_or(|n| n <= 2);
        match std::fs::read_link(e.path()) {
            Ok(file) if !standard && file.as_os_str().as_bytes().starts_with(b"/dev/") => drop(writeln!(told, "device {}", file.display())),
            _ => {}
        }
    }
    drop(used);
    Ok(told)
}

#[cfg(test)]
mod tests {
    #[test]
    fn versions_of_nvidia() {
        for (version, want) in [
            (570 << 22 | 86 << 14 | 16 << 6, (570, 86)),
            (580 << 22 | 196 << 14 | 11 << 6, (580, 196)),
            (550 << 22 | 54 << 14, (550, 54)),
            (565 << 22 | 77 << 14 | 1, (565, 77)),
        ] {
            assert_eq!(super::nvidia(version), want);
        }
    }
}

//! init's property loading, and its client: the world's properties as ahl_property_area takes them, and setting one at run time.

use crate::{exists_line, own_settings};
use base::{env, About, Failed, Result};
use std::collections::HashMap;
use std::hash::{DefaultHasher, Hasher};
use std::io::{Read, Write};
use std::os::unix::net::UnixStream;
use std::path::Path;
use std::time::Duration;

/// Name -> value, and the names in the order they came first.
#[derive(Default)]
pub struct Props {
    names: Vec<String>,
    values: HashMap<String, String>,
}

impl Props {
    pub fn set(&mut self, name: &str, value: impl Into<String>) {
        if self.values.insert(name.into(), value.into()).is_none() {
            self.names.push(name.into());
        }
    }

    /// The value; none where it is empty or not there.
    fn get(&self, name: &str) -> Option<&str> {
        self.values.get(name).map(String::as_str).filter(|v| !v.is_empty())
    }
    fn text(&self, name: &str) -> &str {
        self.get(name).unwrap_or("")
    }

    /// The NAME=VALUE lines of a build.prop, where there is one.
    pub fn load(&mut self, file: &Path) {
        let all = std::fs::read(file).unwrap_or_default();
        for l in String::from_utf8_lossy(&all).lines().filter(|l| !l.starts_with(['#', '='])) {
            if let Some((name, value)) = l.split_once('=') {
                self.set(name, value);
            }
        }
    }

    pub fn lines(&self) -> String {
        self.names.iter().map(|n| format!("{n}={}\n", self.values[n])).collect()
    }

    /// The properties of the device build in init's order (later values win; AHL's fixed values are the product's) and what init and
    /// servicemanager set at run time. content: what else the world is made of than its tree.
    pub fn of_world(device: &Path, tree: &Path, sys: &Path, content: Option<&Path>) -> Result<Props> {
        let mut p = Props::default();
        for f in ["system/build.prop", "system/system_ext/etc/build.prop", "vendor/build.prop", "system/product/etc/build.prop"] {
            p.load(&device.join(f));
        }
        p.load(&tree.join("data/build.prop"));
        p.set("ro.property_service.version", "2");
        p.set("servicemanager.ready", "true");
        for k in ["cpu.abilist", "cpu.abilist32", "cpu.abilist64", "brand", "device", "manufacturer", "model", "name"] {
            let parts = ["product", "odm", "vendor", "system_ext", "system"];
            if let Some(v) = parts.iter().find_map(|part| p.get(&format!("ro.{part}.product.{k}"))).map(String::from) {
                p.set(&format!("ro.product.{k}"), v);
            }
        }
        p.fingerprints(content, &base::parts::lines(tree))?;
        if let Some(l) = p.locale(sys) {
            p.set("persist.sys.locale", l);
        }
        if let Some(z) = time_zone() {
            p.set("persist.sys.timezone", z);
        }
        // the patch levels the KeyMint HAL reports (on a device: the vendor build.prop and the bootloader's bootconfig): the system's
        for k in ["ro.vendor.build.security_patch", "ro.vendor.boot_security_patch"] {
            if p.get(k).is_none() {
                let system = p.text("ro.build.version.security_patch").to_string();
                p.set(k, system);
            }
        }
        p.vendor_api_level();
        // adbd: none in the world, so stopped; running in a debuggable app's sandbox, where the broker serves its JDWP role (ART's adbconnection waits for it)
        p.set("init.svc.adbd", "stopped");
        // A kernel without pressure stall information (Alpine's, unless started with psi=1): lmkd ends when it cannot set its triggers, and ActivityManagerService
        // waits 3 s for it, its lock held, at each change of a process. Without thresholds lmkd sets none and serves
        if std::fs::read("/proc/pressure/memory").is_err() {
            for k in ["partial", "complete"] {
                p.set(&format!("ro.lmk.psi_{k}_stall_ms"), "0");
            }
        }
        // ART Service's work in the background leaves the desktop half of the machine's processors, whatever their number
        let half = std::thread::available_parallelism().map_or(1, |n| (n.get() / 2).max(1));
        p.set("dalvik.vm.background-dex2oat-threads", half.to_string());
        // a CTS test world's adbd: its properties are in the tree's test part, which the package does not have
        if env("AHL_TEST_ADBD").is_some() {
            p.load(&device.join("test/adbd/build.prop"));
        }
        // AHL Settings' «Verbose logs» for the property service until the broker sets ahl.logs
        let verbose = env("AHL_LOGS").is_some_and(|l| l == "verbose") || exists_line(&own_settings(sys), "io.github.jimbambuli.ahl.settings logs verbose");
        p.set("ahl.logs", if verbose { "verbose" } else { "normal" });
        Ok(p)
    }

    pub fn logs(&self) -> &str {
        self.text("ahl.logs")
    }

    /// The world's build number (ro.build.version.incremental and every partition's) from what the world is made of: another content has
    /// other fingerprints, as a device after a system update, which makes the PackageManager take its upgrade path. Each of init's
    /// fingerprints gets it in place of the build's (Build.isBuildConsistent compares the system's with the vendor's).
    fn fingerprints(&mut self, content: Option<&Path>, parts: &[u8]) -> Result<()> {
        let number = match self.get("ro.ahl.build.tree") {
            None => None,
            Some(tree) => {
                let mut h = DefaultHasher::new();
                h.write(tree.as_bytes());
                h.write(parts); // (packages: a part may be newer than the tree says)
                if let Some(f) = content {
                    h.write(&std::fs::read(f).about(f.display())?);
                }
                Some(format!("{:016x}", h.finish()))
            }
        };
        for part in ["", "system.", "vendor.", "product.", "system_ext.", "odm."] {
            let b = format!("ro.{part}build");
            let of = |k: &str| self.text(&format!("{b}.{k}"));
            if of("id").is_empty() {
                continue;
            }
            let own = of("fingerprint").to_string();
            if !own.is_empty() && number.is_none() {
                continue;
            }
            let mut f = match own.is_empty() {
                false => own,
                true => {
                    let n = |k: &str| self.text(&format!("ro.product.{part}{k}"));
                    let version = of("version.release_or_codename");
                    let build = format!("{}/{}:{}/{}", of("id"), of("version.incremental"), of("type"), of("tags"));
                    format!("{}/{}/{}:{version}/{build}", n("brand"), n("name"), n("device"))
                }
            };
            if let Some(number) = &number {
                // BRAND/NAME/DEVICE:RELEASE/ID/INCREMENTAL:TYPE/TAGS
                let mut fields: Vec<String> = f.split('/').map(String::from).collect();
                fields.resize(fields.len().max(5), String::new());
                let rest = fields[4].find(':').map_or("", |i| &fields[4][i..]);
                fields[4] = format!("{number}{rest}");
                f = fields.join("/");
                self.set(&format!("{b}.version.incremental"), number.as_str());
            }
            self.set(&format!("{b}.fingerprint"), f);
        }
        Ok(())
    }

    /// The system's language is the desktop's: LANGUAGE's first entry where LC_ALL, LC_MESSAGES or LANG name a locale, none for C/POSIX. An
    /// earlier run's stays until the broker changes it as a device's user would (ahl.DesktopState).
    fn locale(&self, sys: &Path) -> Option<String> {
        let named = ["LC_ALL", "LC_MESSAGES", "LANG"].iter().find_map(|v| env(v))?;
        let mut tag = posix_tag(named.to_str()?)?;
        let list = env("LANGUAGE").and_then(|l| l.into_string().ok()).unwrap_or_default();
        if let Some(first) = list.split([':', ' ']).find_map(posix_tag) {
            tag = first;
        }
        let kept = std::fs::read_to_string(sys.join("system/ahl_locale")).unwrap_or_default();
        let kept = kept.trim_end_matches('\n');
        Some(if kept.is_empty() { tag } else { kept.into() })
    }

    /// init's ro.vendor.api_level where the vendor build.prop has none: the lower of the board's and the product's first api level, as a vendor
    /// api level; Codec2 reads it.
    fn vendor_api_level(&mut self) {
        if self.get("ro.vendor.api_level").is_some() {
            return;
        }
        let number = |k: &str| self.get(k).and_then(|v| v.parse::<u32>().ok());
        let product = number("ro.product.first_api_level").or(number("ro.build.version.sdk")).map(|l| if l >= 35 { 202404 + (l - 35) * 100 } else { l });
        let first = number("ro.board.first_api_level");
        let board = first.and(number("ro.board.api_level").or(first));
        if let Some(level) = product.into_iter().chain(board).min() {
            self.set("ro.vendor.api_level", level.to_string());
        }
    }
}

fn posix_tag(locale: &str) -> Option<String> {
    let l = locale.split(['.', '@']).next()?;
    (!l.is_empty() && l != "C" && l != "POSIX").then(|| l.replace('_', "-"))
}

/// The system's time zone is the desktop's: an Olson name in TZ, else the zone /etc/localtime links to; none: GMT.
fn time_zone() -> Option<String> {
    // (in TZ a name without a slash may be a POSIX rule, such as CET-1CEST)
    let named = |z: &str| (z.contains('/') && !z.starts_with('/')).then(|| z.to_string());
    let own = env("TZ").and_then(|z| named(z.to_str()?.strip_prefix(':').unwrap_or(z.to_str()?)));
    own.or_else(|| zone_of(&Path::new("/etc/localtime").canonicalize().ok()?))
}

/// The name of a time zone's file: UTC, Japan and others have no slash.
fn zone_of(file: &Path) -> Option<String> {
    let (_, name) = file.to_str()?.split_once("/zoneinfo/")?;
    Some(name.to_string())
}

/// Sets a property as bionic's __system_property_set does (PROP_MSG_SETPROP2).
pub fn set(name: &str, value: &str) -> Result<()> {
    let mut message = 0x0002_0001u32.to_ne_bytes().to_vec();
    for s in [name, value] {
        message.extend((s.len() as u32).to_ne_bytes());
        message.extend(s.as_bytes());
    }
    let mut answer = [0; 4];
    let ask = |answer: &mut [u8]| {
        let mut s = UnixStream::connect("/dev/socket/property_service")?;
        s.set_read_timeout(Some(Duration::from_secs(5)))?;
        s.write_all(&message)?;
        s.read_exact(answer)
    };
    ask(&mut answer).about(name)?;
    match u32::from_ne_bytes(answer) {
        0 => Ok(()),
        e => Err(Failed::new(format!("{name}: the property service's error {e:#x}"))),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn zones() {
        let zone = |f| zone_of(Path::new(f));
        assert_eq!(zone("/usr/share/zoneinfo/Europe/Zurich").as_deref(), Some("Europe/Zurich"));
        assert_eq!(zone("/usr/share/zoneinfo/UTC").as_deref(), Some("UTC"));
        assert_eq!(zone("/etc/localtime"), None);
    }
}

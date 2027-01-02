//! The desktop's buses, each through a filter with the rights of a Flatpak (its own names, the desktop's and the document portal) and the names of
//! data/dbus-names.txt. A helper that speaks to a service of the system bus has a filter of its own with that service alone, the broker's has none
//! of them. One xdg-dbus-proxy serves all.

use crate::{kernel, need, Install, ID};
use base::wait::{until_there, Came};
use base::{env, About, Failed, Result};
use rustix::process::{pidfd_open, pidfd_send_signal, Pid, PidfdFlags, Signal};
use sandbox::bus_socket;
use sandbox::bwrap::Args;
use std::ffi::OsString;
use std::fs::File;
use std::os::fd::OwnedFd;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::time::Duration;

pub struct Filter {
    child: Child,
    process: OwnedFd,
    sockets: Vec<PathBuf>,
}

/// A socket the proxy makes: its name, the bus behind it, what may be said to that.
struct Group {
    name: String,
    system: bool,
    rules: Vec<String>,
}

fn groups(names: &str) -> Vec<Group> {
    let own = format!("org.mpris.MediaPlayer2.{ID}");
    let session = [
        format!("--own={ID}"),
        format!("--own={ID}.*"),
        format!("--own={own}"),
        format!("--own={own}.*"),
        "--call=org.freedesktop.portal.Desktop=*".into(),
        "--call=org.freedesktop.portal.Documents=*".into(),
        "--broadcast=org.freedesktop.portal.Desktop=@/org/freedesktop/portal/*".into(),
    ];
    let group = |name: &str, rules: &[String]| Group { name: name.into(), system: !["session", "location"].contains(&name), rules: rules.to_vec() };
    // the location helper: the location portal alone
    const PORTAL: &str = "org.freedesktop.portal.Desktop";
    let location = [
        format!("--call={PORTAL}=org.freedesktop.portal.Location.*@/org/freedesktop/portal/desktop"),
        format!("--call={PORTAL}=org.freedesktop.portal.Session.Close@/org/freedesktop/portal/desktop/session/*"),
        format!("--broadcast={PORTAL}=@/org/freedesktop/portal/desktop/*"),
    ];
    let mut all = vec![group("session", &session), group("system", &[]), group("location", &location)];
    for (who, name) in names.lines().filter(|l| !l.starts_with('#')).filter_map(|l| l.split_once(' ')) {
        let at = all.iter().position(|g| g.name == who).unwrap_or_else(|| {
            all.push(group(who, &[]));
            all.len() - 1
        });
        // NAME: all of it; NAME call|broadcast RULE: that alone
        all[at].rules.push(match name.trim().splitn(3, ' ').collect::<Vec<_>>()[..] {
            [name, how, rule] => format!("--{how}={name}={rule}"),
            _ => format!("--talk={}", name.trim()),
        });
    }
    all
}

impl Filter {
    /// The sockets are outside/bus/NAME, which nobody but the proxy changes. instance: the world's name among Flatpak's, by which the portals find its pid namespace (world.rs).
    pub fn start(ahl: &Install, instance: &str) -> Result<Filter> {
        let dir = ahl.at.outside.join("bus");
        std::fs::create_dir_all(&dir).about(dir.display())?;
        for old in std::fs::read_dir(&dir).about(dir.display())?.flatten() {
            let _ = std::fs::remove_file(old.path());
        }
        let named = ahl.broker.join("dbus-names");
        let groups = groups(&std::fs::read_to_string(&named).about(named.display())?);
        let run = PathBuf::from(env("XDG_RUNTIME_DIR").unwrap_or_default());
        let mut users = OsString::from("unix:path=");
        users.push(run.join("bus"));
        let session = env("DBUS_SESSION_BUS_ADDRESS").unwrap_or(users);
        let system = env("DBUS_SYSTEM_BUS_ADDRESS").unwrap_or("unix:path=/run/dbus/system_bus_socket".into());

        let mut a = Args::new();
        a.options("--die-with-parent --unshare-ipc --unshare-uts --cap-drop ALL --tmpfs / --dev /dev --proc /proc --ro-bind /usr /usr");
        a.system_dirs();
        a.try_ro("/etc/ld.so.cache", "/etc/ld.so.cache");
        // what the proxy sees: the buses' sockets and DIR
        for socket in [&session, &system].into_iter().filter_map(|b| bus_socket(b)).filter(|s| sandbox::is_socket(s)) {
            a.rw(socket.canonicalize().about(socket.display())?, &socket);
        }
        a.rw(&dir, &dir);
        // By this file in the proxy's root the portals treat the world as a Flatpak: files the user picks come through the document portal, and
        // thread numbers (Realtime: the audio helper's) are translated from the world's pid namespace
        let arch = std::env::consts::ARCH;
        let info = a.data(
            format!("[Application]\nname={ID}\nruntime=runtime/{ID}/{arch}/native\n\n[Instance]\ninstance-id={instance}\n\n[Context]\nshared=network;\n")
                .as_bytes(),
        )?;
        a.add(&[&"--ro-bind-data", &info, &"/.flatpak-info"]);
        let proxy = need::program("xdg-dbus-proxy").ok_or_else(|| Failed::new("xdg-dbus-proxy is not installed"))?;
        a.ro(proxy, "/proxy");
        if let Some(libraries) = env("LD_LIBRARY_PATH") {
            a.set("LD_LIBRARY_PATH", libraries);
        }
        a.add(&[&"/proxy"]);
        for g in &groups {
            a.add(&[if g.system { &system } else { &session }, &dir.join(&g.name), &"--filter"]);
            a.all(g.rules.iter().map(OsString::from));
        }
        let (args, _held) = a.into_list();
        let log = ahl.at.said.join("buses.log");
        let mut c = Command::new("bwrap");
        c.args(args).stdin(Stdio::null()).stdout(Stdio::null()).stderr(File::create(&log).about(log.display())?);
        // (at the session's end the broker still writes)
        let child = kernel::goes_on(&mut c).spawn().about("bwrap")?;
        let process = pidfd_open(Pid::from_child(&child), PidfdFlags::empty()).about("the D-Bus filter")?;
        Ok(Filter { child, process, sockets: groups.iter().map(|g| dir.join(&g.name)).collect() })
    }

    pub fn ready(&self) -> Result<()> {
        for s in &self.sockets {
            if until_there(&[s], Some(&self.process), Duration::from_secs(3)).about(s.display())? != Came::There(0) {
                return Err(Failed::new("the D-Bus filter (xdg-dbus-proxy) did not start"));
            }
        }
        Ok(())
    }
}

impl Drop for Filter {
    fn drop(&mut self) {
        let _ = pidfd_send_signal(&self.process, Signal::KILL);
        let _ = self.child.wait();
        self.sockets.iter().map(Path::new).for_each(|s| drop(std::fs::remove_file(s)));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn each_helper_has_its_service_alone() {
        let all = groups(include_str!("../../../data/dbus-names.txt"));
        let of = |name: &str| all.iter().find(|g| g.name == name).map(|g| g.rules.join(" "));
        assert_eq!(of("bluetooth").unwrap(), "--talk=org.bluez");
        assert_eq!(of("modem").unwrap(), "--talk=org.freedesktop.ModemManager1");
        assert_eq!(of("fprint").unwrap(), "--talk=net.reactivated.Fprint");
        assert_eq!(of("sensors").unwrap(), "--talk=net.hadess.SensorProxy --talk=com.nokia.SensorService");
        let broker = of("system").unwrap();
        assert!(!["bluez", "ModemManager1", "Fprint", "Sensor"].iter().any(|n| broker.contains(n)) && broker.contains("login1"));
        assert_eq!(all.iter().filter(|g| !g.system).count(), 2);
        // of the desktop's on-screen keyboard only whether it is open: no other path of KWin's, nothing set
        let keyboards: Vec<_> = all[0].rules.iter().filter(|r| r.contains("KWin") || r.contains("OSK0")).map(String::as_str).collect();
        const GET: &str = "org.freedesktop.DBus.Properties.Get";
        assert_eq!(
            keyboards,
            [
                format!("--call=sm.puri.OSK0={GET}@/sm/puri/OSK0"),
                "--broadcast=sm.puri.OSK0=org.freedesktop.DBus.Properties.PropertiesChanged@/sm/puri/OSK0".into(),
                format!("--call=org.kde.KWin={GET}@/VirtualKeyboard"),
                "--broadcast=org.kde.KWin=org.kde.kwin.VirtualKeyboard.visibleChanged@/VirtualKeyboard".into(),
            ]
        );
        let location = of("location").unwrap();
        assert!(!location.contains("--talk") && !location.contains("--own") && location.contains("portal.Location.*@"));
    }
}

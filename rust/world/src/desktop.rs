//! What the desktop has, asked at the world's start all at once, and the features Android has of it. A service of the desktop that hangs or still
//! starts does not hold the world up: its last answer then counts, and what it says later counts at the next start.

use crate::events::Child;
use crate::{log, Paths};
use base::{env, About, Result};
use std::ffi::OsString;
use std::fs::File;
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

/// The most a question may take: less than the time limits of the helpers, whose end is no answer.
const LIMIT: Duration = Duration::from_secs(9);
/// How long the world's start waits for the answers from the time they were asked, and where one was never answered before.
const WAIT: Duration = Duration::from_millis(700);
const WAIT_FIRST: Duration = Duration::from_millis(1200);

struct Question {
    name: &'static str,
    asked: Option<Child>,
}

pub struct Desktop {
    questions: Vec<Question>,
    until: Instant,
    /// the answers of this start and of earlier ones
    new: PathBuf,
    known: PathBuf,
}

impl Desktop {
    pub fn ask(p: &Paths, session: &[(&'static str, OsString)]) -> Result<Desktop> {
        let (new, known) = (p.v.join("ask"), p.w.at.sys.join("system/ahl-desktop-has"));
        for d in [&new, &known] {
            std::fs::create_dir_all(d).about(d.display())?;
        }
        let mut d = Desktop { questions: vec![], until: Instant::now() + WAIT, new, known };
        for name in ["sensors", "bluetooth", "fprint", "nfc", "modem", "seat", "camera"] {
            let program = p.w.helper(&format!("ahl_{name}"));
            if !program.exists() {
                // (AHL was built without it: nothing)
                std::fs::write(p.v.join(name), "").about(name)?;
                continue;
            }
            // (those with a sandbox of their own are asked in it)
            let boxed = ["bluetooth", "nfc"].contains(&name);
            let mut c = p.w.command(&if boxed { p.w.helper("ahl") } else { program });
            if boxed {
                c.args(["sandbox", "helper", name]);
            }
            c.envs(session.iter().cloned());
            if ["sensors", "fprint", "modem"].contains(&name) {
                c.envs(sandbox::bus_address(&p.w, name).map(|a| ("DBUS_SYSTEM_BUS_ADDRESS", a)));
            }
            if name == "camera" {
                c.arg("--probe").env_remove("PIPEWIRE_REMOTE").envs(env("AHL_PIPEWIRE").map(|s| ("PIPEWIRE_REMOTE", s)));
            }
            d.start(p, name, c)?;
        }
        // of the portals, one question of the desktop's helper each
        for (name, question) in [("usb-devices", ["usb"].as_slice()), ("print-portal", ["portal", "Print"].as_slice())] {
            let mut c = p.w.command(&p.w.helper("ahl_desktop"));
            c.args(["ask", &LIMIT.as_secs().to_string()]).args(question);
            d.start(p, name, c)?;
        }
        if d.questions.iter().any(|q| !d.known.join(q.name).exists()) {
            d.until += WAIT_FIRST - WAIT;
        }
        Ok(d)
    }

    fn start(&mut self, p: &Paths, name: &'static str, mut c: Command) -> Result<()> {
        let to = File::create(self.new.join(format!("{name}.new"))).about(name)?;
        let log = File::options().append(true).create(true).open(p.v.join(format!("{name}.log"))).about(name)?;
        c.env_remove("LD_PRELOAD").env_remove("LD_LIBRARY_PATH").stdin(Stdio::null()).stdout(to).stderr(log);
        // (one that cannot start has said nothing, as one that fails)
        let asked = Child::start(c, Some(LIMIT)).map_err(|e| log_of(name, &e.text)).ok();
        if asked.is_none() {
            self.answered(name)?;
        }
        self.questions.push(Question { name, asked });
        Ok(())
    }

    pub fn children(&self) -> impl Iterator<Item = &Child> {
        self.questions.iter().filter_map(|q| q.asked.as_ref())
    }

    /// Takes the answers that are there now. An end by its time is none.
    pub fn take(&mut self) -> Result<()> {
        let mut answered = vec![];
        for q in &mut self.questions {
            let Some(end) = q.asked.as_mut().and_then(Child::ended) else { continue };
            q.asked = None;
            // (ahl_desktop ask says itself that there was none in the time)
            if end.in_time && end.status != 124 {
                answered.push(q.name);
            }
        }
        answered.iter().try_for_each(|n| self.answered(n))
    }

    fn answered(&self, name: &str) -> Result<()> {
        let new = self.new.join(format!("{name}.new"));
        let known = self.known.join(format!("{name}.new"));
        std::fs::copy(&new, &known).and_then(|_| std::fs::rename(&known, self.known.join(name))).about(known.display())?;
        std::fs::rename(&new, self.new.join(name)).about(new.display())
    }

    /// Until when the start waits for what is not answered yet; none: nothing is.
    pub fn waiting(&self) -> Option<Instant> {
        self.questions.iter().any(|q| q.asked.is_some()).then_some(self.until)
    }

    /// The answers of this start, in the world's directory by their names.
    pub fn settle(&self, p: &Paths) -> Result<()> {
        let mut late = String::new();
        for q in &self.questions {
            let mut from = self.new.join(q.name);
            if !from.exists() {
                late += &format!(" {}", q.name);
                from = self.known.join(q.name);
            }
            std::fs::write(p.v.join(q.name), std::fs::read(from).unwrap_or_default()).about(q.name)?;
        }
        if !late.is_empty() {
            log(&format!("the desktop did not answer yet:{late} (their last answers count)"));
        }
        Ok(())
    }
}

fn log_of(name: &str, text: &str) {
    log(&format!("{name}: {text}"));
}

/// The features of the world that the desktop decides.
pub fn features(p: &Paths) -> Result<()> {
    let said = |name: &str| std::fs::read_to_string(p.v.join(name)).unwrap_or_default();
    let has = |name: &str, line: &str| said(name).lines().any(|l| l == line);
    // Sensors: those the desktop has now (native/sensors.c) are the world's sensors HAL list and hardware features, else none; later ones are dynamic sensors
    for (kind, feature) in [("light", "light"), ("proximity", "proximity"), ("magnetic_field", "compass")] {
        if has("sensors", kind) {
            p.feature(&format!("android.hardware.sensor.{feature}"), &[&format!("android.hardware.sensor.{feature}")])?;
        }
    }
    // Bluetooth: the adapter is the desktop's (BlueZ); the features bluetooth and bluetooth_le are the product's on every desktop (a named deviation as Wi-Fi's).
    // V/bluetooth tells the broker whether an adapter exists and is powered; later ones need a restart
    // Location: the network provider is AHL Settings' (the desktop's location or a place set by hand, ahl.HostLocation: mode desktop, manual, gps). The GPS feature
    // only with mode gps and a place, or mode desktop on a satellite receiver (never with manual, so the two places never differ); a change of the mode is there
    // with the next start
    let place = std::fs::read_to_string(p.w.at.sys.join("system/ahl-location")).unwrap_or_default();
    let line = |start: &str| place.lines().any(|l| l.starts_with(start));
    let is = |whole: &str| place.lines().any(|l| l == whole);
    if (is("mode gps") && line("lat ") && line("lon ")) || (!line("mode ") && is("gnss 1")) {
        p.feature("android.hardware.location.gps", &["android.hardware.location", "android.hardware.location.gps"])?;
    }
    // Fingerprint: with a fprintd device now the world has the feature and AHL's fingerprint HAL, else none, as a device without a reader; a reader that comes later
    // is there with the next start
    if has("fprint", "fingerprint") {
        p.feature("android.hardware.fingerprint", &["android.hardware.fingerprint"])?;
    }
    // NFC: with a contactless smart card reader of pcscd's now the world has NFC, its app and AHL's NFC HAL, else none of it, as a device without NFC; a reader that
    // comes later is there with the next start. No card emulation: none of its features
    let nfc = said("nfc").lines().any(|l| l.starts_with("nfc "));
    if nfc {
        p.feature("android.hardware.nfc", &["android.hardware.nfc", "android.hardware.nfc.any"])?;
    }
    persistent_nfc(p, nfc)?;
    // Cameras: with a PipeWire camera now the world has camera and camera.front, else neither; camera.external and camera.any stay (a later camera is listed at
    // once, the two features need a restart)
    if has("camera", "camera") {
        p.feature("android.hardware.camera", &["android.hardware.camera", "android.hardware.camera.front"])?;
        let to = p.public("product/etc/media_profiles_V1_0.xml");
        let all = std::fs::read_to_string("/vendor/etc/media_profiles_V1_0.xml").unwrap_or_default();
        match recording_profiles(&all, &said("camera")) {
            Some(own) => std::fs::write(&to, own).about(to.display())?,
            None => log("camera: no recording profile in its sizes, all of the product's stay"),
        }
    }
    // Telephony: with a ModemManager modem now the world has the telephony features and AHL's radio HAL (SIM, network, signal, SMS), else none; no calls or mobile
    // data (the data connection is NetworkManager's). A modem that comes later needs a restart. The device's SMS/voice/data abilities are these features, its first
    // API level being 35
    if has("modem", "modem") {
        let telephony = |f: &str| format!("android.hardware.telephony{f}");
        let all = ["", ".radio.access", ".subscription", ".messaging"].map(telephony);
        p.feature("android.hardware.telephony", &all.each_ref().map(String::as_str))?;
    }
    // USB host: with a device of the desktop's USB portal now (a root hub counts) the world has the feature and UsbService, else neither; each device is opened only
    // with the user's yes
    if !said("usb-devices").trim().is_empty() {
        p.feature("android.hardware.usb.host", &["android.hardware.usb.host"])?;
    }
    // Printing: with the desktop's Print portal the world has the feature and PrintManagerService (its dialog and printers are the desktop's), else neither:
    // PrintManager.print() gives no job, as on a device without printing
    if !said("print-portal").trim().is_empty() {
        p.feature("android.software.print", &["android.software.print"])?;
    }
    Ok(())
}

/// Whether the NFC app is persistent follows from the feature as the PackageManager parses it (persistentWhenFeatureAvailable): not from its cache of
/// a world of the other kind.
fn persistent_nfc(p: &Paths, now: bool) -> Result<()> {
    let system = p.w.at.sys.join("system");
    let kept = system.join("ahl_nfc");
    let now = if now { "1" } else { "0" };
    if std::fs::read_to_string(&kept).is_ok_and(|k| k.trim_end() == now) {
        return Ok(());
    }
    for d in std::fs::read_dir(system.join("package_cache")).into_iter().flatten().flatten() {
        for f in std::fs::read_dir(d.path()).into_iter().flatten().flatten() {
            if f.file_name().to_string_lossy().starts_with("NfcNciApex") {
                std::fs::remove_file(f.path()).about(f.path().display())?;
            }
        }
    }
    std::fs::write(&kept, format!("{now}\n")).about(kept.display())
}

/// The product's recording profiles in a size the camera has (CamcorderProfile promises sizes the camera takes), none if there is none;
/// MediaProfiles reads /product first. camera: its answer, sizes as «size WxH».
fn recording_profiles(all: &str, camera: &str) -> Option<String> {
    let has = |size: &str| camera.lines().any(|l| l.strip_prefix("size ").and_then(|s| s.split_whitespace().next()) == Some(size));
    let size = |l: &str| {
        let (_, rest) = l.split_once("width=\"")?;
        let (width, rest) = rest.split_once("\" height=\"")?;
        Some(format!("{width}x{}", rest.split_once('"')?.0))
    };
    let (mut out, mut kept) = (String::new(), 0);
    // the lines of the profile that is open
    let mut profile: Option<(String, bool)> = None;
    for l in all.lines() {
        if l.contains("<EncoderProfile ") {
            profile = Some((String::new(), false));
        }
        let Some((lines, keep)) = &mut profile else {
            out += &format!("{l}\n");
            continue;
        };
        if let Some(s) = size(l) {
            *keep = has(&s);
        }
        *lines += &format!("{l}\n");
        if l.contains("</EncoderProfile>") {
            if *keep {
                out += lines;
                kept += 1;
            }
            profile = None;
        }
    }
    (kept > 0).then_some(out)
}

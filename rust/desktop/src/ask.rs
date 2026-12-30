//! One question to the desktop, for AHL's start: ahl_desktop ask SECONDS QUESTION. What is asked is a fixed list, no way to call anything.
//!   portal NAME...               the portals (org.freedesktop.portal.NAME) the desktop has, a line "NAME VERSION" for each
//!   usb                          the USB devices of the desktop's portal, one id per line
//!   documents                    where the document portal has its files
//!   document ID read|write       the file of a document the user gave AHL (by the file dialog) with that right, by its path in the document portal
//!   scope UNIT DESCRIPTION PID...  these processes in a scope of their own of the user's systemd; done when systemd has taken it on
//!   wakes                        nothing, and no (1) where the user's systemd may not wake the computer: before 254, and where AHL's session has none
//!   alarm UNIT none              no timer whose name begins with UNIT
//!   alarm UNIT SECONDS[,SECONDS] NAME=VALUE... -- COMMAND...
//!                                one timer in their place, which wakes the computer at each of these times (since 1970) and then runs COMMAND
//!   message urgent|normal TITLE TEXT [BUTTON]
//!                                a notification of AHL; urgent: it stays until it is closed. With BUTTON it is a question, done when it is pressed (exit status 10), closed, or
//!                                SECONDS are over, which closes it
//!   look                         how the desktop looks: "dark", "still" (no animations), a line each; only from a portal that runs already
//!   icons                        tells KDE's programs that icons have changed
//! Exit status 0: answered (what the desktop has not is not printed); 1: no, or nobody to ask; 124: no answer in SECONDS (as timeout says it).

use base::bus::zvariant::{OwnedObjectPath, OwnedValue, Value};
use base::bus::{body, Bus, Call, CallError, Event, Rule, Which};
use base::{wait, About, Failed, Result};
use rustix::process::Signal;
use std::collections::HashMap;
use std::ffi::OsString;
use std::io::Write;
use std::os::fd::AsFd;
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::path::PathBuf;
use std::time::{Duration, Instant};

const PORTAL: &str = "org.freedesktop.portal.Desktop";
/// AHL's name for the portals (host::ID).
const ID: &str = "io.github.Jimbambuli.AHL";
const PORTAL_PATH: &str = "/org/freedesktop/portal/desktop";
const DOCUMENTS: &str = "org.freedesktop.portal.Documents";
const SYSTEMD: &str = "org.freedesktop.systemd1";
const NOTIFICATIONS: &str = "org.freedesktop.Notifications";
const NOTIFICATIONS_PATH: &str = "/org/freedesktop/Notifications";
/// How long a service may take to show a notification.
const SHOWS: Duration = Duration::from_secs(5);
/// The exit status for a button that was pressed (host::message).
const PRESSED: u8 = 10;
const LATE: u8 = 124;

fn failed(e: &CallError) -> Failed {
    Failed { status: if *e == CallError::Late { LATE } else { 1 }, text: e.to_string() }
}

pub fn run(args: &[String]) -> Result<()> {
    let usage = || Failed {
        status: 2,
        text: "usage: ask SECONDS portal NAME... | usb | documents | document ID read|write | scope UNIT DESCRIPTION PID... | wakes | \
               alarm UNIT none | alarm UNIT SECONDS[,SECONDS] NAME=VALUE... -- COMMAND... | \
               message urgent|normal TITLE TEXT [BUTTON] | look | icons"
            .into(),
    };
    let args: Vec<&str> = args.iter().map(|a| &**a).collect();
    let [seconds, question, rest @ ..] = &args[..] else { return Err(usage()) };
    let limit = seconds.parse().ok().and_then(|s| Duration::try_from_secs_f64(s).ok()).ok_or_else(usage)?;
    let end = Instant::now() + limit;
    let mut bus = Bus::<usize>::open(Which::Session, limit)?;
    let mut out = std::io::stdout().lock();
    match (*question, rest) {
        ("portal", names @ [_, ..]) => {
            for (name, version) in portals(&mut bus, names, end)? {
                writeln!(out, "{name} {version}").about("the output")?;
            }
            Ok(())
        }
        ("usb", []) => {
            let call = Call::new(PORTAL, PORTAL_PATH, "org.freedesktop.portal.Usb", "EnumerateDevices").within(limit);
            let answer = bus.ask(call, &(HashMap::<&str, Value>::new(),)).and_then(|m| body::<Vec<(String, HashMap<String, OwnedValue>)>>(&m));
            for (id, _) in answer.map_err(|e| failed(&e))? {
                writeln!(out, "{id}").about("the output")?;
            }
            Ok(())
        }
        ("documents", []) => writeln!(out, "{}", documents(&mut bus, limit)?.display()).about("the output"),
        ("document", [id, right @ ("read" | "write")]) => {
            let path = document(&mut bus, id, right, limit)?;
            out.write_all(path.as_os_str().as_bytes()).and_then(|()| out.write_all(b"\n")).about("the output")
        }
        ("scope", [unit, description, pids @ ..]) => {
            let pids = pids.iter().map(|p| p.parse::<u32>().ok()).collect::<Option<Vec<_>>>().filter(|p| !p.is_empty()).ok_or_else(usage)?;
            scope(&mut bus, unit, description, &pids, limit)
        }
        ("wakes", []) => wakes(&mut bus, limit),
        ("alarm", [unit, "none"]) => alarm_ends(&mut bus, unit, "", limit),
        ("alarm", [unit, times, rest @ ..]) => {
            let times = times.split(',').map(|t| t.parse::<u64>().ok()).collect::<Option<Vec<_>>>().ok_or_else(usage)?;
            let split = rest.iter().position(|w| *w == "--").ok_or_else(usage)?;
            let (variables, command) = (&rest[..split], &rest[split + 1..]);
            if !command.first().is_some_and(|c| c.starts_with('/')) {
                return Err(usage());
            }
            alarm(&mut bus, unit, &times, variables, command, limit)
        }
        ("message", [urgent @ ("urgent" | "normal"), title, text, button @ ..]) if button.len() < 2 => {
            message(&mut bus, *urgent == "urgent", title, text, button.first().copied(), end)
        }
        ("look", []) => out.write_all(look(&mut bus, limit)?.as_bytes()).about("the output"),
        ("icons", []) => {
            bus.emit("/KIconLoader", "org.kde.KIconLoader", "iconChanged", &(0i32,)).map_err(|e| failed(&e))?;
            // (it is out when the bus has answered something after it)
            let call = Call::new("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "GetId").within(limit);
            bus.ask(call, &()).map(|_| ()).map_err(|e| failed(&e))
        }
        _ => Err(usage()),
    }
}

const DOCUMENTS_PATH: &str = "/org/freedesktop/portal/documents";

/// A path of the document portal's: bytes with a zero at their end.
fn path_of(mut path: Vec<u8>) -> PathBuf {
    path.truncate(path.iter().position(|b| *b == 0).unwrap_or(path.len()));
    OsString::from_vec(path).into()
}

fn documents(bus: &mut Bus<usize>, limit: Duration) -> Result<PathBuf> {
    let call = Call::new(DOCUMENTS, DOCUMENTS_PATH, DOCUMENTS, "GetMountPoint").within(limit);
    bus.ask(call, &()).and_then(|m| body::<Vec<u8>>(&m)).map(path_of).map_err(|e| failed(&e))
}

/// Of ID nothing but the portal's answer to it is taken: AHL has RIGHT to it, and the name of its file.
fn document(bus: &mut Bus<usize>, id: &str, right: &str, limit: Duration) -> Result<PathBuf> {
    let none = |why: &str| Failed::new(format!("the document {id}: {why}"));
    if id.is_empty() || !id.bytes().all(|b| b.is_ascii_alphanumeric() || b"_-".contains(&b)) {
        return Err(Failed::new("a document's name has letters, digits, _ and -"));
    }
    let call = Call::new(DOCUMENTS, DOCUMENTS_PATH, DOCUMENTS, "Info").within(limit);
    let (path, apps) = bus.ask(call, &(id,)).and_then(|m| body::<(Vec<u8>, HashMap<String, Vec<String>>)>(&m)).map_err(|e| failed(&e))?;
    if !apps.get(ID).is_some_and(|rights| rights.iter().any(|r| r == right)) {
        return Err(none(&format!("not AHL's to {right}")));
    }
    let file = path_of(path);
    let name = file.file_name().ok_or_else(|| none("no file"))?;
    Ok(documents(bus, limit)?.join(id).join(name))
}

fn message(bus: &mut Bus<usize>, urgent: bool, title: &str, text: &str, button: Option<&str>, end: Instant) -> Result<()> {
    const SIGNAL: usize = 0;
    const SERVICE: usize = 1;
    // (who asked ends, or needs no answer any more: a button that does nothing does not stay)
    let stop = base::signals::arrive(&[Signal::TERM, Signal::INT])?;
    base::helper::with_parent()?;
    let call = |method| Call::new(NOTIFICATIONS, NOTIFICATIONS_PATH, NOTIFICATIONS, method).within(SHOWS);
    let has = bus.ask(call("GetCapabilities"), &()).and_then(|m| body::<Vec<String>>(&m)).map_err(|e| Failed::new(e.to_string()))?;
    let button = button.filter(|_| has.iter().any(|c| c == "actions"));
    let text = match has.iter().any(|c| c == "body-markup") {
        true => text.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;"),
        false => text.into(),
    };
    if button.is_some() {
        bus.listen(SIGNAL, &Rule { sender: Some(NOTIFICATIONS), interface: Some(NOTIFICATIONS), ..Rule::default() })?;
        bus.watch(SERVICE, NOTIFICATIONS)?;
    }
    // (no hint desktop-entry: GNOME Shell closes the notifications of an app it knows once the program that sent them has ended)
    let actions: Vec<&str> = button.map(|b| vec!["do", b]).unwrap_or_default();
    let hints = HashMap::from([("urgency", Value::from(if urgent { 2u8 } else { 1u8 }))]);
    let stays = if urgent || button.is_some() { 0i32 } else { -1 };
    let body_ = ("AHL", 0u32, "io.github.Jimbambuli.AHL", title, text, actions, hints, stays);
    let id = bus.ask(call("Notify"), &body_).and_then(|m| body::<u32>(&m)).map_err(|e| Failed::new(e.to_string()))?;
    if button.is_none() {
        return Ok(());
    }
    loop {
        for event in bus.events() {
            match event {
                Event::Signal(SIGNAL, m) => match m.header().member().map(|n| n.as_str()) {
                    Some("ActionInvoked") if body::<(u32, String)>(&m) == Ok((id, "do".into())) => {
                        return Err(Failed { status: PRESSED, text: String::new() });
                    }
                    Some("NotificationClosed") if body::<(u32, u32)>(&m).is_ok_and(|(closed, _)| closed == id) => return Ok(()),
                    _ => {}
                },
                Event::Owner(SERVICE, None) | Event::Closed => return Ok(()),
                _ => {}
            }
        }
        let until = bus.end().map_or(end, |e| e.min(end));
        let ready = wait::any(&[bus.as_fd(), stop.as_fd()], Some(until)).about("waiting")?;
        if ready[1].input || Instant::now() >= end {
            let _ = bus.ask(call("CloseNotification"), &(id,));
            return Ok(());
        }
    }
}

/// Dark, by the portal; still, by whichever of the desktops' settings says so.
fn look(bus: &mut Bus<usize>, limit: Duration) -> Result<String> {
    const LOOK: &str = "org.freedesktop.appearance";
    const GNOME: &str = "org.gnome.desktop.interface";
    const KDE: &str = "org.kde.kdeglobals.KDE";
    let call = Call::new(PORTAL, PORTAL_PATH, "org.freedesktop.portal.Settings", "ReadAll").no_start().within(limit);
    let all =
        bus.ask(call, &([LOOK, GNOME, KDE].as_slice(),)).and_then(|m| body::<HashMap<String, HashMap<String, OwnedValue>>>(&m)).map_err(|e| failed(&e))?;
    let value = |space: &str, key: &str| all.get(space)?.get(key).map(|v| &**v);
    let number = |space, key| value(space, key).and_then(|v| u32::try_from(v).ok());
    let still = number(LOOK, "reduced-motion") == Some(1)
        || value(GNOME, "enable-animations").and_then(|v| bool::try_from(v).ok()) == Some(false)
        || value(KDE, "AnimationDurationFactor").and_then(|v| <&str>::try_from(v).ok()?.parse::<f32>().ok()) == Some(0.0);
    let dark = number(LOOK, "color-scheme") == Some(1);
    Ok([(dark, "dark\n"), (still, "still\n")].into_iter().filter_map(|(is, line)| is.then_some(line)).collect())
}

/// Those of NAMES the desktop's portal has, with their versions, all asked at once.
fn portals<'a>(bus: &mut Bus<usize>, names: &[&'a str], end: Instant) -> Result<Vec<(&'a str, u32)>> {
    let left = || end.saturating_duration_since(Instant::now());
    for (i, name) in names.iter().enumerate() {
        let call = Call::new(PORTAL, PORTAL_PATH, "org.freedesktop.DBus.Properties", "Get").within(left());
        bus.call(i, call, &(format!("org.freedesktop.portal.{name}"), "version"));
    }
    let (mut versions, mut waiting) = (vec![None; names.len()], names.len());
    while waiting > 0 {
        wait::any(&[bus.as_fd()], bus.end()).about("waiting")?;
        for event in bus.events() {
            let Event::Answer(i, answer) = event else { continue };
            waiting -= 1;
            match answer.and_then(|m| body::<OwnedValue>(&m)) {
                Ok(v) => versions[i] = u32::try_from(&*v).ok(),
                // the portal is there and has not this one
                Err(CallError::Refused { name, .. })
                    if !["ServiceUnknown", "NameHasNoOwner", "NoReply", "Spawn.ChildExited"].iter().any(|n| name.ends_with(n)) => {}
                Err(e) => return Err(failed(&e)),
            }
        }
    }
    Ok(names.iter().zip(versions).filter_map(|(n, v)| Some((*n, v?))).collect())
}

fn systemd(method: &'static str, limit: Duration) -> Call<'static> {
    Call::new(SYSTEMD, "/org/freedesktop/systemd1", "org.freedesktop.systemd1.Manager", method).within(limit)
}

/// The user's systemd has the right (pam_systemd gives it since 254), and a clock of the computer can wake it.
fn wakes(bus: &mut Bus<usize>, limit: Duration) -> Result<()> {
    const CAP_WAKE_ALARM: u32 = 35;
    let clocks = std::fs::read_dir("/sys/class/rtc").into_iter().flatten().flatten();
    if !clocks.into_iter().any(|c| c.path().join("wakealarm").exists()) {
        return Err(Failed::new("no clock of this computer can wake it"));
    }
    let call = Call::new("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "GetConnectionUnixProcessID").within(limit);
    let process = bus.ask(call, &(SYSTEMD,)).and_then(|m| body::<u32>(&m)).map_err(|e| failed(&e))?;
    let status = std::fs::read_to_string(format!("/proc/{process}/status")).about("systemd's rights")?;
    let rights = status.lines().find_map(|l| l.strip_prefix("CapEff:")).and_then(|c| u64::from_str_radix(c.trim(), 16).ok());
    match rights.is_some_and(|r| r >> CAP_WAKE_ALARM & 1 == 1) {
        true => Ok(()),
        false => Err(Failed::new("systemd may not wake the computer")),
    }
}

/// Each timer has a name of its own: systemd forgets an ended one only after a while. The new one is there before the old one goes.
fn alarm(bus: &mut Bus<usize>, unit: &str, times: &[u64], variables: &[&str], command: &[&str], limit: Duration) -> Result<()> {
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_micros());
    let (timer, service) = (format!("{unit}{now}.timer"), format!("{unit}{now}.service"));
    const WHAT: &str = "AHL: the next alarm of an Android app";
    let at: Vec<(&str, String)> = times.iter().map(|t| ("OnCalendar", format!("@{t}"))).collect();
    let collect = || ("CollectMode", Value::from("inactive-or-failed"));
    let when = vec![
        ("Description", Value::from(WHAT)),
        ("TimersCalendar", at.into()),
        ("AccuracyUSec", 1_000_000u64.into()),
        ("WakeSystem", true.into()),
        ("RemainAfterElapse", false.into()),
        // (with the session: AHL needs its desktop)
        ("PartOf", vec!["graphical-session.target"].into()),
        collect(),
    ];
    // KillMode: what AHL starts goes on, in a scope of its own
    let what = vec![
        ("Description", Value::from(WHAT)),
        ("Type", "oneshot".into()),
        ("KillMode", "process".into()),
        ("Environment", variables.to_vec().into()),
        ("ExecStart", vec![(command[0], command.to_vec(), false)].into()),
        collect(),
    ];
    let start = systemd("StartTransientUnit", limit);
    bus.ask(start, &(&timer, "replace", when, vec![(&service, what)])).and_then(|m| body::<OwnedObjectPath>(&m)).map_err(|e| failed(&e))?;
    // (that it was taken on is not that it runs: the kernel may refuse the clock)
    let end = Instant::now() + limit;
    loop {
        match timers(bus, &timer, limit)?.first() {
            Some((_, state)) if state == "active" => break,
            Some((_, state)) if state != "failed" && Instant::now() < end => std::thread::sleep(Duration::from_millis(10)),
            _ => return Err(Failed::new("systemd's timer does not run")),
        }
    }
    alarm_ends(bus, unit, &timer, limit)
}

/// ... but BUT, which is the one that holds
fn alarm_ends(bus: &mut Bus<usize>, unit: &str, but: &str, limit: Duration) -> Result<()> {
    for (name, _) in timers(bus, &format!("{unit}*.timer"), limit)? {
        if name != but {
            bus.ask(systemd("StopUnit", limit), &(&name, "replace")).map_err(|e| failed(&e))?;
        }
    }
    Ok(())
}

/// The units of these names that systemd has, and their state.
fn timers(bus: &mut Bus<usize>, pattern: &str, limit: Duration) -> Result<Vec<(String, String)>> {
    type Unit = (String, String, String, String, String, String, OwnedObjectPath, u32, String, OwnedObjectPath);
    let all = bus.ask(systemd("ListUnitsByPatterns", limit), &(Vec::<&str>::new(), vec![pattern])).and_then(|m| body::<Vec<Unit>>(&m));
    Ok(all.map_err(|e| failed(&e))?.into_iter().map(|u| (u.0, u.3)).collect())
}

fn scope(bus: &mut Bus<usize>, unit: &str, description: &str, pids: &[u32], limit: Duration) -> Result<()> {
    // (a scope has OOMPolicy since systemd 253)
    let mut last = Failed::new("");
    for oom in [true, false] {
        let mut properties = vec![("PIDs", Value::from(pids.to_vec())), ("Description", description.into()), ("Slice", "app.slice".into())];
        properties.extend([("CollectMode", "inactive-or-failed".into()), ("Delegate", true.into())]);
        if oom {
            properties.push(("OOMPolicy", "continue".into()));
        }
        match bus
            .ask(systemd("StartTransientUnit", limit), &(unit, "fail", properties, Vec::<(&str, Vec<(&str, Value)>)>::new()))
            .and_then(|m| body::<OwnedObjectPath>(&m))
        {
            Ok(_) => return Ok(()),
            Err(e @ CallError::Refused { .. }) => last = failed(&e),
            Err(e) => return Err(failed(&e)),
        }
    }
    Err(last)
}

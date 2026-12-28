//! One question to the desktop, for AHL's start: ahl_desktop ask SECONDS QUESTION. What is asked is a fixed list, no way to call anything.
//!   portal NAME...               the portals (org.freedesktop.portal.NAME) the desktop has, a line "NAME VERSION" for each
//!   usb                          the USB devices of the desktop's portal, one id per line
//!   documents                    where the document portal has its files
//!   scope UNIT DESCRIPTION PID...  these processes in a scope of their own of the user's systemd; done when systemd has taken it on
//!   notify TEXT                  a notification of AHL
//!   icons                        tells KDE's programs that icons have changed
//! Exit status 0: answered (what the desktop has not is not printed); 1: no, or nobody to ask; 124: no answer in SECONDS (as timeout says it).

use base::bus::zvariant::{OwnedObjectPath, OwnedValue, Value};
use base::bus::{body, Bus, Call, CallError, Event, Which};
use base::{wait, About, Failed, Result};
use std::collections::HashMap;
use std::ffi::OsString;
use std::io::Write;
use std::os::fd::AsFd;
use std::os::unix::ffi::OsStringExt;
use std::time::{Duration, Instant};

const PORTAL: &str = "org.freedesktop.portal.Desktop";
const PORTAL_PATH: &str = "/org/freedesktop/portal/desktop";
const DOCUMENTS: &str = "org.freedesktop.portal.Documents";
const SYSTEMD: &str = "org.freedesktop.systemd1";
const NOTIFICATIONS: &str = "org.freedesktop.Notifications";
const LATE: u8 = 124;

fn failed(e: &CallError) -> Failed {
    Failed { status: if *e == CallError::Late { LATE } else { 1 }, text: e.to_string() }
}

pub fn run(args: &[String]) -> Result<()> {
    let usage =
        || Failed { status: 2, text: "usage: ask SECONDS portal NAME... | usb | documents | scope UNIT DESCRIPTION PID... | notify TEXT | icons".into() };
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
        ("documents", []) => {
            let call = Call::new(DOCUMENTS, "/org/freedesktop/portal/documents", DOCUMENTS, "GetMountPoint").within(limit);
            let mut path = bus.ask(call, &()).and_then(|m| body::<Vec<u8>>(&m)).map_err(|e| failed(&e))?;
            path.truncate(path.iter().position(|b| *b == 0).unwrap_or(path.len()));
            writeln!(out, "{}", std::path::Path::new(&OsString::from_vec(path)).display()).about("the output")
        }
        ("scope", [unit, description, pids @ ..]) => {
            let pids = pids.iter().map(|p| p.parse::<u32>().ok()).collect::<Option<Vec<_>>>().filter(|p| !p.is_empty()).ok_or_else(usage)?;
            scope(&mut bus, unit, description, &pids, limit)
        }
        ("notify", [text]) => {
            let call = Call::new(NOTIFICATIONS, "/org/freedesktop/Notifications", NOTIFICATIONS, "Notify").within(limit);
            // (the text is no markup)
            let text = text.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;");
            let body = ("AHL", 0u32, "io.github.Jimbambuli.AHL", "AHL", text, Vec::<&str>::new(), HashMap::<&str, Value>::new(), -1i32);
            bus.ask(call, &body).map(|_| ()).map_err(|e| failed(&e))
        }
        ("icons", []) => {
            bus.emit("/KIconLoader", "org.kde.KIconLoader", "iconChanged", &(0i32,)).map_err(|e| failed(&e))?;
            // (it is out when the bus has answered something after it)
            let call = Call::new("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "GetId").within(limit);
            bus.ask(call, &()).map(|_| ()).map_err(|e| failed(&e))
        }
        _ => Err(usage()),
    }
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

fn scope(bus: &mut Bus<usize>, unit: &str, description: &str, pids: &[u32], limit: Duration) -> Result<()> {
    // (a scope has OOMPolicy since systemd 253)
    let mut last = Failed::new("");
    for oom in [true, false] {
        let mut properties = vec![("PIDs", Value::from(pids.to_vec())), ("Description", description.into()), ("Slice", "app.slice".into())];
        properties.extend([("CollectMode", "inactive-or-failed".into()), ("Delegate", true.into())]);
        if oom {
            properties.push(("OOMPolicy", "continue".into()));
        }
        let call = Call::new(SYSTEMD, "/org/freedesktop/systemd1", "org.freedesktop.systemd1.Manager", "StartTransientUnit").within(limit);
        match bus.ask(call, &(unit, "fail", properties, Vec::<(&str, Vec<(&str, Value)>)>::new())).and_then(|m| body::<OwnedObjectPath>(&m)) {
            Ok(_) => return Ok(()),
            Err(e @ CallError::Refused { .. }) => last = failed(&e),
            Err(e) => return Err(failed(&e)),
        }
    }
    Err(last)
}

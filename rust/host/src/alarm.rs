//! The computer wakes for an alarm clock of an Android app: a timer of the user's systemd, which has that right where AHL has none. The broker
//! (ahl.DesktopAlarm) says in a directory of its own, run/alarm, when the next one is (at: milliseconds since 1970; no file: none); what the timer
//! runs is written here, as in autostart. The timer stays when AHL ends: a while before the alarm it starts AHL again where it does not run.

use crate::world::session_variable;
use crate::{Install, ID};
use base::dir::Dir;
use base::{About, Failed, Result};
use std::path::Path;
use std::process::{Child, Stdio};
use std::time::{SystemTime, UNIX_EPOCH};

/// How long before the alarm, in seconds: a start of AHL, after which the clock app sets its alarm again.
const BEFORE: u64 = 60;

pub struct Alarm<'a> {
    ahl: &'a Install,
    /// the broker's: at, and in set what holds now
    asked: Dir,
    holds: Option<u64>,
    known: bool,
}

/// Can the computer be woken? Answered beside the start.
pub fn ask(ahl: &Install) -> Option<Child> {
    // (one with a data directory of its own has no entries on the desktop either)
    (!ahl.named).then(|| ahl.ask(1, &["wakes"]).stdout(Stdio::null()).spawn().ok()).flatten()
}

impl Alarm<'_> {
    pub fn new(ahl: &Install, wakes: Option<Child>) -> Result<Option<Alarm<'_>>> {
        if !wakes.is_some_and(|mut w| w.wait().is_ok_and(|s| s.success())) {
            return Ok(None);
        }
        let asked = ahl.data()?.own("run", 0o777)?.own("alarm", 0o777)?;
        Ok(Some(Alarm { ahl, asked, holds: None, known: false }))
    }

    pub fn dir(&self) -> &Path {
        &self.asked.path
    }

    /// The timer as the broker wants it.
    pub fn follow(&mut self) -> Result<()> {
        let now = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs());
        let at = self.asked.read("at", 32).and_then(|t| next(&t, now));
        if self.known && at == self.holds {
            return Ok(());
        }
        self.known = false;
        match at {
            Some(at) => set(self.ahl, at)?,
            None => remove(self.ahl)?,
        }
        (self.holds, self.known) = (at, true);
        self.asked.put("set", at.map_or("none".into(), |a| a.to_string()).as_bytes())
    }
}

/// The alarm's second, of what the broker wrote; none: it is past, or no time.
fn next(written: &[u8], now: u64) -> Option<u64> {
    let at = std::str::from_utf8(written).ok()?.trim_ascii_end().parse::<u64>().ok()? / 1000;
    (at > now && at < 100_000_000_000).then_some(at)
}

fn unit() -> String {
    format!("app-{ID}-alarm-")
}

fn set(ahl: &Install, at: u64) -> Result<()> {
    // (also at the alarm itself: the computer may have gone to sleep again)
    let mut c = ahl.ask(5, &["alarm", &unit(), &format!("{},{at}", at - BEFORE)]);
    // the session's, which its systemd need not know. AHL's own are of this run
    for (name, value) in std::env::vars_os() {
        if name.to_str().is_some_and(|n| session_variable(n) && !n.starts_with("AHL_") && n != "LD_LIBRARY_PATH") {
            let mut both = name;
            both.push("=");
            both.push(value);
            c.arg(both);
        }
    }
    c.arg("--").arg(&ahl.command).arg("boot");
    done(c.stdout(Stdio::null()).status().about("ahl_desktop")?, "set")
}

/// No timer of AHL's, whoever set it.
pub fn remove(ahl: &Install) -> Result<()> {
    done(ahl.ask(5, &["alarm", &unit(), "none"]).stdout(Stdio::null()).status().about("ahl_desktop")?, "removed")
}

fn done(status: std::process::ExitStatus, what: &str) -> Result<()> {
    status.success().then_some(()).ok_or_else(|| Failed::new(format!("the timer that wakes the computer for an alarm is not {what}")))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_the_broker_writes() {
        assert_eq!(next(b"1700000060500\n", 1_700_000_000), Some(1_700_000_060));
        assert_eq!(next(b"1700000000999", 1_700_000_000), None); // now
        for no in [&b""[..], b"x", b"-5", b"1700000060500 1", b"99999999999999999999", b"9999999999999999999", b"\xff"] {
            assert_eq!(next(no, 1), None);
        }
    }
}

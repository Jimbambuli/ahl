//! What AHL tells its user, and asks: notifications of the desktop, in its language. Every text is on the standard error too, and the last one in outside/log/message.log.

use crate::need::Lack;
use crate::texts::{self, with};
use crate::{window, Install};
use std::path::Path;
use std::process::{Command, Stdio};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Answer {
    /// its button was pressed
    Pressed,
    /// it was closed, nobody answered in time, or it has no button
    No,
}

/// How long a question waits: then its answer is no.
const QUESTION_S: u32 = 600;
/// Longer than any work that can be cancelled: its end takes the button away.
const WORK_S: u32 = 86400;
/// A notification without a button is not waited for.
const SHOWN_S: u32 = 5;
/// ahl_desktop's exit status for a button that was pressed (desktop/src/ask.rs)
pub const PRESSED: i32 = 10;

#[derive(Debug, PartialEq, Eq, Clone)]
pub struct Message {
    title: String,
    text: String,
    button: Option<&'static str>,
    /// what was asked for did not happen: it stays until it is closed
    failed: bool,
}

impl Message {
    /// Something to know.
    pub fn note(text: &str) -> Message {
        Message { title: "AHL".into(), text: text.into(), button: None, failed: false }
    }

    pub fn failed(text: &str) -> Message {
        Message { title: texts::of_desktop().failed.into(), text: text.into(), button: None, failed: true }
    }

    pub fn removed(file: &Path) -> Message {
        let t = texts::of_desktop();
        Message { title: t.removed.into(), text: with(t.removed_file, &file.to_string_lossy()), button: None, failed: false }
    }

    /// The way to stop WHAT, a backup or a restore; it is there as long as the work.
    pub fn work(what: &str) -> Message {
        let t = texts::of_desktop();
        Message { button: window::possible().then_some(t.cancel), ..Message::note(if what == "restore" { t.restore } else { t.backup }) }
    }

    /// The package's files were replaced below the world that runs.
    pub fn updated() -> Message {
        let t = texts::of_desktop();
        Message::question(t.updated, t.restart_do)
    }

    /// Android ended by itself, and the next world comes without the apps that were open.
    pub fn again() -> Message {
        Message::note(texts::of_desktop().again)
    }

    /// ... and none comes before the user opens an app.
    pub fn off() -> Message {
        Message { failed: true, ..Message::note(texts::of_desktop().off) }
    }

    /// The app the user opened, by its LABEL.
    pub fn not_started(label: &str) -> Message {
        Message::note(&with(texts::of_desktop().not_started, label))
    }

    /// What the system lacks; without a text of its own, or in one of a later AHL, the English one.
    pub fn lack(lack: &Lack) -> Message {
        let t = texts::of_desktop();
        let key = lack.key.as_deref().unwrap_or_default();
        let (key, value) = key.split_once(' ').unwrap_or((key, ""));
        let text = match key {
            "allow" => return Message::question(t.allow, t.allow_do),
            "programs" => t.programs,
            "glibc" => t.glibc,
            "vulkan" => t.vulkan,
            "closed" => t.closed,
            "hidden" => t.hidden,
            "old" => t.old,
            "services" => t.services,
            "userns" => t.userns,
            "fuse" => t.fuse,
            _ => return Message::failed(&lack.text),
        };
        Message::failed(&with(text, value))
    }

    /// (where no window can be nobody presses a button either)
    fn question(text: &str, button: &'static str) -> Message {
        Message { button: window::possible().then_some(button), failed: true, ..Message::note(text) }
    }

    /// The program that shows it, and with a button waits: its exit status is PRESSED then.
    pub fn command(&self, tree: &Path) -> Command {
        let mut c = Command::new(tree.join("own/bin/ahl_desktop"));
        let seconds = match (self.button, self.failed) {
            (None, _) => SHOWN_S,
            (Some(_), true) => QUESTION_S,
            (Some(_), false) => WORK_S,
        };
        c.args(["ask", &seconds.to_string(), "message", if self.failed { "urgent" } else { "normal" }, &self.title, &self.text]).args(self.button);
        c.stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null());
        c
    }

    /// Shows it, also before there is an Install. None: the desktop has no notifications.
    pub fn send(&self, tree: &Path) -> Option<Answer> {
        match self.command(tree).status().ok()?.code()? {
            0 => Some(Answer::No),
            PRESSED => Some(Answer::Pressed),
            _ => None,
        }
    }

    /// Shows it. A failure is seen on a desktop without notifications too, by a mark in AHL's window; its text is in the log.
    pub fn show(&self, ahl: &Install) -> Answer {
        let _ = std::fs::write(ahl.at.said.join("message.log"), format!("{}\n", self.text));
        self.send(&ahl.tree).unwrap_or_else(|| {
            if self.failed {
                window::failed(ahl);
            }
            Answer::No
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_is_missing() {
        let of = |key: Option<&str>| Message::lack(&Lack { key: key.map(str::to_string), text: "in English".into(), status: 1 });
        assert!(of(Some("glibc 2.39")).text.contains("glibc 2.39"));
        assert!(of(Some("userns sudo sysctl -w a=1")).text.ends_with("sudo sysctl -w a=1"));
        assert!(of(Some("services /a b/broker.log")).text.ends_with(" /a b/broker.log"));
        assert_eq!((of(None).text.as_str(), of(Some("later 1")).text.as_str()), ("in English", "in English"));
        assert!(of(Some("allow")).failed && of(None).button.is_none());
    }
}

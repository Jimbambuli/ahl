//! What is to be seen, by what the status file tells: no toolkit here.

use crate::status::{Status, Step};
use crate::texts::{with, Texts};
use std::time::Duration;

#[derive(Clone, PartialEq, Debug)]
pub struct Shown {
    pub title: String,
    pub step: String,
    /// how much of the phase is done, 0 to 1
    pub share: f64,
    pub detail: String,
    pub buttons: Buttons,
}

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Buttons {
    None,
    /// ends what goes on
    Cancel,
    /// a message: to be closed
    Close,
    /// a message with something to do about it, by this name
    Do(&'static str),
}

impl Shown {
    /// The end of the start: it shows no progress and does not move.
    pub fn message(&self) -> bool {
        matches!(self.buttons, Buttons::Close | Buttons::Do(_))
    }
}

/// Which steps count; a message is the last thing shown.
#[derive(PartialEq)]
enum Phase {
    World,
    App,
    Message,
}

pub struct Screen {
    texts: Texts,
    phase: Phase,
    pub shown: Shown,
    /// how long it stays with nothing new
    pub stays: Duration,
}

/// What a line leads to.
#[derive(PartialEq, Debug)]
pub enum Then {
    GoesOn,
    Ends,
}

const LONG: Duration = Duration::from_secs(600);
/// A start that failed: the terminal and the log have the text too.
const SHORT: Duration = Duration::from_secs(60);

impl Screen {
    pub fn new(texts: Texts) -> Screen {
        let shown = Shown { title: texts.start.into(), step: String::new(), share: 0.0, detail: String::new(), buttons: Buttons::None };
        Screen { texts, phase: Phase::World, shown, stays: LONG }
    }

    pub fn tell(&mut self, status: Status) -> Then {
        let t = self.texts;
        match (status, &self.phase) {
            (_, Phase::Message) => {}
            (Status::Done, _) => return Then::Ends,
            (Status::Error(text), _) => self.message(t.failed, text, Buttons::Close, SHORT),
            (Status::Need { key, value }, _) => self.need(&key, &value),
            (Status::Removed(file), _) => self.message(t.removed, with(t.removed_file, &file), Buttons::Close, LONG),
            (Status::Backup, _) => self.work(t.backup),
            (Status::Restore, _) => self.work(t.restore),
            (Status::Percent(n), _) => self.shown.share = f64::from(n) / 100.0,
            (Status::First, _) => self.shown.detail = t.first.into(),
            (Status::Start, _) => self.step(Step { at: 1, of: 1, name: "broker".into() }),
            (Status::App(label), _) => {
                self.phase = Phase::App;
                self.shown.title = with(t.starting, &label);
                self.shown.share = 0.0;
            }
            (Status::Services(step), Phase::World) | (Status::AppStep(step), Phase::App) => self.step(step),
            (Status::Serves, Phase::World) => {
                self.shown.title = t.app.into();
                self.shown.step.clear();
                self.shown.share = 1.0;
            }
            // (the world's rest while the app starts already, or an app's step before its name)
            (Status::Services(_) | Status::Serves, Phase::App) | (Status::AppStep(_), Phase::World) => {}
        }
        Then::GoesOn
    }

    /// The bar never goes back: steps run beside each other.
    fn step(&mut self, step: Step) {
        let share = f64::from(step.at.saturating_sub(1)) / f64::from(step.of.max(1));
        if share >= self.shown.share {
            self.shown.share = share;
            self.shown.step = step.name;
        }
    }

    fn work(&mut self, title: &str) {
        self.shown.title = title.into();
        self.shown.buttons = Buttons::Cancel;
    }

    fn message(&mut self, title: &str, text: String, buttons: Buttons, stays: Duration) {
        self.phase = Phase::Message;
        self.stays = stays;
        self.shown = Shown { title: title.into(), detail: text, buttons, ..self.shown.clone() };
    }

    fn need(&mut self, key: &str, value: &str) {
        let t = self.texts;
        let (text, button) = match key {
            "allow" => (t.allow, Some(t.allow_do)),
            "updated" => (t.updated, Some(t.restart_do)),
            "programs" => (t.programs, None),
            "glibc" => (t.glibc, None),
            "vulkan" => (t.vulkan, None),
            "closed" => (t.closed, None),
            "userns" => (t.userns, None),
            "fuse" => (t.fuse, None),
            // (a newer AHL's: better than nothing)
            _ => return self.message(t.failed, format!("{key} {value}").trim_end().into(), Buttons::Close, LONG),
        };
        match button {
            Some(name) => self.message("", with(text, value), Buttons::Do(name), LONG),
            None => self.message(t.failed, with(text, value), Buttons::Close, LONG),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn after(lines: &[&str]) -> Screen {
        let mut s = Screen::new(crate::texts::of("C", ""));
        for l in lines {
            assert_eq!(s.tell(Status::read(l).unwrap()), Then::GoesOn, "{l}");
        }
        s
    }

    #[test]
    fn a_start() {
        let s = after(&["start", "services 1 4 a", "services 3 4 c", "services 2 4 b"]).shown;
        assert_eq!((s.title.as_str(), s.step.as_str(), s.share, s.buttons), ("Starting AHL …", "c", 0.5, Buttons::None));
        let s = after(&["services 3 4 c", "appstep 3 3 process", "app"]).shown;
        assert_eq!((s.title.as_str(), s.step.as_str(), s.share), ("Opening the app …", "", 1.0));
        let mut s = after(&["app", "app Hello", "app", "services 4 4 d", "appstep 2 3 app sandbox"]);
        assert_eq!((s.shown.title.as_str(), s.shown.step.as_str()), ("Starting Hello …", "app sandbox"));
        assert!((s.shown.share - 1.0 / 3.0).abs() < 1e-9 && !s.shown.message());
        assert_eq!(s.tell(Status::Done), Then::Ends);
    }

    #[test]
    fn a_message_is_the_last() {
        let s = after(&["start", "error it did not", "done", "app Hello", "need allow"]);
        assert_eq!((s.shown.title.as_str(), s.shown.detail.as_str(), s.shown.buttons), ("AHL could not start", "it did not", Buttons::Close));
        assert!(s.shown.message() && s.stays == SHORT);
        let s = after(&["backup", "percent 40", "error full"]).shown;
        assert_eq!((s.buttons, s.share), (Buttons::Close, 0.4)); // (nothing to cancel any more)
        let s = after(&["need allow"]).shown;
        assert_eq!((s.title.as_str(), s.buttons), ("", Buttons::Do("Allow")));
        assert!(after(&["need glibc 2.39"]).shown.detail.contains("glibc 2.39 or newer"));
        assert_eq!(after(&["need x y"]).shown.detail, "x y");
        assert_eq!(after(&["removed /a b"]).shown.detail, "You can now delete the file: /a b");
    }

    #[test]
    fn work() {
        let s = after(&["restore", "percent 7"]).shown;
        assert_eq!((s.title.as_str(), s.share, s.buttons), ("Restoring apps and data …", 0.07, Buttons::Cancel));
    }
}

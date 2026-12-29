//! The file `updates` in outside/, which the world only reads, for AHL Settings (ahl.AppConfig: updates), KEY VALUE a line: state (State; system: a package, which the system updates),
//! why net|signature|older|write|space|gnupg, checked (the last look that got an answer, in seconds), loaded and size (bytes of the differences), file (AHL's),
//! old (the previous one), self (the file this is about).

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum State {
    Idle,
    Checking,
    Current,
    Found,
    Loading,
    Ready,
    System,
    Failed(Why),
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Why {
    Net,
    Signature,
    Older,
    Write,
    Space,
    Gnupg,
}

impl State {
    fn words(self) -> (&'static str, &'static str) {
        match self {
            State::Idle => ("idle", ""),
            State::Checking => ("checking", ""),
            State::Current => ("current", ""),
            State::Found => ("found", ""),
            State::Loading => ("loading", ""),
            State::Ready => ("ready", ""),
            State::System => ("system", ""),
            State::Failed(why) => {
                let why = match why {
                    Why::Net => "net",
                    Why::Signature => "signature",
                    Why::Older => "older",
                    Why::Write => "write",
                    Why::Space => "space",
                    Why::Gnupg => "gnupg",
                };
                ("failed", why)
            }
        }
    }
}

/// What the file says; written by one process at a time (lib.rs).
pub struct Told {
    at: PathBuf,
    all: BTreeMap<String, String>,
}

impl Told {
    pub fn read(home: &Path) -> Told {
        let at = home.join("updates");
        let text = std::fs::read(&at).unwrap_or_default();
        let all = String::from_utf8_lossy(&text).lines().filter_map(|l| l.split_once(' ')).map(|(k, v)| (k.into(), v.into())).collect();
        Told { at, all }
    }

    pub fn is(&self, state: State) -> bool {
        self.get("state") == Some(state.words().0)
    }

    pub fn get(&self, key: &str) -> Option<&str> {
        self.all.get(key).map(String::as_str)
    }

    pub fn put(&mut self, key: &str, value: impl ToString) {
        self.all.insert(key.into(), value.to_string());
    }

    /// The amounts of a load are over.
    pub fn no_amounts(&mut self) {
        self.all.remove("loaded");
        self.all.remove("size");
    }

    pub fn write(&mut self, state: State) {
        let (state, why) = state.words();
        self.put("state", state);
        self.put("why", why);
        let line = |(k, v): (&String, &String)| if v.is_empty() || v.contains('\n') { String::new() } else { format!("{k} {v}\n") };
        let text: String = self.all.iter().map(line).collect();
        let new = self.at.with_extension("new");
        if let Err(e) = std::fs::write(&new, text).and_then(|()| std::fs::rename(&new, &self.at)) {
            println!("{}: {e}", self.at.display());
        }
    }
}

//! AHL's entry in the session's autostart. The world has no way to that directory: a program there runs with all rights of the user. The broker
//! (ahl.Autostart) has a directory of its own, run/autostart, and says by its file there whether the entry is to be; what the entry says is
//! written here.

use crate::{menu, user_dir, Install, ID};
use base::dir::Dir;
use base::{About, Result};
use std::path::{Path, PathBuf};

pub struct Autostart {
    /// the session's entry
    entry: PathBuf,
    /// the broker's
    asked: Dir,
    text: String,
}

/// The session's entry; none: AHL_AUTOSTART is empty or no path.
pub fn entry() -> Option<PathBuf> {
    let dir = std::env::var_os("AHL_AUTOSTART").map_or_else(|| user_dir("XDG_CONFIG_HOME", ".config").join("autostart"), PathBuf::from);
    dir.is_absolute().then(|| dir.join(format!("{ID}.desktop")))
}

impl Autostart {
    /// The broker finds the entry that is there now.
    pub fn new(ahl: &Install) -> Result<Option<Autostart>> {
        let Some(entry) = entry() else { return Ok(None) };
        let asked = ahl.data()?.own("run", 0o777)?.own("autostart", 0o777)?;
        let a = Autostart { text: text(&menu::quoted(&ahl.command.to_string_lossy())), entry, asked };
        match a.entry.symlink_metadata() {
            Ok(_) => a.asked.put(&name(), a.text.as_bytes())?,
            Err(_) => a.asked.remove(name())?,
        }
        Ok(Some(a))
    }

    /// The directory for the broker.
    pub fn dir(&self) -> &Path {
        &self.asked.path
    }

    /// The session's entry as the broker wants it.
    pub fn follow(&self) -> Result<()> {
        // (whether there is a file: what is in it is the world's)
        if self.asked.kind(&name())?.is_none() {
            return match std::fs::remove_file(&self.entry) {
                Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e).about(self.entry.display()),
                _ => Ok(()),
            };
        }
        if std::fs::read(&self.entry).is_ok_and(|t| t == self.text.as_bytes()) {
            return Ok(());
        }
        std::fs::create_dir_all(self.entry.parent().unwrap_or(Path::new("/"))).about(self.entry.display())?;
        std::fs::write(&self.entry, &self.text).about(self.entry.display())
    }
}

fn name() -> String {
    format!("{ID}.desktop")
}

fn text(command: &str) -> String {
    const WHAT: &str = "Android services: your alarms in Android apps, and the apps in the background";
    format!("[Desktop Entry]\nType=Application\nName=AHL\nComment={WHAT}\nExec={command} boot\nNoDisplay=true\nTerminal=false\n")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_broker_says_whether_not_what() {
        let at = std::env::temp_dir().join(format!("ahl-autostart-{}", std::process::id()));
        let (entry, run) = (at.join("config/autostart/x.desktop"), Dir::top(&at.join("run")).unwrap());
        let asked = at.join("run").join(name());
        let a = Autostart { entry: entry.clone(), asked: run, text: text("/usr/bin/ahl") };
        a.follow().unwrap();
        assert!(!entry.exists());
        std::fs::write(&asked, "[Desktop Entry]\nExec=/bin/evil\n").unwrap();
        a.follow().unwrap();
        assert!(std::fs::read_to_string(&entry).unwrap().contains("\nExec=/usr/bin/ahl boot\n"));
        std::fs::remove_file(&asked).unwrap();
        // (a link in its place is a file too, and is not followed)
        std::os::unix::fs::symlink("/etc/passwd", &asked).unwrap();
        a.follow().unwrap();
        assert!(!std::fs::read_to_string(&entry).unwrap().contains("root"));
        std::fs::remove_file(&asked).unwrap();
        a.follow().unwrap();
        assert!(!entry.exists());
        std::fs::remove_dir_all(at).unwrap();
    }
}

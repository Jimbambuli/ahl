//! The menu entries of the apps. The world has no way to the desktop's menu: an entry is a command that runs with all rights of the user. The broker
//! (ahl.DesktopEntries) has a directory of its own of the menu's form, run/menu, and asks there for an entry by writing it, for its end by removing it. What the
//! desktop gets is written here: of the entry asked for the app's name, its icon and the types it opens are taken, each checked; the command is AHL's.

use crate::{menu, png, Install, ID};
use base::dir::Dir;
use base::{About, Result};
use std::collections::{BTreeMap, BTreeSet};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

pub struct Entries {
    /// the desktop's menu
    menu: PathBuf,
    /// the broker's
    asked: Dir,
    /// ... and its applications/, held: another directory in its place is not looked at
    applications: Dir,
    command: String,
    /// the entries asked for as they were seen last
    seen: BTreeMap<String, Seen>,
    /// ... and those of the desktop's menu
    shown: BTreeSet<String>,
}

/// Another file, or another content.
#[derive(PartialEq, Eq, Clone, Copy)]
struct Seen(u64, i64, i64, u64);

const APPLICATIONS: &str = "applications";
const ICONS: &str = "icons/hicolor/256x256/apps";
const LONGEST: u64 = 1 << 18;
const LARGEST_ICON: u64 = 1 << 20;
/// Schemes that are no link of a desktop (ahl.DesktopEntries: NO_LINKS).
const NO_LINKS: [&str; 10] = ["file", "content", "package", "javascript", "data", "about", "blob", "intent", "android-app", "market"];

impl Entries {
    /// The broker finds the entries that are there now, also those an AHL before this one let the world write.
    pub fn new(ahl: &Install) -> Result<Option<Entries>> {
        let Some(menu) = &ahl.menu else { return Ok(None) };
        let run = ahl.data()?.own("run", 0o777)?;
        run.remove("menu")?;
        let asked = run.make("menu", 0o700)?;
        asked.make(ICONS, 0o700)?;
        let applications = asked.make(APPLICATIONS, 0o700)?;
        let _ = std::fs::create_dir_all(menu.join(APPLICATIONS)); // (to be watched)
        let command = menu::quoted(&ahl.command.to_string_lossy());
        let mut entries = Entries { menu: menu.clone(), asked, applications, command, seen: BTreeMap::new(), shown: BTreeSet::new() };
        entries.know()?;
        entries.seen = files(&entries.applications.held());
        Ok(Some(entries))
    }

    /// The broker's directory, and those where it or the user changes something.
    pub fn dir(&self) -> &Path {
        &self.asked.path
    }
    pub fn watched(&self) -> [PathBuf; 2] {
        [self.applications.held(), self.menu.join(APPLICATIONS)]
    }

    /// The broker's directory has what the user made of the desktop's menu since the last look: an entry removed there is gone here, one that came is here.
    fn know(&mut self) -> Result<()> {
        let menu = self.menu.join(APPLICATIONS);
        if std::fs::read_dir(&menu).is_err() {
            return Ok(()); // (nothing can be told)
        }
        let there: BTreeSet<String> = files(&menu).into_keys().collect();
        let asked = files(&self.applications.held());
        for name in self.shown.difference(&there).filter(|n| asked.contains_key(*n)) {
            self.applications.remove(name)?;
        }
        for name in there.difference(&self.shown).filter(|n| !asked.contains_key(*n)) {
            // (a user's own menu editor may have made a link of one)
            if let Ok(text) = std::fs::read(menu.join(name)) {
                self.applications.put(name, &text)?;
            }
        }
        self.shown = there;
        Ok(())
    }

    /// The desktop's menu as the broker wants it.
    pub fn follow(&mut self, ahl: &Install) -> Result<()> {
        self.know()?;
        let now = files(&self.applications.held());
        if now == self.seen {
            return Ok(());
        }
        let mut result = Ok(());
        for name in self.seen.keys().filter(|n| !now.contains_key(*n)) {
            menu::remove(ahl, &self.menu.join(APPLICATIONS).join(name));
            self.shown.remove(name);
        }
        for (name, _) in now.iter().filter(|(n, s)| self.seen.get(*n) != Some(s)) {
            // (one that cannot be written does not hold up the others)
            match self.write(name) {
                Ok(true) => _ = self.shown.insert(name.clone()),
                Ok(false) => {}
                Err(e) => result = result.and(Err(e)),
            }
        }
        self.seen = now;
        menu::changed(ahl);
        result
    }

    /// Whether the desktop has the entry now.
    fn write(&self, name: &str) -> Result<bool> {
        let text = self.applications.read(name, LONGEST).and_then(|t| String::from_utf8(t).ok());
        let key = name.strip_suffix(".desktop").unwrap_or(name);
        let icon = self.asked.read(&format!("{ICONS}/{key}.png"), LARGEST_ICON).and_then(|i| png::icon(&i));
        let entry = text.and_then(|t| entry(key, &t, &self.command, icon.is_some()));
        let Some(entry) = entry else {
            eprintln!("ahl: an entry for the menu that is none: {name}");
            return Ok(false);
        };
        if let Some(icon) = icon {
            replace(&self.menu.join(ICONS).join(format!("{key}.png")), &icon)?;
        }
        replace(&self.menu.join(APPLICATIONS).join(name), entry.as_bytes())?;
        Ok(true)
    }
}

/// At once: a desktop reads it while it is written.
fn replace(file: &Path, content: &[u8]) -> Result<()> {
    std::fs::create_dir_all(file.parent().unwrap_or(Path::new("/"))).about(file.display())?;
    let mut new = file.as_os_str().to_owned();
    new.push(".new");
    std::fs::write(&new, content).and_then(|_| std::fs::rename(&new, file)).about(file.display())
}

/// The entries of apps and shortcuts in DIR, by their names.
fn files(dir: &Path) -> BTreeMap<String, Seen> {
    let all = std::fs::read_dir(dir).into_iter().flatten().flatten().filter_map(|e| Some((e.file_name().into_string().ok()?, e)));
    let is = |n: &str| n.strip_suffix(".desktop").and_then(|k| k.strip_prefix(ID)?.strip_prefix('.')).is_some_and(|k| app(k).is_some());
    let seen = |e: std::fs::DirEntry| e.metadata().ok().map(|m| Seen(m.ino(), m.mtime(), m.mtime_nsec(), m.len()));
    all.filter(|(n, _)| is(n)).filter_map(|(n, e)| Some((n, seen(e)?))).collect()
}

/// The package of an entry's key, PACKAGE or PACKAGE.shortcut.ID, and the shortcut's id.
fn app(key: &str) -> Option<(&str, Option<&str>)> {
    let part = |p: &str| p.starts_with(|c: char| c.is_ascii_alphabetic()) && p.chars().all(|c| c.is_ascii_alphanumeric() || c == '_');
    let package = |p: &str| p.contains('.') && p.split('.').all(part);
    let id = |i: &str| !i.is_empty() && i.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-');
    if key.len() > 200 {
        return None;
    }
    match key.rsplit_once(".shortcut.") {
        Some((p, i)) if package(p) && id(i) => Some((p, Some(i))),
        _ => package(key).then_some((key, None)),
    }
}

/// The desktop's entry FILE (its name without .desktop) for the one the broker asks for; none: it is no entry of an app's. A package may be named as a
/// shortcut is: the package the broker says decides which of the two it is.
fn entry(file: &str, asked: &str, command: &str, icon: bool) -> Option<String> {
    let key = file.strip_prefix(ID)?.strip_prefix('.')?;
    let field = |name: &str| asked.lines().find_map(|l| l.strip_prefix(name)?.strip_prefix('='));
    let (package, shortcut) = if field("X-AHL-Package") == Some(key) { (key, None) } else { app(key)? };
    app(package)?;
    let shown = |v: &str| !v.is_empty() && v.chars().count() <= 500 && !v.chars().any(char::is_control);
    let name = field("Name").filter(|v| shown(v))?;
    let mut lines = vec!["[Desktop Entry]".into(), "Type=Application".into(), format!("Name={name}")];
    // the name in the desktop's language
    let local = asked.lines().find_map(|l| l.strip_prefix("Name[")?.split_once("]="));
    if let Some((language, name)) = local.filter(|(l, v)| (2..=3).contains(&l.len()) && l.bytes().all(|b| b.is_ascii_lowercase()) && shown(v)) {
        lines.push(format!("Name[{language}]={name}"));
    }
    let types: String = field("MimeType").unwrap_or("").split(';').filter(|t| shortcut.is_none() && is_type(t)).take(1000).map(|t| format!("{t};")).collect();
    lines.push(match (shortcut, types.is_empty()) {
        (Some(id), _) => format!("Exec={command} shortcut {package} {id}"),
        (None, true) => format!("Exec={command} start {package}"),
        // (the desktop gives a link or a file with %u)
        (None, false) => format!("Exec={command} --uri %u {package}"),
    });
    if !types.is_empty() {
        lines.push(format!("MimeType={types}"));
    }
    if icon {
        lines.push(format!("Icon={file}"));
    }
    lines.extend(["Terminal=false", "StartupNotify=true", "Categories=Utility;"].map(String::from));
    lines.extend([format!("StartupWMClass={package}"), format!("X-AHL-Package={package}\n")]);
    Some(lines.join("\n"))
}

/// A file's type, or a link's scheme that a desktop has.
fn is_type(t: &str) -> bool {
    let word = |w: &str| {
        w.starts_with(|c: char| c.is_ascii_lowercase() || c.is_ascii_digit())
            && w.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b".+-".contains(&b))
    };
    let Some((kind, name)) = t.split_once('/') else { return false };
    if !word(kind) || !word(name) || t.len() > 200 {
        return false;
    }
    kind != "x-scheme-handler" || (name.starts_with(|c: char| c.is_ascii_lowercase()) && !NO_LINKS.contains(&name))
}

#[cfg(test)]
mod tests {
    use super::*;

    const FILE: &str = "io.github.Jimbambuli.AHL.a.b";
    /// As ahl.DesktopEntries writes it.
    const ASKED: &str =
        "[Desktop Entry]\nType=Application\nName=One\nName[de]=Eins\nExec=/usr/bin/ahl --uri %u a.b\nMimeType=x-scheme-handler/one;text/plain;\n\
        Icon=io.github.Jimbambuli.AHL.a.b\nTerminal=false\nStartupNotify=true\nCategories=Utility;\nStartupWMClass=a.b\nX-AHL-Package=a.b\n";

    #[test]
    fn as_the_broker_writes_it() {
        assert_eq!(entry(FILE, ASKED, "/usr/bin/ahl", true).unwrap(), ASKED);
        let shortcut = entry(&format!("{FILE}.shortcut.x41"), "Name=S\nX-AHL-Package=a.b\nMimeType=text/plain;\n", "ahl", false).unwrap();
        assert!(shortcut.contains("\nExec=ahl shortcut a.b x41\n") && !shortcut.contains("Mime") && !shortcut.contains("Icon"));
        // a package of such a name
        let package = entry(&format!("{FILE}.shortcut.c"), "Name=S\nX-AHL-Package=a.b.shortcut.c\n", "ahl", false).unwrap();
        assert!(package.contains("\nExec=ahl start a.b.shortcut.c\n"));
    }

    #[test]
    fn nothing_of_a_command() {
        let evil = ASKED.replace("Exec=/usr/bin/ahl", "Exec=sh -c evil").replace("text/plain", "text/plain;x/y z;x-scheme-handler/file;../x;*/*")
            + "Exec=evil\nTryExec=evil\n[Desktop Action x]\nExec=evil\nPath=/evil\nDBusActivatable=true\n";
        assert_eq!(entry(FILE, &evil, "/usr/bin/ahl", true).unwrap(), ASKED);
        for name in ["", "x\rExec=evil", "x\u{7f}"] {
            assert!(entry(FILE, &ASKED.replace("Name=One", &format!("Name={name}")), "ahl", true).is_none(), "{name:?}");
        }
        // whose entry it is comes from the file's name
        assert!(!entry(FILE, &ASKED.replace("Package=a.b", "Package=c.d; evil"), "ahl", true).unwrap().contains("evil"));
        for key in ["a", "a.b c", "a.b;c", "a..b", "../a.b", "a.b.shortcut.", "a.b.shortcut.x y", "a.b%u", "1a.b"] {
            assert!(app(key).is_none(), "{key}");
        }
    }

    #[test]
    fn the_menu_follows() {
        let at = std::env::temp_dir().join(format!("ahl-entries-{}", std::process::id()));
        let menu = at.join("share");
        let entry = |n: &str| menu.join(APPLICATIONS).join(format!("{ID}.{n}.desktop"));
        std::fs::create_dir_all(menu.join(APPLICATIONS)).unwrap();
        std::fs::create_dir_all(at.join("home/run")).unwrap();
        std::fs::write(entry("old.app"), "Name=mine\nExec=x\n").unwrap();
        std::fs::write(menu.join(APPLICATIONS).join("other.desktop"), "Exec=other\n").unwrap();
        let ahl = Install {
            tree: at.clone(),
            broker: at.clone(),
            native: at.clone(),
            version: "1".into(),
            at: base::layout::Layout::at(at.join("home"), None),
            named: false,
            kind: crate::Kind::Tree,
            command: "/usr/bin/ahl".into(),
            menu: Some(menu.clone()),
        };
        let mut e = Entries::new(&ahl).unwrap().unwrap();
        // what is there is known, stays as it is, and nothing else is shown to the world
        let asked = |n: &str| e_dir(&at).join(APPLICATIONS).join(format!("{ID}.{n}.desktop"));
        fn e_dir(at: &Path) -> PathBuf {
            at.join("home/run/menu")
        }
        assert!(asked("old.app").exists() && std::fs::read_dir(e_dir(&at).join(APPLICATIONS)).unwrap().count() == 1);
        e.follow(&ahl).unwrap();
        assert_eq!(std::fs::read_to_string(entry("old.app")).unwrap(), "Name=mine\nExec=x\n");
        // a new one; an icon that is a link to a file of the user's is none
        let secret = at.join("secret.png");
        std::fs::write(&secret, png::tests::picture(256, b"")).unwrap();
        std::os::unix::fs::symlink(&secret, e_dir(&at).join(ICONS).join(format!("{ID}.a.b.png"))).unwrap();
        std::fs::write(asked("a.b"), ASKED).unwrap();
        std::os::unix::fs::symlink(entry("old.app"), asked("c.d")).unwrap();
        std::fs::write(e_dir(&at).join(APPLICATIONS).join("evil.desktop"), "Exec=evil\n").unwrap();
        e.follow(&ahl).unwrap();
        assert!(entry("a.b").exists() && !entry("c.d").exists() && !menu.join(APPLICATIONS).join("evil.desktop").exists());
        assert!(!std::fs::read_to_string(entry("a.b")).unwrap().contains("Icon=") && !menu.join(ICONS).exists());
        std::fs::remove_file(e_dir(&at).join(ICONS).join(format!("{ID}.a.b.png"))).unwrap();
        std::fs::copy(&secret, e_dir(&at).join(ICONS).join(format!("{ID}.a.b.png"))).unwrap();
        std::fs::write(asked("a.b"), ASKED.replace("One", "Two")).unwrap();
        e.follow(&ahl).unwrap();
        assert!(std::fs::read_to_string(entry("a.b")).unwrap().contains("Name=Two") && menu.join(ICONS).join(format!("{ID}.a.b.png")).exists());
        // the user removes one from the desktop's menu, and puts it back
        std::fs::remove_file(entry("old.app")).unwrap();
        e.follow(&ahl).unwrap();
        assert!(!asked("old.app").exists() && !entry("old.app").exists() && asked("a.b").exists());
        std::fs::write(entry("old.app"), "Name=mine\nX-AHL-Package=old.app\n").unwrap();
        e.follow(&ahl).unwrap();
        assert!(asked("old.app").exists() && entry("old.app").exists());
        // off and on again before the next look is no removal of the user's
        std::fs::remove_file(asked("a.b")).unwrap();
        e.follow(&ahl).unwrap();
        std::fs::write(asked("a.b"), ASKED).unwrap();
        e.follow(&ahl).unwrap();
        assert!(asked("a.b").exists() && entry("a.b").exists());
        // its end
        std::fs::remove_file(asked("a.b")).unwrap();
        e.follow(&ahl).unwrap();
        assert!(!entry("a.b").exists() && !menu.join(ICONS).join(format!("{ID}.a.b.png")).exists() && entry("old.app").exists());
        std::fs::remove_dir_all(at).unwrap();
    }
}

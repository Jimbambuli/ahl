//! The menu entries of the apps. The world has no way to the desktop's menu: an entry is a command that runs with all rights of the user. The broker
//! (ahl.DesktopEntries) has a directory of its own of the menu's form, run/menu, and asks there for an entry by writing it, for its end by removing it. What the
//! desktop gets is written here: of the entry asked for the app's name, its icon and the types it opens are taken, each checked; the command is AHL's.

use crate::{menu, png, Install, Kind, ID};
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

/// The entries that are there call this AHL: of an AppImage before a package, or the other way round, they call what may be gone. As AHL's own entry
/// (menu::own_entry) not for a data directory named by AHL_HOME nor a build's tree.
pub fn call(ahl: &Install) {
    let (Some(menu), false) = (&ahl.menu, ahl.named || ahl.kind == Kind::Tree) else { return };
    let (dir, command) = (menu.join(APPLICATIONS), menu::quoted(&ahl.command.to_string_lossy()));
    let mut any = false;
    for name in files(&dir).keys() {
        let text = std::fs::read_to_string(dir.join(name)).ok();
        let Some(text) = text.and_then(|t| calling(name.strip_suffix(".desktop")?, &t, &command)) else { continue };
        match replace(&dir.join(name), text.as_bytes()) {
            Ok(()) => any = true,
            Err(e) => eprintln!("ahl: {e}"),
        }
    }
    if any {
        menu::changed(ahl);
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
    let types: String = types(field("MimeType")).filter(|_| shortcut.is_none()).map(|t| format!("{t};")).collect();
    lines.push(exec(command, package, shortcut, !types.is_empty()));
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

fn exec(command: &str, package: &str, shortcut: Option<&str>, opens: bool) -> String {
    match (shortcut, opens) {
        (Some(id), _) => format!("Exec={command} shortcut {package} {id}"),
        (None, false) => format!("Exec={command} start {package}"),
        // (the desktop gives a link or a file with %u)
        (None, true) => format!("Exec={command} --uri %u {package}"),
    }
}

/// The desktop's entry FILE with COMMAND in its Exec line, all else as the user has it; none: it calls COMMAND, or is no entry of an app's.
fn calling(file: &str, text: &str, command: &str) -> Option<String> {
    let key = file.strip_prefix(ID)?.strip_prefix('.')?;
    let lines: Vec<&str> = text.split('\n').collect();
    let start = lines.iter().position(|l| l.trim_end() == "[Desktop Entry]")? + 1;
    let end = lines[start..].iter().position(|l| l.starts_with('[')).map_or(lines.len(), |n| start + n);
    let field = |name: &str| lines[start..end].iter().find_map(|l| l.strip_prefix(name)?.strip_prefix('='));
    let (package, shortcut) = if field("X-AHL-Package")? == key { (key, None) } else { app(key)? };
    if field("X-AHL-Package")? != package || field("Exec")?.strip_prefix(command).is_some_and(|args| args.starts_with(' ')) {
        return None;
    }
    let line = exec(command, package, shortcut, types(field("MimeType")).next().is_some());
    let at = start + lines[start..end].iter().position(|l| l.starts_with("Exec="))?;
    Some([&lines[..at], &[&line], &lines[at + 1..]].concat().join("\n"))
}

/// Those of a MimeType line that an app may open.
fn types(line: Option<&str>) -> impl Iterator<Item = &str> {
    line.unwrap_or("").split(';').filter(|t| is_type(t)).take(1000)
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

    #[test]
    fn of_the_ahl_that_runs() {
        let at = std::env::temp_dir().join(format!("ahl-entries-of-{}", std::process::id()));
        let menu = at.join("share");
        let file = |n: &str| menu.join(APPLICATIONS).join(format!("{ID}.{n}.desktop"));
        std::fs::create_dir_all(menu.join(APPLICATIONS)).unwrap();
        std::fs::create_dir_all(at.join("home/run")).unwrap();
        let (image, package) = (at.join("ahl.AppImage"), PathBuf::from("/usr/bin/ahl"));
        let mine = |command: &Path, args: &str, more: &str| {
            format!("[Desktop Entry]\nName=Mine\nExec={} {args}\nIcon=mine\nNoDisplay=true\n{more}", command.display())
        };
        let action = "\n[Desktop Action x]\nName=x\nExec=mine\n";
        // an app, one that opens links, a shortcut, a link to an entry elsewhere
        let all = [
            ("a.b", "start a.b", format!("X-AHL-Package=a.b\n{action}")),
            ("a.c", "--uri %u a.c", "MimeType=x-scheme-handler/one;\nX-AHL-Package=a.c\n".to_string()),
            ("a.b.shortcut.x41", "shortcut a.b x41", "X-AHL-Package=a.b\n".into()),
            ("a.l", "start a.l", "X-AHL-Package=a.l\n".into()),
        ];
        for (name, args, more) in &all {
            std::fs::write(file(name), mine(&image, args, more)).unwrap();
        }
        std::fs::rename(file("a.l"), at.join("elsewhere")).unwrap();
        std::os::unix::fs::symlink(at.join("elsewhere"), file("a.l")).unwrap();
        // not AHL's: without its line, of another package, of another name
        let others = [("a.d", ""), ("a.e", "X-AHL-Package=a.f\n")].map(|(n, more)| (file(n), mine(&image, "start x", more)));
        let others = [&others[..], &[(menu.join(APPLICATIONS).join("other.desktop"), mine(&image, "start a.b", "X-AHL-Package=a.b\n"))]].concat();
        others.iter().for_each(|(f, text)| std::fs::write(f, text).unwrap());
        let start = |kind: crate::Kind, command: &Path, named: bool| {
            let ahl = Install {
                tree: at.clone(),
                broker: at.clone(),
                native: at.clone(),
                version: "1".into(),
                at: base::layout::Layout::at(at.join("home"), None),
                named,
                kind,
                command: command.into(),
                menu: Some(menu.clone()),
            };
            super::call(&ahl);
            Entries::new(&ahl).unwrap().unwrap();
        };
        let call = |command: &Path| {
            for (name, args, more) in &all {
                assert_eq!(std::fs::read_to_string(file(name)).unwrap(), mine(command, args, more), "{name}");
                let asked = at.join("home/run/menu").join(APPLICATIONS).join(file(name).file_name().unwrap());
                assert_eq!(std::fs::read_to_string(asked).unwrap(), mine(command, args, more), "{name}, the broker's");
            }
            others.iter().for_each(|(f, text)| assert_eq!(&std::fs::read_to_string(f).unwrap(), text));
        };
        let of_image = || crate::Kind::AppImage { file: at.join("x.AppImage"), link: image.clone() };
        // a data directory named by AHL_HOME and a build's tree are none that entries call
        start(crate::Kind::Package, &package, true);
        start(crate::Kind::Tree, &package, false);
        call(&image);
        start(crate::Kind::Package, &package, false);
        call(&package);
        // those that call it are not written again, also with a user's own arguments
        std::fs::write(file("a.b"), mine(&package, "start a.b --own", "X-AHL-Package=a.b\n")).unwrap();
        let before = files(&menu.join(APPLICATIONS));
        start(crate::Kind::Package, &package, false);
        assert!(files(&menu.join(APPLICATIONS)) == before);
        std::fs::write(file("a.b"), mine(&package, all[0].1, &all[0].2)).unwrap();
        start(of_image(), &image, false);
        call(&image);
        std::fs::remove_dir_all(at).unwrap();
    }
}

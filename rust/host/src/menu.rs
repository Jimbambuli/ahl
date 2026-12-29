//! What AHL has in the desktop's menu. The entries of the apps are the broker's (ahl.DesktopEntries).

use crate::{need, Install, Kind, ID};
use std::fs::File;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::SystemTime;

/// The entries or icons in MENU changed: the desktops' caches of both, as ahl.DesktopEntries does it (a theme's icon cache is valid while it is newer than the theme's
/// directory). The two programs are the desktop's; one without them has no such cache.
pub fn changed(ahl: &Install) {
    let Some(menu) = &ahl.menu else { return };
    let cached = |name: &str, args: &[&str], dir: PathBuf| {
        if need::program(name).is_some() {
            let _ = Command::new(name).args(args).arg(dir).stdin(Stdio::null()).stderr(Stdio::null()).status();
        }
    };
    cached("update-desktop-database", &["-q"], menu.join("applications"));
    let icons = menu.join("icons/hicolor");
    let Ok(dir) = File::open(&icons) else { return };
    let _ = dir.set_modified(SystemTime::now());
    if icons.join("icon-theme.cache").is_file() {
        cached("gtk-update-icon-cache", &["-q", "-t", "-f"], icons);
    }
    let _ = ahl.ask(5, &["icons"]).stdout(Stdio::null()).status();
}

/// AHL's own icons by their places below MENU, with where the tree has them.
fn icons(ahl: &Install) -> Option<[(PathBuf, PathBuf); 2]> {
    let (symbolic, from) = (format!("icons/hicolor/symbolic/apps/{ID}-symbolic.svg"), ahl.tree.parent()?.join(format!("{ID}.svg")));
    Some([(format!("icons/hicolor/scalable/apps/{ID}.svg").into(), from), (symbolic.clone().into(), ahl.broker.join(symbolic))])
}

/// AHL's own menu entry, which also opens APK files, and its icons, also the tray's (Plasma finds it there alone); an AppImage's alone, a package's is the system's.
/// Not for a data directory named by AHL_HOME, which the entry would not name.
pub fn own_entry(ahl: &Install) {
    let (Some(menu), false) = (&ahl.menu, ahl.named) else { return };
    let entry = menu.join(format!("applications/{ID}.desktop"));
    let Some(icons) = icons(ahl) else { return };
    match &ahl.kind {
        Kind::Tree => {}
        Kind::Package => {
            // one of an AppImage that was deleted would hide the package's
            let link = image_link(ahl);
            if link.is_symlink() && !link.exists() {
                [&link, &entry].into_iter().chain(icons.iter().map(|(at, _)| at)).for_each(|f| drop(std::fs::remove_file(menu.join(f))));
                changed(ahl);
            }
        }
        Kind::AppImage { link, .. } => {
            let Ok(text) = std::fs::read_to_string(ahl.tree.join(format!("../{ID}.desktop"))) else { return };
            let text = text.replace("\nExec=ahl ", &format!("\nExec={} ", link.to_string_lossy().replace('%', "%%")));
            if icons.iter().all(|(at, _)| menu.join(at).is_file()) && std::fs::read(&entry).is_ok_and(|t| t == text.as_bytes()) {
                return;
            }
            match write_entry(menu, &entry, &text, &icons) {
                Ok(()) => changed(ahl),
                Err(_) => eprintln!("ahl: no menu entry of AHL written in {}", menu.display()),
            }
        }
    }
}

fn write_entry(menu: &Path, entry: &Path, text: &str, icons: &[(PathBuf, PathBuf)]) -> std::io::Result<()> {
    let up = |f: &Path| f.parent().map_or(Ok(()), std::fs::create_dir_all);
    for (at, from) in icons {
        let at = menu.join(at);
        up(&at)?;
        std::fs::write(at, std::fs::read(from)?)?;
    }
    up(entry)?;
    let new = entry.with_extension("desktop.new");
    std::fs::write(&new, text)?;
    std::fs::rename(new, entry)
}

/// Where the link to an AppImage is that has this data directory.
pub fn image_link(ahl: &Install) -> PathBuf {
    let mut link = ahl.at.home.clone().into_os_string();
    link.push(".AppImage");
    link.into()
}

/// Is ENTRY there and calls this AHL?
pub fn is_own(ahl: &Install, entry: &Path) -> bool {
    let command = ahl.command.to_string_lossy().replace('%', "%%");
    let calls = [format!("Exec={command} "), format!("Exec=\"{command}\" ")];
    std::fs::read(entry).is_ok_and(|t| calls.iter().any(|c| String::from_utf8_lossy(&t).contains(c)))
}

/// The entries of this AHL's apps.
pub fn of_apps(ahl: &Install) -> Vec<PathBuf> {
    let dir = ahl.menu.iter().map(|m| m.join("applications"));
    let all = dir.flat_map(|d| std::fs::read_dir(d).into_iter().flatten().flatten());
    let is = |n: &str| n.strip_prefix(ID).is_some_and(|n| n.starts_with('.') && n.len() > ".desktop".len() && n.ends_with(".desktop"));
    all.filter(|e| e.file_name().to_str().is_some_and(is)).map(|e| e.path()).filter(|e| is_own(ahl, e)).collect()
}

/// ENTRY goes, with its icons.
pub fn remove(ahl: &Install, entry: &Path) {
    let _ = std::fs::remove_file(entry);
    let (Some(menu), Some(name)) = (&ahl.menu, entry.file_stem().map(|n| n.to_string_lossy().into_owned())) else { return };
    for icon in [format!("256x256/apps/{name}.png"), format!("scalable/apps/{name}.svg"), format!("symbolic/apps/{name}-symbolic.svg")] {
        let _ = std::fs::remove_file(menu.join("icons/hicolor").join(icon));
    }
}

/// A word of an entry's Exec line, as ahl.DesktopEntries.quote has it.
pub fn quoted(word: &str) -> String {
    let plain = |c: char| c.is_ascii_alphanumeric() || "_./=:+-".contains(c);
    if !word.is_empty() && word.chars().all(plain) {
        return word.into();
    }
    let escaped: String = word.chars().map(|c| if "\"`$\\".contains(c) { format!("\\{c}") } else { c.to_string() }).collect();
    format!("\"{}\"", escaped.replace('\\', "\\\\").replace('%', "%%"))
}

#[cfg(test)]
mod tests {
    #[test]
    fn words_of_an_entry() {
        for (word, is) in [("/usr/bin/ahl", "/usr/bin/ahl"), ("/a b/100%", "\"/a b/100%%\""), ("/a$b", "\"/a\\\\$b\"")] {
            assert_eq!(super::quoted(word), is);
        }
    }
}

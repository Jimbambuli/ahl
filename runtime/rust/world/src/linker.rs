//! The world's linker configuration: the device build's, plus the real paths of /data and /data/app: where they are symlinks (beside the
//! broker) the linker checks an app's files by their real path (ART's dlopen of its oat/x86_64/base.odex).

use base::{About, Result};
use std::path::{Path, PathBuf};

const FILE: &str = "ld.config.txt";

/// What /data is really: the world's, the data directory with what of it is directly there, and the registry.
pub struct Real<'a> {
    pub sys: &'a Path,
    pub home: &'a Path,
    pub reg: &'a Path,
}

/// The configuration of DEVICE in the directory TO.
pub fn configure(device: &Path, to: &Path, real: &Real) -> Result<()> {
    let from = device.join("linkerconfig");
    let mut general = String::new();
    let mut parts = vec![];
    for (name, text) in files(&from, Path::new(""))? {
        let at = to.join(&name);
        std::fs::create_dir_all(at.parent().unwrap_or(to)).about(at.display())?;
        let text = if name.ends_with(FILE) { with_real_paths(&text, real) } else { text };
        match name.components().count() {
            1 if name.ends_with(FILE) => general = text,
            2 if name.ends_with(FILE) => {
                std::fs::write(&at, &text).about(at.display())?;
                parts.push(text);
            }
            _ => std::fs::write(&at, &text).about(at.display())?,
        }
    }
    // an APEX's program finds its ld.config.txt by its path under /apex taken from /proc/self/exe, which beside the broker is the real path: so the general file
    // has every APEX's section too, the lines that say which directory has which section first
    let (dirs, sections): (Vec<&str>, Vec<&str>) = parts.iter().flat_map(|p| p.lines()).partition(|l| l.starts_with("dir."));
    let all: String = dirs.into_iter().chain(general.lines()).chain(sections).flat_map(|l| [l, "\n"]).collect();
    std::fs::write(to.join(FILE), all).about(to.join(FILE).display())
}

/// The files below DIR/IN, by their paths there, in order.
fn files(dir: &Path, below: &Path) -> Result<Vec<(PathBuf, String)>> {
    let at = dir.join(below);
    let mut names: Vec<_> = std::fs::read_dir(&at).about(at.display())?.flatten().map(|e| below.join(e.file_name())).collect();
    names.sort();
    let mut all = vec![];
    for n in names {
        let f = dir.join(&n);
        if f.is_dir() {
            all.extend(files(dir, &n)?)
        } else {
            all.push((n, std::fs::read_to_string(&f).about(f.display())?))
        }
    }
    Ok(all)
}

fn with_real_paths(text: &str, real: &Real) -> String {
    let mut out = String::with_capacity(text.len() * 2);
    for line in text.lines() {
        out.push_str(line);
        out.push('\n');
        let Some((name, below)) = permitted_data(line) else { continue };
        let mut add = |dir: &Path, below: &str| out.push_str(&format!("{name} += {}{below}\n", dir.display()));
        match below.strip_prefix("/app") {
            Some(package) if package.is_empty() || package.starts_with('/') => add(real.reg, package),
            _ if below.is_empty() => add(real.home, ""),
            _ => {}
        }
        add(real.sys, below);
    }
    out
}

/// namespace.NAME.permitted.paths = /data or a path below it: the name and what follows /data.
fn permitted_data(line: &str) -> Option<(&str, &str)> {
    let (name, value) = line.split_once('=')?;
    let name = name.strip_suffix('+').unwrap_or(name).trim_end_matches(' ');
    let below = value.trim_start_matches(' ').strip_prefix("/data")?;
    let is = name.starts_with("namespace.") && name.ends_with(".permitted.paths") && !name.contains(' ');
    (is && (below.is_empty() || below.starts_with('/'))).then_some((name, below))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn real_paths() {
        let real = Real { sys: Path::new("/h/broker"), home: Path::new("/h"), reg: Path::new("/h/reg") };
        let text = "dir.x = /data\nnamespace.a.permitted.paths = /data\nnamespace.a.permitted.paths += /data/app\n\
            namespace.a.permitted.paths += /data/app/x\nnamespace.a.permitted.paths += /data/misc\nnamespace.a.search.paths = /data\nnamespace.a.permitted.paths = /database\n";
        let p = "namespace.a.permitted.paths";
        let is = format!(
            "dir.x = /data\n{p} = /data\n{p} += /h\n{p} += /h/broker\n{p} += /data/app\n{p} += /h/reg\n{p} += /h/broker/app\n\
            {p} += /data/app/x\n{p} += /h/reg/x\n{p} += /h/broker/app/x\n{p} += /data/misc\n{p} += /h/broker/misc\nnamespace.a.search.paths = /data\n{p} = /database\n"
        );
        assert_eq!(with_real_paths(text, &real), is);
    }
}

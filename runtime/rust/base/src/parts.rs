//! AHL as packages of a distribution: the parts of its Android half, each with a version of its own (tools/parts.py). lib/ahl/parts/NAME: "NAME VERSION CONTENT" of a part that is there,
//! parts/needed: "NAME = VERSION CONTENT" (that very one) or "NAME >= VERSION CONTENT" (or newer). A build's tree and an AppImage have none of it.

use crate::version::older;
use std::path::{Path, PathBuf};

const LINUX: &str = "components.txt";

fn files(tree: &Path) -> Vec<PathBuf> {
    let all = std::fs::read_dir(tree.join("parts")).into_iter().flatten().flatten().map(|e| e.path());
    let mut all: Vec<_> = all.filter(|p| p.file_name().is_some_and(|n| n != "needed" && !n.as_encoded_bytes().contains(&b'.'))).collect();
    all.sort();
    all
}

/// The parts that are there, a line each: another part, other lines.
pub fn lines(tree: &Path) -> Vec<u8> {
    files(tree).iter().filter_map(|f| std::fs::read(f).ok()).flatten().collect()
}

/// Which build TREE is: the Linux half's and the parts' lines; none: it does not say.
pub fn build(tree: &Path) -> Option<Vec<u8>> {
    let mut all = std::fs::read(tree.join(LINUX)).ok()?;
    all.extend(lines(tree));
    Some(all)
}

/// The files that say which build TREE is, as they lie there now: replaced ones are others, whatever is in them.
pub fn replaced(tree: &Path) -> Vec<(PathBuf, u64, i64, i64)> {
    use std::os::unix::fs::MetadataExt;
    let mut all = files(tree);
    all.push(tree.join(LINUX));
    all.into_iter().filter_map(|f| f.metadata().ok().map(|m| (f, m.ino(), m.ctime(), m.ctime_nsec()))).collect()
}

/// What of the packages does not fit together, and what to do; none: it all does.
pub fn misfit(tree: &Path) -> Option<String> {
    let needed = std::fs::read_to_string(tree.join("parts/needed")).unwrap_or_default();
    let wrong = |line: &str| {
        let w: Vec<&str> = line.split(' ').collect();
        let [name, relation, version, content] = w[..] else { return Some(format!("not understood in parts/needed: {line}")) };
        let there = std::fs::read_to_string(tree.join("parts").join(name)).unwrap_or_default();
        let mut there = there.trim_end().split(' ').skip(1);
        let Some(is) = there.next() else { return Some(format!("the package {name} is missing, needed is version {version}")) };
        let fits = match relation {
            "=" => is == version && there.next() == Some(content),
            _ => !older(is, version),
        };
        let or_newer = if relation == "=" { "" } else { " or newer" };
        (!fits).then(|| match is == version {
            true => format!("the package {name} is another build of version {version}"),
            false => format!("the package {name} is version {is}, needed is {version}{or_newer}"),
        })
    };
    let all: Vec<String> = needed.lines().filter_map(wrong).collect();
    (!all.is_empty())
        .then(|| format!("AHL cannot start: {}. Update all of AHL's packages, or install them again, with the system's package manager.", all.join("; ")))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tree(name: &str, files: &[(&str, &str)]) -> PathBuf {
        let d = std::env::temp_dir().join(format!("ahl-parts-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(d.join("parts")).unwrap();
        for (f, text) in files {
            std::fs::write(d.join(f), text).unwrap();
        }
        d
    }
    const NEEDED: (&str, &str) = ("parts/needed", "ahl-sys = 17.2027.01.05 aa\nahl-webview >= 160.0.8195.60.2 bb\n");

    #[test]
    fn what_fits_together() {
        let with = |system: &str, webview: &str| {
            let t = tree("fits", &[NEEDED, ("parts/ahl-sys", system), ("parts/ahl-webview", webview)]);
            let m = misfit(&t);
            std::fs::remove_dir_all(t).unwrap();
            m
        };
        let (system, webview) = ("ahl-sys 17.2027.01.05 aa\n", "ahl-webview 160.0.8195.60.2 bb\n");
        assert_eq!(with(system, webview), None);
        assert_eq!(with(system, "ahl-webview 160.0.8195.70 cc\n"), None);
        let says = |m: Option<String>, what: &str| assert!(m.as_ref().is_some_and(|m| m.contains(what)), "{m:?}");
        says(with(system, "ahl-webview 160.0.8195.60 cc\n"), "ahl-webview is version 160.0.8195.60, needed is 160.0.8195.60.2 or newer. Update");
        says(with("ahl-sys 17.2027.02.05 dd\n", webview), "ahl-sys is version 17.2027.02.05, needed is 17.2027.01.05. Update");
        says(with("ahl-sys 17.2027.01.05 dd\n", webview), "ahl-sys is another build of version 17.2027.01.05");
        says(with(system, ""), "ahl-webview is missing, needed is version 160.0.8195.60.2");
    }

    #[test]
    fn a_tree_without_parts_fits() {
        let t = tree("none", &[("components.txt", "appimage 0\n")]);
        std::fs::remove_dir(t.join("parts")).unwrap();
        assert_eq!((misfit(&t), build(&t)), (None, Some(b"appimage 0\n".to_vec())));
        std::fs::remove_dir_all(t).unwrap();
    }

    #[test]
    fn a_new_webview_is_another_build() {
        let t = tree(
            "build",
            &[
                ("components.txt", "linux 1 x\n"),
                NEEDED,
                ("parts/ahl-sys", "ahl-sys 17 aa\n"),
                ("parts/ahl-webview", "ahl-webview 160 bb\n"),
                ("parts/ahl-webview.dpkg-new", "half\n"),
            ],
        );
        let (build_1, files_1) = (build(&t).unwrap(), replaced(&t));
        assert_eq!(build_1, b"linux 1 x\nahl-sys 17 aa\nahl-webview 160 bb\n");
        assert_eq!(replaced(&t), files_1);
        std::fs::write(t.join("new"), "ahl-webview 161 cc\n").unwrap();
        std::fs::rename(t.join("new"), t.join("parts/ahl-webview")).unwrap();
        assert!(build(&t).unwrap() != build_1 && replaced(&t) != files_1);
        std::fs::remove_dir_all(t).unwrap();
    }
}

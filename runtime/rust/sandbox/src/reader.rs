//! The reader (storage/src/reader.rs), one per world: a read-only descriptor the broker hands to an app of another uid group is the reader's
//! descriptor of the same file, opened in its read-only view, so that no write, truncate, chmod or utimes through it works (EROFS). It
//! serves the broker alone on SOCK and opens only below its roots, read only: the shared storage and its desktop folders, the apps' data,
//! the registry, the device world and the copies' directory (AHL_READER_COPIES), not the world's /data (it has the keys). No network, no
//! app code.

use crate::bwrap::{exec, real, Args};
use crate::World;
use base::{env, Failed, Result};
use std::ffi::OsString;
use std::path::{Path, PathBuf};

pub fn run(w: &World, sock: &Path) -> Result<()> {
    let program = w.helper("reader");
    let at = sock.parent().ok_or_else(|| Failed::new("reader: a socket's path"))?;
    let (store, apps) = (real(&w.at.store)?, real(&w.at.apps)?);
    let mut roots: Vec<PathBuf> = vec![store.clone(), apps.clone(), real(&w.at.reg)?];
    if let Some(copies) = env("AHL_READER_COPIES") {
        roots.push(real(Path::new(&copies))?);
    }
    roots.extend(w.folders().into_iter().filter(|f| f.is_dir()));
    roots.push(w.device.clone());

    let mut a = Args::new();
    a.options("--die-with-parent --new-session --unshare-all --unshare-user --disable-userns --cap-drop ALL");
    a.ro("/usr", "/usr");
    a.system_dirs();
    a.options("--proc /proc --dev /dev");
    a.ro(&program, &program);
    roots.iter().for_each(|r| a.ro(r, r));
    a.rw(at, at);
    a.add(&[&program, &sock]);
    roots.iter().for_each(|r| a.add(&[r]));
    // the names under which the world knows the first two
    for (name, root, below) in [("/storage/emulated", &store, ""), ("/data/data", &apps, "=ce"), ("/data/user_de/0", &apps, "=de")] {
        let mut alias = OsString::from(format!("{name}="));
        alias.push(root);
        alias.push(below);
        a.add(&[&alias]);
    }
    a.inside(w)?;
    exec(None, a, false)
}

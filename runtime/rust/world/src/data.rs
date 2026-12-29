//! The world's /data and shared storage as init, vold and apexd have them on a device, in the data directory; what an earlier version of AHL
//! left elsewhere moves to its place.

use crate::folders::Folders;
use crate::{log, log_line, relink, Paths};
use base::layout::SHARED;
use base::{About, Failed, Result};
use std::os::unix::fs::{symlink, PermissionsExt};
use std::path::Path;

/// init.rc's /data directories the services expect, with the modes other than the umask's: anr (the reports of apps that do not respond;
/// ActivityManager keeps 64 of a day), misc/profman (`pm snapshot-profile`), misc/connectivityblobdb (WifiKeystore), app-metadata (an
/// updated system app's safety label), cache (Environment.getDownloadCacheDirectory), resource-cache (idmap2d's idmaps, which every app reads).
const DIRECTORIES: [(&str, Option<u32>); 16] = [
    ("system", None),
    ("tombstones", Some(0o775)),
    ("anr", Some(0o775)),
    ("cache", Some(0o770)),
    ("app-metadata", Some(0o700)),
    ("app-staging", Some(0o751)),
    ("fonts/files", None),
    ("fonts/config", None),
    ("misc/appcompat", None),
    ("misc/network_watchlist", None),
    ("misc/surfaceflinger", Some(0o700)),
    ("misc/adb", None),
    ("misc/profman", Some(0o770)),
    ("misc/connectivityblobdb", Some(0o770)),
    ("data", None),
    ("user", None),
];

fn mkdir(p: &Path) -> Result<()> {
    std::fs::create_dir_all(p).about(p.display())
}
fn mv(from: &Path, to: &Path) -> Result<()> {
    std::fs::rename(from, to).about(from.display())
}
/// a directory, itself and no link to one
fn is_own_dir(p: &Path) -> bool {
    p.is_dir() && !p.is_symlink()
}

pub fn prepare(p: &Paths) -> Result<()> {
    let sys = &p.w.at.sys;
    for d in [sys, &p.w.at.reg, &p.w.at.apps, &p.w.at.store, &p.w.at.log, &p.w.at.run.join("sock"), &p.w.at.shell.join("local/tmp"), &p.w.at.outside] {
        mkdir(d)?;
    }
    // the place set by hand was beside the system server's files, where its helper would have seen them too
    let (old, place) = (sys.join("system/ahl-location"), sys.join(sandbox::helper::PLACE));
    mkdir(place.parent().unwrap_or(&place))?;
    if old.exists() && !place.exists() {
        mv(&old, &place)?;
    }
    // /data/user/0 is a relative link to /data/data as vold makes it, so that it resolves alike outside the sandbox; an older world's user/0 directory becomes data
    if is_own_dir(&sys.join("user/0")) && !sys.join("data").exists() {
        mv(&sys.join("user/0"), &sys.join("data"))?;
    }
    for (d, mode) in DIRECTORIES {
        let d = sys.join(d);
        mkdir(&d)?;
        if let Some(mode) = mode {
            std::fs::set_permissions(&d, PermissionsExt::from_mode(mode)).about(d.display())?;
        }
    }
    if !sys.join("user/0").is_symlink() {
        symlink("../data", sys.join("user/0")).about(sys.join("user/0").display())?;
    }
    // what sandboxes get beside the broker is directly in the data directory, /data/X a link there; of an earlier layout: moved
    for d in SHARED {
        let (own, place) = (sys.join(d), p.w.at.home.join(d.rsplit('/').next().unwrap_or(d)));
        if is_own_dir(&own) {
            let _ = std::fs::remove_dir(&place);
            mv(&own, &place)?;
        }
        mkdir(&place)?;
        relink(&place, &own)?;
    }
    // (anew: the data directory may have been moved)
    if !is_own_dir(&sys.join("app")) {
        relink(&p.w.at.reg, &sys.join("app"))?;
    }
    // the global dalvik-cache of its ISA, where artd writes the code of read-only partitions; the broker is the system server without a zygote
    let isa = if std::env::consts::ARCH == "aarch64" { "arm64" } else { std::env::consts::ARCH };
    let cache = sys.join("dalvik-cache").join(isa);
    mkdir(&cache)?;
    std::fs::set_permissions(&cache, PermissionsExt::from_mode(0o711)).about(cache.display())?;
    // the APEXes' data directories, which apexd and vold make on a device and modules assume (WifiConfigStore.createFile)
    let apexes = p.w.device.join("apex");
    for a in std::fs::read_dir(&apexes).about(apexes.display())?.flatten() {
        let name = a.file_name();
        if a.path().is_dir() && !name.to_string_lossy().contains('@') {
            for d in ["misc", "misc_de/0", "misc_ce/0"] {
                mkdir(&sys.join(d).join("apexdata").join(&name))?;
            }
        }
    }
    storage(p)
}

/// The shared storage, vold's emulated volume (StandIns.Vold): user N's at /data/media/N, storage/N of the data directory; an older world's
/// storage/ content moves to storage/0.
fn storage(p: &Paths) -> Result<()> {
    let store = &p.w.at.store;
    if !store.join("0").is_dir() {
        let new = store.join(".0");
        mkdir(&new)?;
        for e in std::fs::read_dir(store).about(store.display())?.flatten().filter(|e| e.file_name() != ".0") {
            mv(&e.path(), &new.join(e.file_name()))?;
        }
        mv(&new, &store.join("0"))?;
    }
    let media = p.w.at.sys.join("media");
    if !media.is_symlink() {
        let _ = std::fs::remove_dir(media.join("0"));
        let _ = std::fs::remove_dir(&media);
        if media.exists() {
            return Err(Failed { status: 2, text: format!("{} is not empty: the shared storage is {}", media.display(), store.display()) });
        }
    }
    relink(store, &media)
}

/// The desktop's folders are user 0's Download, Documents, Pictures, Music and Movies unless AHL Settings switched one off: the folder is then
/// a symlink to the desktop's, shown to the system's packages alone (apps reach it through MediaProvider and friends, as scoped
/// storage). The world's own folder is kept aside in storage/.world/0; nothing is copied; none where the desktop has no such folder.
pub fn folders(p: &Paths) -> Result<Folders> {
    let mut all = Folders::of_desktop(&p.w.at.sys);
    let kept = p.w.at.store.join(".world/0");
    for f in &mut all.0 {
        let (at, aside) = (p.w.at.store.join("0").join(f.name), kept.join(f.name));
        if f.shown && !at.is_symlink() && at.exists() && aside.exists() {
            log(&format!("folders: {}: {} and {} both there, the world's own", f.name, at.display(), aside.display()));
            f.shown = false;
        }
        if f.shown {
            if !at.is_symlink() && at.exists() {
                mkdir(&kept)?;
                mv(&at, &aside)?;
            }
            relink(&f.desktop, &at)?;
            log_line!("folders: {} is the desktop's", f.name);
        } else if at.is_symlink() {
            std::fs::remove_file(&at).about(at.display())?;
            if aside.is_dir() {
                mv(&aside, &at)?
            } else {
                mkdir(&at)?
            }
        }
    }
    Ok(all)
}

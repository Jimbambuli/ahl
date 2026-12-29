//! The files of an app: an APK, its split APKs, or a bundle (.apks, .xapk, .apkm); one session of the package installer.

use crate::start::{failed, wrong, Command, Done, End, Input};
use crate::zip::Archive;
use base::{About, Failed};
use host::need::Lack;
use std::ffi::OsString;
use std::fs::File;
use std::path::PathBuf;

pub struct Apks {
    files: Input,
    sizes: Vec<u64>,
}

/// The exit status for a file that is no APK, or not whole.
const UNREADABLE: u8 = 3;

impl Apks {
    pub fn read(paths: &[PathBuf]) -> Done<Apks> {
        let (mut files, mut sizes) = (vec![], vec![]);
        for path in paths {
            let not_one = |_: Failed| End::Failed(Lack { key: None, text: format!("{}: not an APK", path.display()), status: UNREADABLE });
            let Some(file) = File::open(path).ok().filter(|_| path.is_file()) else {
                return failed(UNREADABLE, format!("{}: no such file", path.display()));
            };
            let archive = Archive::open(file.try_clone().about(path.display())?).map_err(not_one)?;
            let name = path.to_string_lossy().to_lowercase();
            let bundle = [".apks", ".xapk", ".apkm"].iter().any(|e| name.ends_with(e)) || !archive.has("AndroidManifest.xml");
            if !bundle {
                sizes.push(file.metadata().about(path.display())?.len());
                files.push(file);
                continue;
            }
            for member in archive.apks() {
                let mut to = unnamed()?;
                sizes.push(archive.unpack(member, &mut to).map_err(not_one)?);
                files.push(to);
            }
        }
        if files.is_empty() {
            return wrong("no APK given");
        }
        Ok(Apks { files: Input::Parts(files), sizes })
    }

    /// mode: install, or open, which starts it with ARGS. Its exit status and what it says.
    pub fn install(&mut self, c: &mut Command, mode: &str, allow_old: bool, args: &[OsString]) -> Done<(u8, Vec<u8>)> {
        let mut command: Vec<OsString> = vec![mode.into()];
        command.extend(allow_old.then(|| "--bypass-low-target-sdk-block".into()));
        command.extend(self.sizes.iter().map(|s| s.to_string().into()));
        if mode == "open" {
            command.push("--".into());
            command.extend(args.iter().cloned());
        }
        let mut out = vec![];
        let status = c.run(&command, &mut self.files, Some(&mut out))?;
        Ok((status, out))
    }
}

/// A file beside AHL's data, where there is space for an app, without a name: it goes with this process.
fn unnamed() -> Done<File> {
    use std::os::unix::fs::OpenOptionsExt;
    let run = base::layout::Layout::of_environment().run;
    let flags = rustix::fs::OFlags::TMPFILE.bits() as i32;
    if let Ok(f) = File::options().read(true).write(true).mode(0o600).custom_flags(flags).open(&run) {
        return Ok(f);
    }
    // (a file system without such files)
    let at = run.join(format!("install.{}", std::process::id()));
    let f = File::options().read(true).write(true).create_new(true).mode(0o600).open(&at).about(at.display())?;
    std::fs::remove_file(&at).about(at.display())?;
    Ok(f)
}

/// Failure [WHY]
pub fn failure(out: &[u8]) -> Option<String> {
    String::from_utf8_lossy(out).lines().find_map(|l| Some(l.strip_prefix("Failure [")?.strip_suffix(']')?.to_string()))
}

/// The target SDK in WHY.
pub fn target(why: &str) -> &str {
    why.rsplit_once("found ").map_or(why, |(_, sdk)| sdk)
}

pub fn reason(why: &str) -> End {
    let is = |names: &[&str]| names.iter().any(|n| why.starts_with(n));
    let (status, text) = if is(&["INSTALL_FAILED_NO_MATCHING_ABIS"]) {
        (7, "the app has native code only for other processors".into())
    } else if is(&["INSTALL_FAILED_DEPRECATED_SDK_VERSION"]) {
        let sdk = target(why);
        (8, format!("the app was built for an old Android version (target SDK {sdk}): it may be unsafe or not work properly; to install it anyway: --allow-old-target"))
    } else if is(&["INSTALL_PARSE_FAILED", "INSTALL_FAILED_INVALID_APK", "INSTALL_FAILED_MISSING_SPLIT"]) {
        (UNREADABLE, why.into())
    } else {
        (1, why.into())
    };
    End::Failed(Lack { key: None, text, status })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn why_not() {
        let why = failure(b"x\nFailure [INSTALL_FAILED_DEPRECATED_SDK_VERSION: App package must target at least SDK version 24, but found 19]\n").unwrap();
        assert_eq!(target(&why), "19");
        let status = |w: &str| match reason(w) {
            End::Failed(l) => l.status,
            _ => 0,
        };
        assert_eq!([&*why, "INSTALL_FAILED_NO_MATCHING_ABIS: x", "INSTALL_PARSE_FAILED_NOT_APK", "INSTALL_FAILED_X"].map(status), [8, 7, 3, 1]);
        assert_eq!(failure(b"Success\n"), None);
    }
}

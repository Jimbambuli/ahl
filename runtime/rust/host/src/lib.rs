//! The desktop's side of AHL's start: which AHL this is and where its data are, what the system lacks for it, the world's sandbox with all it
//! sees of the desktop, and what AHL leaves in the desktop's menu. The commands are in ahl/, the parts update, backup and check use this too.

pub mod alarm;
pub mod autostart;
mod buses;
pub mod data;
pub mod entries;
pub mod gpu;
pub mod kernel;
pub mod menu;
pub mod message;
pub mod need;
pub mod png;
pub mod root;
mod scope;
pub mod sound;
mod texts;
pub mod view;
pub mod window;
pub mod world;

use base::layout::Layout;
use base::{env, About, Failed, Result};
use std::ffi::OsString;
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

/// AHL's name on the desktop: its bus names, menu entry and icon.
pub const ID: &str = "io.github.Jimbambuli.AHL";
/// AHL Settings, which is also what starts without a name.
pub const STARTER: &str = "io.github.jimbambuli.ahl.settings";
/// This program below a tree.
const PROGRAM: &str = "own/bin/ahl";

/// This AHL: its files, its data and how the desktop calls it.
#[derive(Clone)]
pub struct Install {
    pub tree: PathBuf,
    /// the real paths of the tree's parts: the store they may be in changes with each build
    pub broker: PathBuf,
    pub native: PathBuf,
    pub version: String,
    pub at: Layout,
    /// AHL_HOME names another data directory than the user's: no menu entry of AHL's own would name it, no timer wakes the computer for it
    pub named: bool,
    pub kind: Kind,
    /// what menu entries call
    pub command: PathBuf,
    /// where menu entries and icons are; none: AHL makes none
    pub menu: Option<PathBuf>,
}

#[derive(Clone, PartialEq, Eq, Debug)]
pub enum Kind {
    /// a build's tree
    Tree,
    /// FILE may be renamed or moved: menu entries call LINK beside the data directory, which every start sets anew. The world does not reach the link
    AppImage { file: PathBuf, link: PathBuf },
    /// the system updates it
    Package,
}

impl Install {
    /// Of this program's place and the environment. AHL_TREE names another tree than a build's own, AHL_CLI an AppImage's file, AHL_COMMAND a package's command.
    pub fn find() -> Result<Install> {
        // an AppImage and a package are themselves, whatever another AHL has left in the environment
        let own = tree_of_program();
        let whole = |t: &PathBuf| t.join("../AppRun").exists() || t.join("own/command").exists();
        let tree = match (own, env("AHL_TREE")) {
            (Ok(own), _) if whole(&own) => own,
            (_, Some(named)) => named.into(),
            (own, None) => own?,
        };
        let data = user_dir("XDG_DATA_HOME", ".local/share");
        let (home, named) = data_directory(&data, env("AHL_HOME").map(PathBuf::from));
        let file = image(&tree);
        if let Some(why) = no_space(&tree, &home, file.as_deref()) {
            return Err(Failed::new(why));
        }
        let version = version(&tree)?;
        let package = env("AHL_COMMAND").or_else(|| std::fs::read(tree.join("own/command")).ok().map(first_line)).map(PathBuf::from);
        let (kind, command) = match (file, package) {
            (Some(file), _) => {
                let mut link = home.clone().into_os_string();
                link.push(".AppImage");
                (Kind::AppImage { file, link: link.clone().into() }, link.into())
            }
            (None, Some(command)) => (Kind::Package, command),
            (None, None) => (Kind::Tree, tree.join(PROGRAM)),
        };
        let part = |name: &str| sandbox::bwrap::real(&tree.join(name));
        let menu = match std::env::var_os("AHL_DESKTOP_DATA") {
            Some(named) => Some(PathBuf::from(named)).filter(|d| d.is_absolute()),
            None => Some(data),
        };
        Ok(Install { broker: part("broker")?, native: part("own")?, version, at: Layout::at(home, None), named, kind, command, menu, tree })
    }

    /// The very build: the tree's components, or in a tree without them its broker's place. A world of another one is of another AHL.
    pub fn build(&self) -> Vec<u8> {
        base::parts::build(&self.tree).unwrap_or_else(|| [self.broker.as_os_str().as_bytes(), b"\n"].concat())
    }

    /// The build of the world that runs or ran last.
    pub fn running_build(&self) -> Vec<u8> {
        std::fs::read(self.at.outside.join("version")).unwrap_or_default()
    }

    /// The AppImage's file or, of another AHL, its command: what goes on after this process with the rights of its file.
    pub fn itself(&self) -> &Path {
        match &self.kind {
            Kind::AppImage { file, .. } => file,
            _ => &self.command,
        }
    }

    /// A program of own/bin with AHL's paths in its environment.
    pub fn program(&self, name: &str) -> Command {
        let mut c = Command::new(self.native.join("bin").join(name));
        c.envs(self.environment());
        c
    }

    pub fn program_path(&self) -> PathBuf {
        self.tree.join(PROGRAM)
    }

    /// This program as PART ARG..., by its place in the tree.
    pub fn itself_as(&self, part: &str) -> Command {
        let mut c = Command::new(self.program_path());
        c.envs(self.environment()).arg(part);
        if let Kind::AppImage { file, .. } = &self.kind {
            c.env("AHL_CLI", file);
        }
        c
    }

    fn environment(&self) -> Vec<(&'static str, OsString)> {
        let of = |p: &Path| p.as_os_str().to_owned();
        let mut all = self.at.environment();
        all.extend([("AHL_TREE", of(&self.tree)), ("AHL_B", of(&self.broker)), ("AHL_N", of(&self.native))]);
        all
    }

    /// A switch of AHL Settings: is the line NAME VALUE there?
    pub fn set(&self, switch: &str) -> bool {
        let line = format!("{STARTER} {switch}");
        self.settings().is_some_and(|all| all.lines().any(|l| l == line))
    }
    /// What AHL Settings has written, the world's word: a line APP KEY VALUE for each.
    pub fn settings(&self) -> Option<String> {
        String::from_utf8(self.data().ok()?.read("broker/system/app-config", 1 << 24)?).ok()
    }

    /// A question to the desktop's bus (ahl_desktop ask), its answer to be read.
    pub fn ask(&self, seconds: u32, question: &[&str]) -> Command {
        let mut c = self.program("ahl_desktop");
        c.arg("ask").arg(seconds.to_string()).args(question).stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null());
        c
    }
}

/// NAMED by AHL_HOME, else the user's below DATA; whether it is another one than that: AHL's own processes always find it named.
fn data_directory(data: &Path, named: Option<PathBuf>) -> (PathBuf, bool) {
    let own = data.join("ahl");
    let home = named.unwrap_or_else(|| own.clone());
    let other = home != own;
    (home, other)
}

/// $NAME, else HOME/DEFAULT.
pub fn user_dir(name: &str, default: &str) -> PathBuf {
    env(name).map_or_else(|| PathBuf::from(env("HOME").unwrap_or_default()).join(default), PathBuf::from)
}

/// The tree around own/bin/ahl, by the name this program was called by (a build's own/ is a link into a store that has no tree), a link to
/// it (a package's command, an AppImage's AppRun), or by its file.
pub fn tree_of_program() -> Result<PathBuf> {
    let called = PathBuf::from(std::env::args_os().next().unwrap_or_default());
    let mut places = vec![];
    if called.components().count() > 1 {
        places.push(std::path::absolute(&called).about("this program's path")?);
    } else if let Some(path) = env("PATH") {
        places.extend(std::env::split_paths(&path).map(|d| d.join(&called)).find(|p| p.is_file()));
    }
    places.extend(std::env::current_exe());
    let tree = |p: &Path| p.ends_with(PROGRAM).then(|| p.ancestors().nth(3).map(Path::to_path_buf)).flatten();
    for mut p in places {
        for _ in 0..40 {
            if let Some(t) = tree(&p) {
                return Ok(t);
            }
            let Ok(to) = p.read_link() else { break };
            p = p.parent().unwrap_or(Path::new("/")).join(to);
        }
    }
    Err(Failed::new(format!("no tree around this program ({})", called.display())))
}

/// The AppImage's file, where TREE is in one (mounted, or unpacked).
fn image(tree: &Path) -> Option<PathBuf> {
    let run = tree.parent().map(|d| d.join("AppRun")).filter(|r| r.exists());
    match run {
        Some(run) => env("APPIMAGE").map(PathBuf::from).or(Some(run)),
        None => env("AHL_CLI").map(PathBuf::from),
    }
}

/// Paths of the world are parts of lists with spaces: said before anything is made there.
fn no_space(tree: &Path, home: &Path, file: Option<&Path>) -> Option<String> {
    let spaced = |p: &Path| p.as_os_str().as_bytes().iter().any(u8::is_ascii_whitespace);
    if spaced(home) {
        return Some(format!("AHL's data cannot be in {}: a path with a space (AHL_HOME names another directory)", home.display()));
    }
    let name = file.and_then(Path::file_name).map(|n| format!("Give the AppImage a name without one: {}", n.to_string_lossy()));
    spaced(tree).then(|| format!("AHL cannot run from {}: a path with a space. {}", tree.display(), name.unwrap_or_default()))
}

/// The version of data/, which has to be that of the Linux half where AHL is put together of packages, as the others have to be those it needs.
fn version(tree: &Path) -> Result<String> {
    let looked = || {
        let of = |name: &str| std::fs::read_to_string(tree.join(name)).unwrap_or_default();
        let version = of("data/version").trim_end().to_string();
        let linux = of("components.txt").lines().find_map(|l| Some(l.strip_prefix("linux ")?.split(' ').next()?.to_string()));
        let wrong = match linux.filter(|l| *l != version) {
            Some(linux) => Some(format!(
                "AHL cannot start: its two halves are of different versions, the Linux half {linux}, the Android half {}. Update all of AHL's packages, or install them again, with the system's package manager.",
                if version.is_empty() { "unknown" } else { &version }
            )),
            None => base::parts::misfit(tree),
        };
        (if version.is_empty() { "unknown".into() } else { version }, wrong)
    };
    let (version, wrong) = looked();
    if wrong.is_none() {
        return Ok(version);
    }
    // (maybe the package manager is at work)
    base::settled::settled(tree, None);
    let (version, wrong) = looked();
    wrong.map_or(Ok(version), |w| Err(Failed::new(w)))
}

fn first_line(all: Vec<u8>) -> OsString {
    OsString::from_vec(all.split(|b| *b == b'\n').next().unwrap_or_default().to_vec())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_data_directory() {
        let of = |named: Option<&str>| data_directory(Path::new("/h/share"), named.map(PathBuf::from));
        assert_eq!(of(None), ("/h/share/ahl".into(), false));
        assert_eq!(of(Some("/x/ahl")), ("/x/ahl".into(), true));
        // as the broker finds what the command that started it has
        let (home, _) = of(None);
        let environment = Layout::at(home, None).environment();
        let home = environment.iter().find(|(n, _)| *n == "AHL_HOME").unwrap().1.to_str().unwrap();
        assert!(!of(Some(home)).1);
    }
}

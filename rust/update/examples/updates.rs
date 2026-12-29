//! updates STILL: the service without `ahl` (tests/updates.sh): AHL_HOME, the tree AHL_TREE, the AppImage's link AHL_LINK or the package's command AHL_COMMAND.
//! updates older A B: is version A before B?

use base::{ended, env, Result};
use std::path::PathBuf;
use update::{Kind, Updates};

fn run() -> Result<()> {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    match args.first().and_then(|a| a.to_str()) {
        Some("update-job") => return update::run_job(&args[1..]),
        Some("older") => std::process::exit((!base::version::older(&args[1].to_string_lossy(), &args[2].to_string_lossy())).into()),
        _ => {}
    }
    let kind = match (env("AHL_LINK"), env("AHL_COMMAND")) {
        (Some(link), _) => Kind::Image(link.into()),
        (_, Some(command)) => Kind::Package(command.into()),
        _ => Kind::None,
    };
    update::serve(&Updates {
        at: &base::layout::Layout::of_environment(),
        tree: &PathBuf::from(env("AHL_TREE").unwrap_or_default()),
        kind,
        starter: "set.tings",
        job: vec![std::env::current_exe().unwrap_or_default().into(), "update-job".into()],
        still: args.first().and_then(|a| a.to_str()?.parse().ok()).unwrap_or(update::STILL),
    })
}

fn main() -> std::process::ExitCode {
    ended("updates", run())
}

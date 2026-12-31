//! AHL's command line (usage.txt).

use crate::install::{self, Apks};
use crate::start::{failed, stop, wrong, Command, Done, End, Input};
use crate::{parts, sha256};
use base::dir::Dir;
use base::{About, Result};
use host::data::Lock;
use host::message::Message;
use host::{data, menu, root, Install, Kind, STARTER};
use rustix::fs::FlockOperation;
use std::ffi::{OsStr, OsString};
use std::fs::File;
use std::io::{IsTerminal, Write};
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::time::{Duration, Instant};

pub const USAGE: &str = include_str!("usage.txt");

pub fn run(args: &[OsString]) -> ExitCode {
    let ahl = match crate::find() {
        Ok(ahl) => ahl,
        Err(e) => {
            eprintln!("ahl: {}", e.text);
            if let (false, Ok(tree)) = (std::io::stderr().is_terminal(), base::env("AHL_TREE").map_or_else(host::tree_of_program, |t| Ok(t.into()))) {
                Message::failed(&e.text).send(&tree);
            }
            return e.status.into();
        }
    };
    // the version, the help and a wrong option: nothing is made or put in order for them
    let mut c = Command::new(&ahl, args, false);
    if let Some(result) = asked(&mut c, args) {
        return c.end(result).into();
    }
    match prepare(&ahl) {
        Err(e) => {
            eprintln!("ahl: {}", e.text);
            e.status.into()
        }
        Ok(first) => {
            let mut c = Command::new(&ahl, args, first);
            let result = command(&mut c, args);
            c.end(result).into()
        }
    }
}

/// The desktop's entries call this AHL from here on, by the link beside the data directory: at a start alone, as another AppImage may only be asked for its version.
pub fn entered(ahl: &Install) -> Result<()> {
    if let Kind::AppImage { file, link } = &ahl.kind {
        if std::fs::read_link(link).ok().as_ref() != Some(file) {
            let new = link.with_extension(format!("AppImage.{}", std::process::id()));
            let _ = std::fs::remove_file(&new);
            std::os::unix::fs::symlink(file, &new).and_then(|_| std::fs::rename(&new, link)).about(link.display())?;
        }
    }
    menu::own_entry(ahl);
    host::entries::call(ahl);
    Ok(())
}

/// The data directory as this AHL has it. true: it is AHL's first start.
pub fn prepare(ahl: &Install) -> Result<bool> {
    let home = &ahl.at.home;
    let up = home.parent().unwrap_or(Path::new("/"));
    std::fs::create_dir_all(up).about(up.display())?;
    let first = !ahl.at.sys.exists();
    // one command at a time, never under a running broker
    let dir = File::open(up).about(up.display())?;
    data::locked(&dir, FlockOperation::LockExclusive).about(up.display())?;
    Dir::top(home)?.chmod(0o700)?; // (what an app leaves there is no other user's to run or read)
    Dir::top(&ahl.at.said)?;
    Dir::top(&ahl.at.outside)?.chmod(0o700)?;
    if !ahl.running() {
        let aside = data::settle(&ahl.at)?;
        // (once, not while an earlier AHL still runs: so by a mark, not by whether outside/ is new)
        let removed = ahl.at.outside.join("earlier-removed");
        if !removed.exists() {
            data::earlier_files(&ahl.at)?;
            std::fs::write(&removed, "").about(removed.display())?;
        }
        if Dir::top(home)?.kind("restore")?.is_some() {
            parts::settle(ahl)?;
        }
        // (after a restore: a backup may have them)
        data::ungroup(&ahl.at)?;
        if let Some(aside) = aside {
            let text =
                format!("The data in {} are of another version of AHL. They are kept unchanged in {}; AHL starts empty.", home.display(), aside.display());
            eprintln!("ahl: {text}");
            if !std::io::stderr().is_terminal() {
                Message::note(&text).show(ahl);
            }
        }
    }
    // (made here: the world only reads there)
    data::lock(&ahl.at.outside.join("cmd.lock"), FlockOperation::NonBlockingLockShared)?;
    // (the sandboxes need them there)
    for d in ["reg", "run", "log", "shell"] {
        ahl.data()?.own(d, 0o777)?;
    }
    Ok(first)
}

/// What is answered without the data directory; None: a command that works with it.
fn asked(c: &mut Command, args: &[OsString]) -> Option<Done<()>> {
    if !args.first()?.as_bytes().starts_with(b"-") {
        return None;
    }
    match read_options(c, args) {
        Ok(None) => Some(println(USAGE.as_bytes())),
        Ok(Some(o)) if matches!(o.mode, Some(("--version", _))) => Some(println(version(c.ahl).as_bytes())),
        Ok(Some(_)) => None,
        Err(e) => Some(Err(e)),
    }
}

fn version(ahl: &Install) -> String {
    let sum: String = sha256::sha256(&ahl.build()).iter().take(6).map(|b| format!("{b:02x}")).collect();
    format!("ahl {} ({sum})\n", ahl.version)
}

fn command(c: &mut Command, args: &[OsString]) -> Done<()> {
    let words: Vec<&str> = args.iter().map(|a| a.to_str().unwrap_or("\u{fffd}")).collect();
    let rest = args.get(1..).unwrap_or_default();
    match &words[..] {
        [] | ["" | "start"] => start_app(c, OsStr::new(STARTER)),
        ["start", ..] => start_app(c, &args[1]),
        ["shortcut", _, _] => {
            c.for_desktop = true;
            c.start()?;
            pass(c, args)
        }
        ["shortcut", ..] => wrong("shortcut PACKAGE ID"),
        ["boot", ..] => {
            c.broker.push(("AHL_BOOT", "1".into()));
            c.start()
        }
        ["headless"] => headless(c, "1280x800"),
        ["headless", "--size", size] if is_size(size, 3) => headless(c, size),
        ["headless", ..] => wrong("headless [--size WxH]"),
        ["screenshot", _] => screenshot(c, &args[1]),
        ["screenshot", ..] => wrong("screenshot FILE"),
        ["install", "--allow-old-target", ..] => install(c, "install", &args[2..], &[], true),
        ["install", ..] => install(c, "install", rest, &[], false),
        ["uninstall" | "clear", ..] => {
            c.start()?;
            pass(c, &args[..args.len().min(2)])
        }
        ["shell", ..] => {
            c.start()?;
            status(c.run(rest, &mut Input::Own, None)?)
        }
        ["list", ..] => {
            c.start()?;
            pass(c, &args[..1])
        }
        ["stop", ..] => {
            stop(c.ahl)?;
            println(b"stopped\n")
        }
        ["backup", "--without-data", _] if parts::is_file_name(&args[2]) => Ok(parts::backup(c.ahl, &args[2], false, &|| end(c.ahl))?),
        ["backup", _] if parts::is_file_name(&args[1]) => Ok(parts::backup(c.ahl, &args[1], true, &|| end(c.ahl))?),
        ["restore", _] if parts::is_file_name(&args[1]) => Ok(parts::restore(c.ahl, &args[1], &|| end(c.ahl))?),
        [what @ ("backup" | "restore"), ..] => wrong(format!("{what} FILE")),
        ["config", "logs", "verbose"] => config(c, &["logs", "verbose"]),
        ["config", "logs", "normal"] => config(c, &["logs"]),
        ["config", ..] => wrong("config logs verbose|normal"),
        ["debug", ..] => debug(c.ahl, rest.first()),
        _ => options(c, args),
    }
}

fn println(text: &[u8]) -> Done<()> {
    let mut out = std::io::stdout();
    Ok(out.write_all(text).and_then(|_| out.flush()).about("the output")?)
}

/// COMMAND... in the world, whose output and exit status are this command's.
fn pass(c: &mut Command, command: &[OsString]) -> Done<()> {
    status(c.run(command, &mut Input::Nothing, None)?)
}

fn status(status: u8) -> Done<()> {
    if status == 0 {
        Ok(())
    } else {
        Err(End::Quiet(status))
    }
}

fn start_app(c: &mut Command, package: &OsStr) -> Done<()> {
    c.for_desktop = true;
    c.broker.push(("AHL_START", package.into()));
    c.start()?;
    pass(c, &["start".into(), package.into()])
}

fn config(c: &mut Command, words: &[&str]) -> Done<()> {
    c.start()?;
    let all: Vec<OsString> = ["config", "put", STARTER].iter().chain(words).map(Into::into).collect();
    pass(c, &all)
}

/// No world runs from here on until the returned lock goes.
fn end(ahl: &Install) -> Result<Lock> {
    stop(ahl)?;
    crate::broker::free_lock(ahl)?.ok_or_else(|| base::Failed::new("the broker still runs"))
}

/// WxH, each with DIGITS to four digits, the first none 0.
fn is_size(size: &str, digits: usize) -> bool {
    let is = |n: &str| (digits..=4).contains(&n.len()) && !n.starts_with('0') && n.bytes().all(|b| b.is_ascii_digit());
    size.split_once('x').is_some_and(|(w, h)| is(w) && is(h))
}

fn headless(c: &mut Command, size: &str) -> Done<()> {
    // (one that has just ended leaves processes for a moment)
    let until = Instant::now() + Duration::from_secs(2);
    while c.ahl.running() && !c.ahl.serving() && Instant::now() < until {
        std::thread::sleep(Duration::from_millis(20));
    }
    if c.ahl.running() {
        return failed(1, "AHL runs already, end it first: ahl stop");
    }
    std::env::remove_var("WAYLAND_DISPLAY");
    std::env::remove_var("DISPLAY");
    c.broker.push(("AHL_HEADLESS", size.into()));
    c.start()?;
    c.await_start(None)?;
    println(format!("ahl: AHL runs without a desktop, its display has {size} pixels\n").as_bytes())
}

fn screenshot(c: &mut Command, file: &OsStr) -> Done<()> {
    if !c.ahl.running() {
        return failed(1, "AHL does not run");
    }
    let mut out = vec![];
    let status = c.run(&["screenshot".into()], &mut Input::Nothing, Some(&mut out))?;
    let picture = Some(&out).filter(|_| status == 0).and_then(|o| base64(o));
    let Some(picture) = picture else { return failed(1, format!("no screenshot: {}", String::from_utf8_lossy(&out).trim_end())) };
    match file == "-" {
        true => println(&picture),
        false => Ok(std::fs::write(file, picture).about(Path::new(file).display())?),
    }
}

fn base64(text: &[u8]) -> Option<Vec<u8>> {
    let mut all = vec![];
    let (mut bits, mut have) = (0u32, 0);
    for b in text.iter().filter(|b| !b.is_ascii_whitespace() && **b != b'=') {
        let six = match b {
            b'A'..=b'Z' => b - b'A',
            b'a'..=b'z' => b - b'a' + 26,
            b'0'..=b'9' => b - b'0' + 52,
            b'+' => 62,
            b'/' => 63,
            _ => return None,
        };
        bits = (bits << 6) | u32::from(six);
        have += 6;
        if have >= 8 {
            have -= 8;
            all.push((bits >> have) as u8);
        }
    }
    Some(all)
}

fn debug(ahl: &Install, package: Option<&OsString>) -> Done<()> {
    let log = ahl.at.log.display();
    let data = ahl.data()?;
    let mut all = format!("broker: {}; log {}/broker.log\n", if ahl.running() { "running" } else { "not running" }, ahl.at.said.display());
    all += &format!("apps: logs in {log}/PACKAGE.log; data in {}/PACKAGE/\n", ahl.at.apps.display());
    let file = package.filter(|p| !p.is_empty() && !p.as_bytes().contains(&b'/')).map(|p| format!("{}.log", p.to_string_lossy()));
    if let Some((file, Some(said))) = file.map(|f| (ahl.at.log.join(&f), data.end_of(&format!("log/{f}"), 1 << 16))) {
        let said = base::plain(&said);
        let lines: Vec<&str> = said.lines().collect();
        all += &format!("--- {} (end)\n", file.display());
        lines[lines.len().saturating_sub(20)..].iter().for_each(|l| all += &format!("{l}\n"));
    }
    let names = |dir: &str| {
        let all = data.below(dir).ok().flatten().and_then(|d| d.names().ok()).unwrap_or_default();
        let mut names: Vec<String> = all.iter().map(|(n, _)| base::plain(n.as_bytes())).collect();
        names.sort();
        names
    };
    all += &format!("recordings (Debug in AHL Settings, on the app's page): {log}/debug\n");
    names("log/debug").iter().for_each(|n| all += &format!("{n}\n"));
    all += "JDWP sockets of the processes of debuggable apps (process -> socket; ahl --debug PACKAGE):\n";
    for n in names("run/jdwp") {
        if let Some(to) = jdwp_socket(ahl, &n) {
            all += &format!("  {n} -> {}\n", to.display());
        }
    }
    println(all.as_bytes())
}

/// What is asked at the terminal; false without one.
fn yes(question: &str) -> bool {
    if !std::io::stdin().is_terminal() || !std::io::stderr().is_terminal() {
        return false;
    }
    eprint!("ahl: {question} [y/N] ");
    let mut answer = String::new();
    std::io::stdin().read_line(&mut answer).is_ok() && answer.starts_with(['y', 'Y'])
}

fn install(c: &mut Command, mode: &str, files: &[OsString], args: &[OsString], allow_old: bool) -> Done<()> {
    if files.is_empty() {
        return wrong("no APK given");
    }
    let mut apks = Apks::read(&files.iter().map(PathBuf::from).collect::<Vec<_>>())?;
    c.start()?;
    let mut allow = allow_old;
    loop {
        let (code, out) = apks.install(c, mode, allow, args)?;
        let why = install::failure(&out);
        let old = why.as_ref().filter(|w| w.starts_with("INSTALL_FAILED_DEPRECATED_SDK_VERSION"));
        // built for an old Android version: installed only when the user says so
        if let (Some(why), false) = (old, allow) {
            let sdk = install::target(why);
            if yes(&format!("the app was built for an old Android version (target SDK {sdk}): it may be unsafe or not work properly. Install it anyway?")) {
                allow = true;
                continue;
            }
        }
        println(&out)?;
        return match why {
            None => status(code),
            Some(why) => Err(install::reason(&why)),
        };
    }
}

/// The options in the order they are given; what they name.
#[derive(Default)]
struct Options {
    mode: Option<(&'static str, OsString)>,
    uri: Option<OsString>,
    purge: bool,
    allow_old: bool,
    rest: Vec<OsString>,
}

const MODES: [&str; 8] = ["--list", "--remove-all", "--setup-aurora", "--setup-microg", "--setup-auth", "--setup-sandbox", "--uninstall", "--version"];

fn read_options(c: &mut Command, args: &[OsString]) -> Done<Option<Options>> {
    let mut o = Options::default();
    let mut args = args.iter();
    while let Some(arg) = args.next() {
        let word = arg.to_str().unwrap_or("\u{fffd}");
        if let Some(mode) = MODES.iter().find(|m| **m == word) {
            if let Some((other, _)) = &o.mode {
                return wrong(format!("{other} and {word}"));
            }
            o.mode = Some((mode, OsString::new()));
            continue;
        }
        match word {
            "--" => {
                o.rest = args.cloned().collect();
                break;
            }
            "--uri" => o.uri = Some(args.next().cloned().map_or_else(|| wrong("--uri needs a link"), Ok)?),
            "--size" => match args.next().filter(|s| s.to_str().is_some_and(|s| is_size(s, 2))) {
                Some(size) => c.with.size = Some(size.clone()),
                None => return wrong("--size needs WxH"),
            },
            "--debug" => c.with.debug = true,
            "--allow-old-target" => o.allow_old = true,
            "--purge" => o.purge = true,
            "--install" | "--remove" => match (&o.mode, args.next()) {
                (None, Some(of)) => o.mode = Some((if word == "--install" { "--install" } else { "--remove" }, of.clone())),
                _ => return wrong(format!("{word} needs one argument")),
            },
            "-h" | "--help" => return Ok(None),
            _ if word.starts_with('-') => return wrong(format!("unknown option {word}")),
            _ => {
                o.rest = std::iter::once(arg).chain(args).cloned().collect();
                break;
            }
        }
    }
    // a menu entry started without a link: the desktop drops its %u, so "--uri %u PACKAGE" arrives as "--uri PACKAGE"
    let has_uri = o.uri.is_some();
    if o.rest.is_empty() {
        if let Some(package) = o.uri.take_if(|u| !u.as_bytes().contains(&b':')) {
            o.rest.push(package);
        }
    }
    let mode = o.mode.as_ref().map(|m| m.0);
    if let Some(m) = mode.filter(|m| has_uri || c.with.size.is_some() || c.with.debug || (!o.rest.is_empty() && *m != "--install")) {
        return wrong(format!("{m} takes no other arguments"));
    }
    if o.purge && !matches!(mode, Some("--remove" | "--remove-all" | "--uninstall")) {
        return wrong("--purge only works with --remove, --remove-all or --uninstall");
    }
    if o.allow_old && !matches!(mode, None | Some("--install")) {
        return wrong("--allow-old-target only works with a file or --install");
    }
    Ok(Some(o))
}

fn options(c: &mut Command, args: &[OsString]) -> Done<()> {
    let Some(o) = read_options(c, args)? else { return println(USAGE.as_bytes()) };
    let Some((mode, arg)) = &o.mode else { return open(c, o) };
    let words = |all: &[&str]| all.iter().map(OsString::from).collect::<Vec<_>>();
    let keep: &[&str] = if o.purge { &[] } else { &["-k"] };
    match *mode {
        "--version" => println(version(c.ahl).as_bytes()),
        "--install" => install(c, "install", &[std::slice::from_ref(arg), &o.rest].concat(), &[], o.allow_old),
        "--list" => {
            c.start()?;
            pass(c, &words(&["list", "-t"]))
        }
        "--remove" => {
            c.start()?;
            pass(c, &[words(&["uninstall"]), words(keep), vec![arg.clone()]].concat())
        }
        "--remove-all" => {
            c.start()?;
            pass(c, &[words(&["remove-all"]), words(keep)].concat())
        }
        "--setup-auth" => println(format!("ahl: {}\n", root::setup_auth(c.ahl)?).as_bytes()),
        "--setup-sandbox" => println(format!("ahl: {}\n", root::setup_sandbox(c.ahl)?).as_bytes()),
        "--uninstall" => uninstall(c.ahl, o.purge),
        app => {
            c.start()?;
            // AHL Settings downloads and installs it; the last line is its outcome
            let mut out = vec![];
            let code = c.run(&words(&["setup", app.trim_start_matches("--setup-")]), &mut Input::Nothing, Some(&mut out))?;
            let said = String::from_utf8_lossy(&out).trim_end_matches('\n').to_string();
            let last = said.rsplit('\n').next().unwrap_or_default();
            if code != 0 {
                return failed(1, last);
            }
            println(format!("{last}\n").as_bytes())
        }
    }
}

fn uninstall(ahl: &Install, purge: bool) -> Done<()> {
    let data = ahl.at.home.display();
    let purge = purge || yes(&format!("also delete the apps and all their data in {data}? This cannot be undone."));
    let _lock = end(ahl)?;
    let file = root::uninstall(ahl, purge, parts::replaced(ahl))?;
    let mut text = "ahl: AHL is removed.".to_string();
    if !purge {
        text += &format!(" Its apps and their data are still in {data}.");
    }
    if let Some(file) = file {
        text += &format!(" You can now delete the file {}", file.display());
    }
    if ahl.kind == Kind::Package {
        text += " Its program is a package of the system: remove it there.";
    }
    println(format!("{text}\n").as_bytes())
}

/// FILE | PACKAGE [-- ARGS]
fn open(c: &mut Command, mut o: Options) -> Done<()> {
    if o.rest.is_empty() {
        return wrong("no APK given");
    }
    let what = o.rest.remove(0);
    if o.rest.first().is_some_and(|a| a == "--") {
        o.rest.remove(0);
    }
    let name = what.to_string_lossy().into_owned();
    if Path::new(&what).is_file() {
        if o.uri.is_some() {
            return wrong("--uri needs a package");
        }
        c.for_desktop = true;
        return install(c, "open", &[what], &o.rest, o.allow_old);
    }
    let bundle = [".apk", ".apks", ".xapk", ".apkm"].iter().any(|e| name.to_lowercase().ends_with(e));
    if name.contains('/') || bundle {
        c.for_desktop = true;
        return failed(3, format!("{name}: no such file"));
    }
    if !is_package(&name) {
        return Err(End::Wrong { text: format!("not installed: {name}"), short: true });
    }
    c.for_desktop = true;
    // a file of the desktop (--uri %u, file:// URI or path): opened here and given as stdin for reading and writing (ahl.Shell.startFile)
    let mut input = Input::Nothing;
    if let Some(f) = o.uri.as_deref().and_then(file_of) {
        let readable = File::options().read(true).write(true).open(&f).or_else(|_| File::open(&f)).ok().filter(|_| f.is_file());
        input = Input::File(readable.map_or_else(|| failed(3, format!("{}: no such file", f.display())), Ok)?);
    }
    c.broker.push(("AHL_START", what.clone()));
    c.start()?;
    let mut command = vec!["start".into(), what];
    command.extend(o.uri);
    command.push("--".into());
    command.extend(o.rest);
    let code = c.run(&command, &mut input, None)?;
    status(code)?;
    if c.with.debug {
        jdwp(c.ahl, &name)?;
    }
    Ok(())
}

/// A name with a dot, as Android has them.
fn is_package(name: &str) -> bool {
    let part = |p: &str| p.starts_with(|c: char| c.is_ascii_alphabetic()) && p.chars().all(|c| c.is_ascii_alphanumeric() || c == '_');
    name.contains('.') && name.split('.').all(part)
}

/// The path of a file: URI, or a path.
fn file_of(uri: &OsStr) -> Option<PathBuf> {
    let uri = uri.as_bytes();
    if uri.starts_with(b"/") {
        return Some(OsStr::from_bytes(uri).into());
    }
    let path = uri.strip_prefix(b"file:")?;
    let path = path.strip_prefix(b"//").unwrap_or(path);
    let path = path.strip_prefix(b"localhost").unwrap_or(path);
    let (mut all, mut at) = (vec![], 0);
    while at < path.len() {
        let hex = path.get(at + 1..at + 3).filter(|_| path[at] == b'%').and_then(|h| std::str::from_utf8(h).ok()).and_then(|h| u8::from_str_radix(h, 16).ok());
        all.push(hex.unwrap_or(path[at]));
        at += if hex.is_some() { 3 } else { 1 };
    }
    Some(OsString::from_vec(all).into())
}

/// Where run/jdwp/PROCESS leads, one of the sockets beside it (their names are process numbers).
fn jdwp_socket(ahl: &Install, process: &str) -> Option<PathBuf> {
    let dir = ahl.at.run.join("jdwp");
    let to = std::fs::read_link(dir.join(process)).ok()?;
    let number = to.file_name()?.to_str().filter(|n| n.bytes().all(|b| b.is_ascii_digit()))?;
    ahl.data().ok()?.socket(&format!("run/jdwp/{number}")).map(|_| dir.join(number))
}

/// The JDWP socket of the app's process (run/jdwp/PROCESS), once the process is there.
fn jdwp(ahl: &Install, process: &str) -> Done<()> {
    let until = Instant::now() + Duration::from_secs(20);
    let socket = loop {
        if let Some(s) = jdwp_socket(ahl, process) {
            break s;
        }
        if Instant::now() > until {
            return failed(1, format!("{process}: no JDWP socket (its process did not start?)"));
        }
        std::thread::sleep(Duration::from_millis(50));
    };
    let socket = socket.display();
    println(
        format!(
            "JDWP of {process} (it waits for a debugger): {socket}\n  e.g. socat TCP-LISTEN:8700,bind=127.0.0.1 UNIX-CONNECT:{socket} & jdb -attach localhost:8700\n  (a TCP port of the host's loopback is open to every app with INTERNET)\n"
        )
        .as_bytes(),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn words() {
        assert!(is_package("a.b_c.D1") && !is_package("a") && !is_package("a..b") && !is_package("1a.b") && !is_package("a.b "));
        assert!(
            is_size("800x600", 2)
                && is_size("10x9999", 2)
                && !is_size("80x600", 3)
                && !is_size("0800x600", 2)
                && !is_size("800x", 2)
                && !is_size("12345x100", 2)
        );
        let file = |u: &str| file_of(OsStr::new(u)).map(|p| p.display().to_string());
        assert_eq!(file("file:///a%20b/%C3%A4"), Some("/a b/ä".into()));
        assert_eq!(file("file://localhost/x%"), Some("/x%".into()));
        assert_eq!((file("/a%20b"), file("https://x")), (Some("/a%20b".into()), None));
        assert_eq!(base64(b"UE5H\nAA==").unwrap(), b"PNG\0");
        assert!(base64(b"no picture: x").is_none());
    }
}

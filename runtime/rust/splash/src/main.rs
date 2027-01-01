//! ahl_splash STATUS TEXT [TIMES GIVEN]: AHL's window of the desktop while the world starts, until the app's first window, and while a backup is written or read: the logo in motion,
//! below it AHL's name and version, which are the picture TEXT (tools/logo-text.py); no other text, what is to be told is a notification (host::message). The file STATUS, open as its standard input, tells how far it is
//! (status.rs): a bar shows it, as the last starts took their time (TIMES, until there is one GIVEN: times.rs).
//! The launcher's activation token (XDG_ACTIVATION_TOKEN) is this window's, the first of the start; for the app's it writes one of its own to its standard output, a line, once the
//! status says `app`.
//! Exit status: 0 it is done, or the window was closed; 1 there is no window (no compositor). It ends with its parent.

#![forbid(unsafe_code)]

mod canvas;
mod logo;
mod scene;
mod status;
mod times;
mod window;

use base::helper::with_parent;
use base::{ended, wait, About, Failed, Result};
use canvas::Grey;
use scene::{Look, Picture, Scene, SIZE};
use status::{Shown, Status, StatusFile};
use std::io::{Read, Write};
use std::os::fd::{AsFd, BorrowedFd};
use std::process::{Child, Command, ExitCode, Stdio};
use std::time::{Duration, Instant};
use times::Times;
use window::Window;

/// AHL's desktop entry and icon.
const ID: &str = "io.github.Jimbambuli.AHL";
/// How long the first picture waits for the desktop's answer whether it is dark.
const LOOK: Duration = Duration::from_millis(100);
/// Between two pictures of the motion, at least.
const FRAME: Duration = Duration::from_millis(33);
/// Seconds in which the bar is most of the way to where it should be.
const SOON: f32 = 0.12;
/// How long the window takes to vanish.
const FADE: Duration = Duration::from_millis(160);
/// A window that nothing happens in is not left on the screen; nor one that says that it failed.
const LONG: Duration = Duration::from_secs(600);
const SHORT: Duration = Duration::from_secs(60);

fn main() -> ExitCode {
    ended("ahl_splash", run())
}

fn run() -> Result<()> {
    // (STATUS is for who looks at the processes)
    let text = std::env::args_os().nth(2).ok_or_else(|| Failed { status: 2, text: "usage: ahl_splash STATUS TEXT [TIMES GIVEN]".into() })?;
    with_parent()?;
    let begun = Instant::now();
    let mut desktop = Desktop::ask();
    let mut file = StatusFile::of_input()?;
    let mut times = std::env::args_os().nth(3).map(|t| Times::read(t.into(), std::env::args_os().nth(4).map(Into::into), begun));
    let (mut shown, mut asked) = told(Shown::BEGIN, &mut file, &mut times)?;
    if shown == Shown::Gone {
        return Ok(()); // (done before it was shown)
    }
    let connection = base::wayland::connect()?;
    let (mut window, mut queue) = Window::open(&connection, SIZE, "AHL", ID, base::env("XDG_ACTIVATION_TOKEN").and_then(|t| t.into_string().ok()))?;
    let mut scene = Scene::new(std::fs::read(text).ok().and_then(|t| Grey::read(&t)).unwrap_or_default());
    let mut heard = begun;
    let mut level = 0.0f32;
    let mut reads = true;
    // the first picture, the last one, the begin of the end
    let (mut first, mut last, mut fading) = (None::<Instant>, None::<Instant>, None::<Instant>);
    loop {
        queue.dispatch_pending(&mut window).about("the compositor")?;
        let now = Instant::now();
        if window.closed || shown == Shown::Failed && window.touched || now >= heard + if shown == Shown::Failed { SHORT } else { LONG } {
            return Ok(());
        }
        if std::mem::take(&mut asked) {
            window.hand_on();
        }
        if let Some(token) = window.handed.take() {
            let _ = writeln!(std::io::stdout(), "{token}"); // (who asked may have ended)
        }
        window.touched = false; // (what was before the mark was not meant for it)
        if shown == Shown::Gone {
            let since = *fading.get_or_insert(now);
            if first.is_none() || !desktop.moves || now >= since + FADE {
                return Ok(());
            }
        }

        let known = desktop.answer.is_none() || now >= begun + LOOK;
        let moves = desktop.moves && shown != Shown::Failed;
        let due = last.map_or(now, |l| l + FRAME);
        if let (Some(size), true, true) = (window.size, window.ready && known, now >= due) {
            let since = *first.get_or_insert(now);
            // (soon where it should be, not at once)
            let to = match (&times, shown) {
                (Some(t), Shown::Going { .. }) => t.level(moves.then_some(now)),
                (None, Shown::Going { share }) => share,
                _ => 1.0,
            };
            level += (to - level).max(0.0) * if moves { 1.0 - (-last.map_or(FRAME, |l| now - l).as_secs_f32() / SOON).exp() } else { 1.0 };
            let picture = Picture {
                size,
                free: size == SIZE,
                scale: window.scale(),
                look: Look { dark: desktop.dark },
                pose: scene.logo().pose(moves.then(|| now - since)),
                shown,
                level,
            };
            let mut rows = scene.draw(picture);
            let (width, height) = (scene.canvas.width, scene.canvas.height);
            let opaque = fading.map_or(255, |f| 255 - ((now - f).as_millis() * 255 / FADE.as_millis()).min(255) as u32);
            if fading.is_some() {
                rows = std::iter::once(0..height).collect();
            }
            let pixels = |r: std::ops::Range<usize>| {
                let part = &scene.canvas.pixels[r.start * width..r.end * width];
                match opaque {
                    255 => part.iter().flat_map(|p| p.to_le_bytes()).collect(),
                    _ => canvas::faded(part, opaque).flat_map(u32::to_le_bytes).collect(),
                }
            };
            if (!rows.is_empty() || window.behind()) && window.show(pixels, (width, height), rows)? {
                last = Some(now);
            }
        }

        queue.flush().about("the compositor")?;
        let Some(reading) = queue.prepare_read() else { continue }; // (events are there already)
        let mut end = heard + if shown == Shown::Failed { SHORT } else { LONG };
        if let Some(f) = fading {
            end = end.min(f + FADE);
        }
        if first.is_none() && !known {
            end = end.min(begun + LOOK);
        }
        if first.is_some() && window.ready && (moves || due > now) {
            end = end.min(due);
        }
        let compositor = reading.connection_fd();
        let mut fds: Vec<BorrowedFd> = vec![compositor.as_fd()];
        fds.extend(reads.then_some(file.as_fd()));
        fds.extend(desktop.fd());
        let ready = wait::any(&fds, Some(end)).about("waiting")?;
        if reads && ready[1].input {
            heard = Instant::now();
            // (a file that cannot be read any more: nothing new comes)
            let app;
            (shown, app) = told(shown, &mut file, &mut times).unwrap_or((Shown::Gone, false));
            asked |= app;
            reads = !matches!(shown, Shown::Failed | Shown::Gone);
        } else if desktop.answer.is_some() && ready[ready.len() - 1].input {
            desktop.read();
        }
        if ready[0].input {
            reading.read().about("the compositor")?;
        }
    }
}

/// What is to be seen after all the file tells now, and whether the app is next.
fn told(shown: Shown, file: &mut StatusFile, times: &mut Option<Times>) -> Result<(Shown, bool)> {
    let lines = file.lines()?;
    if let Some(t) = times {
        let now = Instant::now();
        lines.iter().for_each(|l| t.came(l, now));
    }
    let all = lines.iter().filter_map(|l| Status::read(l)).collect::<Vec<_>>();
    let app = all.contains(&Status::App);
    Ok((all.into_iter().fold(shown, Shown::after), app))
}

/// What the desktop's user has set, asked beside the window: ahl_desktop is the one that speaks with the bus.
struct Desktop {
    /// it has not said it yet
    answer: Option<Child>,
    dark: bool,
    moves: bool,
}

impl Desktop {
    fn ask() -> Desktop {
        let program = std::env::current_exe().unwrap_or_default().with_file_name("ahl_desktop");
        let mut c = Command::new(program);
        c.args(["ask", "3", "look"]).stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null());
        Desktop { answer: c.spawn().ok(), dark: false, moves: true }
    }

    fn fd(&self) -> Option<BorrowedFd<'_>> {
        self.answer.as_ref()?.stdout.as_ref().map(|o| o.as_fd())
    }

    /// The whole answer: it writes it at once and ends.
    fn read(&mut self) {
        let Some(mut child) = self.answer.take() else { return };
        let mut said = String::new();
        let _ = child.stdout.take().map(|o| o.take(1 << 10).read_to_string(&mut said));
        let _ = child.wait();
        self.dark = said.lines().any(|l| l == "dark");
        self.moves = !said.lines().any(|l| l == "still");
    }
}

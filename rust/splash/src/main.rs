//! ahl_splash STATUS VERSION [ICON]: AHL's window of the desktop: its splash screen while the world starts, until the app's first window; the progress of a
//! backup; a message to be read, and a question. It shows icon, name, version and what the file STATUS, open as its standard input, tells (status.rs).
//! Without ICON, an app's, it shows the logo, which moves unless the desktop switched animations off.
//! Exit status: 0 the start is done, or the window was closed; 10 its button was pressed (Cancel, or what a message asks); 1 there is no window
//! (no GTK 3, no display). It ends with its parent.

mod gtk;
mod logo;
mod screen;
mod status;
mod texts;
mod window;

use base::{ended, About, Failed, Result};
use gtk::{Gtk, Timer};
use rustix::process::{getppid, set_parent_process_death_signal, Signal};
use screen::{Screen, Then};
use status::{Status, StatusFile};
use std::cell::Cell;
use std::process::ExitCode;
use std::rc::Rc;
use std::time::Duration;
use window::{Pressed, Window};

/// AHL's desktop entry and icon.
const ID: &str = "io.github.Jimbambuli.AHL";
/// The exit status for a button that was pressed.
const ACT: u8 = 10;
/// How long the settings portal may take.
const PORTAL: Duration = Duration::from_millis(200);

fn main() -> ExitCode {
    let result = run();
    if let Ok(Pressed::Act) = result {
        return ACT.into();
    }
    ended("ahl_splash", result.map(|_| ()))
}

fn run() -> Result<Pressed> {
    let mut args = std::env::args_os().skip(2); // (STATUS is for who looks at the processes)
    let version = args.next().ok_or_else(|| Failed { status: 2, text: "usage: ahl_splash STATUS VERSION [ICON]".into() })?;
    let icon = args.next().map(Into::into);
    end_with_parent()?;
    // the launcher's activation token is the app window's (ahl passes it to the broker), not this one's
    std::env::remove_var("XDG_ACTIVATION_TOKEN");
    std::env::remove_var("DESKTOP_STARTUP_ID");

    let texts = texts::of_desktop();
    let mut file = StatusFile::of_input()?;
    let mut screen = Screen::new(texts);
    if tell(&mut screen, &mut file)? == Then::Ends {
        return Ok(Pressed::Close); // (done before it was shown)
    }
    let gtk = Gtk::new(ID)?;
    // GTK 3 does not follow the desktop's light or dark by itself; 1 dark, 2 light, else the theme's own
    match gtk.portal_number("org.freedesktop.appearance", "color-scheme", PORTAL) {
        Some(1) => gtk.prefer_dark(true),
        Some(2) => gtk.prefer_dark(false),
        _ => {}
    }
    let end = Rc::new(Cell::new(Pressed::Close));
    let pressed = end.clone();
    let mut window = Window::new(gtk, &texts, &version.to_string_lossy(), icon, move |what| {
        pressed.set(what);
        gtk.quit();
    });
    window.show(&screen.shown);
    let mut timer = closes_after(gtk, screen.stays);
    gtk.when_ready(file, move |file| {
        // (a file that cannot be read any more: nothing new comes)
        let then = tell(&mut screen, file).unwrap_or(Then::Ends);
        if then == Then::Ends {
            gtk.quit();
            return false;
        }
        window.show(&screen.shown);
        gtk.cancel(std::mem::replace(&mut timer, closes_after(gtk, screen.stays)));
        !screen.shown.message()
    });
    gtk.run();
    Ok(end.get())
}

/// What the file tells now.
fn tell(screen: &mut Screen, file: &mut StatusFile) -> Result<Then> {
    for line in file.lines()? {
        if Status::read(&line).is_some_and(|s| screen.tell(s) == Then::Ends) {
            return Ok(Then::Ends);
        }
    }
    Ok(Then::GoesOn)
}

/// A window that nothing happens in is not left on the screen.
fn closes_after(gtk: Gtk, time: Duration) -> Timer {
    gtk.after(time, move || {
        gtk.quit();
        false
    })
}

fn end_with_parent() -> Result<()> {
    let parent = getppid();
    set_parent_process_death_signal(Some(Signal::TERM)).about("the end with the parent")?;
    if getppid() != parent {
        return Err(Failed::new("the parent has ended")); // before the signal was set
    }
    Ok(())
}

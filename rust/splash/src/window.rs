//! AHL's window: icon, name, version and what the Screen says.

use crate::gtk::{Align, Gtk, Widget};
use crate::logo;
use crate::screen::{Buttons, Shown};
use crate::texts::{with, Texts};
use std::cell::Cell;
use std::path::PathBuf;
use std::rc::Rc;
use std::time::{Duration, Instant};

/// The narrowest screen of a desktop; a narrower one is a phone's.
const DESKTOP: i32 = 600;
const LOGO: i32 = 150;
const ICON: i32 = 128;
const FRAME: Duration = Duration::from_millis(50);

/// A button was pressed, or the window closed.
#[derive(Clone, Copy, PartialEq)]
pub enum Pressed {
    Close,
    /// Cancel or the message's own button
    Act,
}

pub struct Window {
    gtk: Gtk,
    window: Widget,
    title: Widget,
    step: Widget,
    bar: Widget,
    detail: Widget,
    act: Widget,
    close: Widget,
    cancel: Widget,
    logo: Option<Moving>,
    shown: Option<Shown>,
}

/// The logo, and since when it moves.
struct Moving {
    area: Widget,
    since: Rc<Cell<Option<Instant>>>,
}

impl Window {
    /// ICON: an app's, instead of the logo. PRESSED may be called from GTK's loop only.
    pub fn new(gtk: Gtk, texts: &Texts, version: &str, icon: Option<PathBuf>, pressed: impl Fn(Pressed) + Clone + 'static) -> Window {
        let window = gtk.window("AHL", crate::ID);
        // a phone's shell maximizes a window like every app's only if its size may change
        let phone = gtk.screen_width().filter(|w| *w < DESKTOP);
        window.resizable(phone.is_some());
        window.default_width(phone.unwrap_or(420));
        if phone.is_some() {
            window.maximize();
        }
        window.splash(); // (the keyboard stays where it is until the app's window takes it)
        let closed = pressed.clone();
        window.on_close(move || closed(Pressed::Close));

        let column = gtk.column(10);
        column.align(Align::Fill, if phone.is_some() { Align::Center } else { Align::Fill });
        window.content(column, 32);
        let logo = match icon {
            Some(file) => {
                column.append(app_icon(gtk, file));
                None
            }
            None => {
                let logo = moving_logo(gtk);
                column.append(logo.area);
                Some(logo)
            }
        };
        let add = |w: Widget| {
            column.append(w);
            w
        };
        let name = add(gtk.label(""));
        name.markup("<span size='xx-large' weight='bold'>AHL</span>");
        let version = add(gtk.label(&with(texts.version, version)));
        version.one_line();
        version.class("dim-label");
        let title = add(gtk.label(""));
        title.one_line();
        title.margin_top(12);
        let step = add(gtk.label(""));
        step.one_line();
        step.class("dim-label");
        step.small();
        let bar = add(gtk.progress());
        let detail = add(gtk.label(""));
        detail.paragraph(if phone.is_some() { 32 } else { 48 });
        let button = |text: &str, what: Pressed| {
            let (b, pressed) = (add(gtk.button(text)), pressed.clone());
            b.align(Align::Center, Align::Fill);
            b.on_press(move || pressed(what));
            b
        };
        let act = button("", Pressed::Act);
        act.class("suggested-action");
        let close = button(texts.close, Pressed::Close);
        let cancel = button(texts.cancel, Pressed::Act);
        for w in [name, version, title, column] {
            w.visible(true);
        }
        Window { gtk, window, title, step, bar, detail, act, close, cancel, logo, shown: None }
    }

    pub fn show(&mut self, now: &Shown) {
        if self.shown.as_ref() == Some(now) {
            return;
        }
        self.title.text(&now.title);
        self.step.text(&now.step);
        self.bar.share(now.share);
        self.detail.text(&now.detail);
        if let Buttons::Do(name) = now.buttons {
            self.act.name(name);
        }
        let message = now.message();
        self.step.visible(!message);
        self.bar.visible(!message);
        self.detail.visible(!now.detail.is_empty());
        self.act.visible(matches!(now.buttons, Buttons::Do(_)));
        self.close.visible(message);
        self.cancel.visible(now.buttons == Buttons::Cancel);
        if message {
            // (its buttons by the keyboard, first the one that does nothing; before the text can take the keys)
            self.window.dialog();
            self.close.focus();
            self.detail.selectable();
            if let Some(logo) = &self.logo {
                logo.since.set(None);
                logo.area.draw_again();
            }
        }
        if self.shown.is_none() {
            self.window.visible(true);
            // (its size is there when the loop begins: else GTK draws an empty frame, and the first one a frame's time later)
            self.gtk.sync();
            if !message {
                self.window.unfocus(); // (GTK gave the keys to Cancel)
            }
        }
        self.shown = Some(now.clone());
    }
}

/// The logo, which moves if the desktop wants animations; only its area is drawn again.
fn moving_logo(gtk: Gtk) -> Moving {
    let since = Rc::new(Cell::new(gtk.animations().then(Instant::now)));
    let at = since.clone();
    let area = gtk.drawing(move |c, w, h| logo::draw(c, w, h, at.get().map(|s| s.elapsed())));
    area.size(LOGO, LOGO);
    area.visible(true);
    if since.get().is_some() {
        let moves = since.clone();
        gtk.when_idle_after(FRAME, move || {
            area.draw_again();
            moves.get().is_some()
        });
    }
    Moving { area, since }
}

/// The app's icon, read beside the window: gdk-pixbuf may start a sandbox for it.
fn app_icon(gtk: Gtk, file: PathBuf) -> Widget {
    let image = gtk.image();
    image.size(ICON, ICON);
    image.visible(true);
    if let Ok((post, read)) = base::inbox::inbox() {
        let pictures = gtk.pictures();
        std::thread::spawn(move || post.send(pictures.read(&file, ICON)));
        gtk.when_ready(read, move |read| {
            for picture in read.take().into_iter().flatten() {
                image.picture(picture);
            }
            false
        });
    }
    image
}

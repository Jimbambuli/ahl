//! GTK 3, cairo and GIO: the border to C of this program, as much of them as its window needs. GTK is loaded, not linked: AHL is built without it, and
//! a desktop that has none is told so by an exit status. Every widget has a reference that is never given back, so a Widget is valid to the program's end;
//! Gtk and all it makes stay in the thread that initialised it.

#![allow(unsafe_code)]

use base::{Failed, Result};
use std::ffi::{c_char, c_int, c_uint, c_void, CStr, CString};
use std::marker::PhantomData;
use std::os::fd::{AsFd, AsRawFd};
use std::path::Path;
use std::ptr::{null, null_mut};
use std::time::Duration;

type P = *mut c_void;
type S = *const c_char;

extern "C" {
    fn dlopen(name: S, flags: c_int) -> P;
    fn dlsym(library: P, name: S) -> P;
}
const RTLD_NOW: c_int = 2;

macro_rules! functions {
    ($($name:ident: ($($arg:tt)*) $(-> $result:ty)?;)*) => {
        struct Functions { $($name: unsafe extern "C" fn($($arg)*) $(-> $result)?),* }

        impl Functions {
            fn load() -> Result<Functions> {
                // SAFETY: a name with its end; the library's own initialisers need nothing of this program
                let l = unsafe { dlopen(c"libgtk-3.so.0".as_ptr(), RTLD_NOW) };
                if l.is_null() {
                    return Err(Failed::new("no libgtk-3.so.0"));
                }
                Ok(Functions { $($name: {
                    // SAFETY: a library that is loaded (it finds its dependencies' functions too), a name with its end
                    let f = unsafe { dlsym(l, concat!(stringify!($name), "\0").as_ptr().cast()) };
                    if f.is_null() {
                        return Err(Failed::new(concat!("libgtk-3.so.0 without ", stringify!($name))));
                    }
                    // SAFETY: the headers of GTK 3, cairo and GLib declare the function of this name so
                    unsafe { std::mem::transmute::<P, unsafe extern "C" fn($($arg)*) $(-> $result)?>(f) }
                }),* })
            }
        }
    };
}
functions! {
    gtk_init_check: (P, P) -> c_int;
    gtk_main: ();
    gtk_main_quit: ();
    gtk_settings_get_default: () -> P;
    gtk_window_new: (c_int) -> P;
    gtk_window_set_title: (P, S);
    gtk_window_set_icon_name: (P, S);
    gtk_window_set_titlebar: (P, P);
    gtk_window_set_resizable: (P, c_int);
    gtk_window_set_type_hint: (P, c_int);
    gtk_window_set_position: (P, c_int);
    gtk_window_set_accept_focus: (P, c_int);
    gtk_window_set_focus: (P, P);
    gtk_window_set_default_size: (P, c_int, c_int);
    gtk_window_maximize: (P);
    gtk_box_new: (c_int, c_int) -> P;
    gtk_box_pack_start: (P, P, c_int, c_int, c_uint);
    gtk_container_add: (P, P);
    gtk_container_set_border_width: (P, c_uint);
    gtk_image_new: () -> P;
    gtk_image_set_from_pixbuf: (P, P);
    gtk_drawing_area_new: () -> P;
    gtk_label_new: (S) -> P;
    gtk_label_set_text: (P, S);
    gtk_label_set_markup: (P, S);
    gtk_label_set_attributes: (P, P);
    gtk_label_set_ellipsize: (P, c_int);
    gtk_label_set_line_wrap: (P, c_int);
    gtk_label_set_justify: (P, c_int);
    gtk_label_set_max_width_chars: (P, c_int);
    gtk_label_set_selectable: (P, c_int);
    gtk_progress_bar_new: () -> P;
    gtk_progress_bar_set_fraction: (P, f64);
    gtk_button_new_with_label: (S) -> P;
    gtk_button_set_label: (P, S);
    gtk_widget_set_visible: (P, c_int);
    gtk_widget_set_size_request: (P, c_int, c_int);
    gtk_widget_set_margin_top: (P, c_int);
    gtk_widget_set_halign: (P, c_int);
    gtk_widget_set_valign: (P, c_int);
    gtk_widget_get_style_context: (P) -> P;
    gtk_widget_get_allocated_width: (P) -> c_int;
    gtk_widget_get_allocated_height: (P) -> c_int;
    gtk_widget_queue_draw: (P);
    gtk_widget_grab_focus: (P);
    gtk_style_context_add_class: (P, S);
    gdk_display_get_default: () -> P;
    gdk_display_get_monitor: (P, c_int) -> P;
    gdk_display_sync: (P);
    gdk_monitor_get_geometry: (P, *mut [c_int; 4]);
    gdk_pixbuf_new_from_file_at_size: (S, c_int, c_int, P) -> P;
    pango_attr_list_new: () -> P;
    pango_attr_list_insert: (P, P);
    pango_attr_list_unref: (P);
    pango_attr_scale_new: (f64) -> P;
    g_set_prgname: (S);
    g_object_ref_sink: (P) -> P;
    g_object_unref: (P);
    g_object_get: (P, S, ...);
    g_object_set: (P, S, ...);
    g_signal_connect_data: (P, S, *const c_void, P, P, c_int) -> std::ffi::c_ulong;
    g_timeout_add_full: (c_int, c_uint, Source, P, Destroy) -> c_uint;
    g_unix_fd_add_full: (c_int, c_int, c_uint, unsafe extern "C" fn(c_int, c_uint, P) -> c_int, P, Destroy) -> c_uint;
    g_source_remove: (c_uint) -> c_int;
    g_bus_get_sync: (c_int, P, P) -> P;
    g_dbus_connection_call_sync: (P, S, S, S, S, P, S, c_int, c_int, P, P) -> P;
    g_variant_new_string: (S) -> P;
    g_variant_new_tuple: (*const P, usize) -> P;
    g_variant_is_of_type: (P, S) -> c_int;
    g_variant_get_child_value: (P, usize) -> P;
    g_variant_get_variant: (P) -> P;
    g_variant_get_uint32: (P) -> u32;
    g_variant_unref: (P);
    cairo_save: (P);
    cairo_restore: (P);
    cairo_translate: (P, f64, f64);
    cairo_scale: (P, f64, f64);
    cairo_rotate: (P, f64);
    cairo_new_path: (P);
    cairo_new_sub_path: (P);
    cairo_move_to: (P, f64, f64);
    cairo_line_to: (P, f64, f64);
    cairo_curve_to: (P, f64, f64, f64, f64, f64, f64);
    cairo_close_path: (P);
    cairo_arc: (P, f64, f64, f64, f64, f64);
    cairo_fill: (P);
    cairo_stroke: (P);
    cairo_set_line_width: (P, f64);
    cairo_set_line_cap: (P, c_int);
    cairo_set_source_rgba: (P, f64, f64, f64, f64);
    cairo_set_source: (P, P);
    cairo_pattern_create_linear: (f64, f64, f64, f64) -> P;
    cairo_pattern_add_color_stop_rgb: (P, f64, f64, f64, f64);
    cairo_pattern_destroy: (P);
}
type Source = unsafe extern "C" fn(P) -> c_int;
type Destroy = Option<unsafe extern "C" fn(P)>;

/// TEXT for C: without NULs, which would end it.
fn c(text: &str) -> CString {
    CString::new(text.replace('\0', "")).unwrap_or_default()
}

/// GTK, initialised in this thread.
#[derive(Clone, Copy)]
pub struct Gtk {
    f: &'static Functions,
    here: PhantomData<*const ()>,
}

/// A call of a C function that has no conditions but valid arguments.
macro_rules! call {
    ($s:expr, $name:ident($($arg:expr),*)) => {
        // SAFETY: the thread is GTK's (Gtk is not Send), the objects are alive (Widget) and of the type the function takes, texts have their end
        unsafe { ($s.f.$name)($($arg),*) }
    };
}

#[derive(Clone, Copy)]
#[repr(i32)]
pub enum Align {
    Fill = 0,
    Center = 3,
}

const HORIZONTAL: c_int = 0;
const VERTICAL: c_int = 1;
const ELLIPSIZE_END: c_int = 3;
const JUSTIFY_CENTER: c_int = 2;
const WINDOW_TOPLEVEL: c_int = 0;
const HINT_DIALOG: c_int = 1;
const HINT_SPLASHSCREEN: c_int = 4;
const POSITION_CENTER: c_int = 1;
const SCALE_SMALL: f64 = 1.0 / 1.2; // pango: PANGO_SCALE_SMALL
const PRIORITY_DEFAULT: c_int = 0;
const PRIORITY_LOW: c_int = 300;
const IO_IN: c_uint = 1;

impl Gtk {
    /// ID: the program's name for the desktop (Wayland: the app ID). An error: no GTK or no display.
    pub fn new(id: &str) -> Result<Gtk> {
        let gtk = Gtk { f: Box::leak(Box::new(Functions::load()?)), here: PhantomData };
        call!(gtk, g_set_prgname(c(id).as_ptr()));
        if call!(gtk, gtk_init_check(null_mut(), null_mut())) == 0 {
            return Err(Failed::new("no display"));
        }
        Ok(gtk)
    }

    /// Until quit().
    pub fn run(self) {
        call!(self, gtk_main());
    }
    pub fn quit(self) {
        call!(self, gtk_main_quit());
    }

    fn widget(self, made: P) -> Widget {
        Widget { f: self.f, at: call!(self, g_object_ref_sink(made)), here: PhantomData }
    }

    /// AHL's window, without a title bar of the theme.
    pub fn window(self, title: &str, icon: &str) -> Widget {
        let w = self.widget(call!(self, gtk_window_new(WINDOW_TOPLEVEL)));
        call!(w, gtk_window_set_title(w.at, c(title).as_ptr()));
        call!(w, gtk_window_set_icon_name(w.at, c(icon).as_ptr()));
        // (one of its own that is never shown: an empty one took the theme's style)
        let none = self.widget(call!(self, gtk_box_new(HORIZONTAL, 0)));
        call!(w, gtk_window_set_titlebar(w.at, none.at));
        none.visible(false);
        call!(w, gtk_window_set_position(w.at, POSITION_CENTER));
        w
    }
    pub fn column(self, spacing: i32) -> Widget {
        self.widget(call!(self, gtk_box_new(VERTICAL, spacing)))
    }
    pub fn label(self, text: &str) -> Widget {
        self.widget(call!(self, gtk_label_new(c(text).as_ptr())))
    }
    pub fn button(self, text: &str) -> Widget {
        self.widget(call!(self, gtk_button_new_with_label(c(text).as_ptr())))
    }
    pub fn progress(self) -> Widget {
        self.widget(call!(self, gtk_progress_bar_new()))
    }
    pub fn image(self) -> Widget {
        self.widget(call!(self, gtk_image_new()))
    }
    /// An area that DRAW draws, with its width and height.
    pub fn drawing(self, draw: impl Fn(&Canvas, f64, f64) + 'static) -> Widget {
        type Draw = (Widget, Box<dyn Fn(&Canvas, f64, f64)>);
        unsafe extern "C" fn on_draw(_: P, cairo: P, data: P) -> c_int {
            // SAFETY: DATA is the Draw below, which is never freed; cairo's context is valid during the call
            let (area, draw) = unsafe { &*data.cast::<Draw>() };
            let size = (call!(area, gtk_widget_get_allocated_width(area.at)), call!(area, gtk_widget_get_allocated_height(area.at)));
            draw(&Canvas { f: area.f, at: cairo }, size.0.into(), size.1.into());
            0
        }
        let area = self.widget(call!(self, gtk_drawing_area_new()));
        let data: Box<Draw> = Box::new((area, Box::new(draw)));
        area.connect(c"draw", on_draw as *const c_void, Box::into_raw(data).cast());
        area
    }

    /// Until the desktop has answered to all so far.
    pub fn sync(self) {
        call!(self, gdk_display_sync(self.display()));
    }

    /// (there is one: gtk_init_check)
    fn display(self) -> P {
        call!(self, gdk_display_get_default())
    }

    /// The width of the first screen, in logical pixels.
    pub fn screen_width(self) -> Option<i32> {
        let monitor = call!(self, gdk_display_get_monitor(self.display(), 0));
        if monitor.is_null() {
            return None;
        }
        let mut place = [0; 4];
        call!(self, gdk_monitor_get_geometry(monitor, &mut place));
        Some(place[2]).filter(|w| *w > 0)
    }

    /// Does the desktop want animations?
    pub fn animations(self) -> bool {
        let mut on: c_int = 1;
        let end: S = null();
        let settings = call!(self, gtk_settings_get_default());
        call!(self, g_object_get(settings, c"gtk-enable-animations".as_ptr(), &mut on as *mut c_int, end));
        on != 0
    }

    pub fn prefer_dark(self, dark: bool) {
        let (dark, end): (c_int, S) = (dark.into(), null());
        let settings = call!(self, gtk_settings_get_default());
        call!(self, g_object_set(settings, c"gtk-application-prefer-dark-theme".as_ptr(), dark, end));
    }

    /// The settings portal's NAME in the namespace SPACE, a number: only if the portal runs, and it has LIMIT to answer.
    pub fn portal_number(self, space: &str, name: &str, limit: Duration) -> Option<u32> {
        const SESSION: c_int = 2;
        const NO_AUTO_START: c_int = 1;
        let bus = call!(self, g_bus_get_sync(SESSION, null_mut(), null_mut()));
        if bus.is_null() {
            return None;
        }
        // (the call takes the tuple, the tuple its texts)
        let texts = [space, name].map(|t| call!(self, g_variant_new_string(c(t).as_ptr())));
        let asked = call!(self, g_variant_new_tuple(texts.as_ptr(), texts.len()));
        let (portal, path) = (c"org.freedesktop.portal.Desktop".as_ptr(), c"/org/freedesktop/portal/desktop".as_ptr());
        let (interface, read, answer) = (c"org.freedesktop.portal.Settings".as_ptr(), c"Read".as_ptr(), c"(v)".as_ptr());
        let limit = limit.as_millis() as c_int;
        let told = call!(self, g_dbus_connection_call_sync(bus, portal, path, interface, read, asked, answer, NO_AUTO_START, limit, null_mut(), null_mut()));
        call!(self, g_object_unref(bus));
        if told.is_null() {
            return None;
        }
        let mut value = call!(self, g_variant_get_child_value(told, 0));
        call!(self, g_variant_unref(told));
        // (Read wraps it twice)
        while call!(self, g_variant_is_of_type(value, c"v".as_ptr())) != 0 {
            let inner = call!(self, g_variant_get_variant(value));
            call!(self, g_variant_unref(value));
            value = inner;
        }
        let number = (call!(self, g_variant_is_of_type(value, c"u".as_ptr())) != 0).then(|| call!(self, g_variant_get_uint32(value)));
        call!(self, g_variant_unref(value));
        number
    }

    /// F after TIME, again and again as long as it says true.
    pub fn after(self, time: Duration, f: impl FnMut() -> bool + 'static) -> Timer {
        self.timer(PRIORITY_DEFAULT, time, Box::new(f))
    }
    /// The same when there is nothing else to do.
    pub fn when_idle_after(self, time: Duration, f: impl FnMut() -> bool + 'static) -> Timer {
        self.timer(PRIORITY_LOW, time, Box::new(f))
    }
    fn timer(self, priority: c_int, time: Duration, f: Box<dyn FnMut() -> bool>) -> Timer {
        type Fun = Box<dyn FnMut() -> bool>;
        unsafe extern "C" fn on_time(data: P) -> c_int {
            // SAFETY: DATA is the Fun below; GLib does not call a source while it runs, and frees it after its last run
            (unsafe { &mut *data.cast::<Fun>() })().into()
        }
        let data = Box::into_raw(Box::new(f)).cast();
        Timer(call!(self, g_timeout_add_full(priority, time.as_millis() as c_uint, on_time, data, Some(free::<Fun>))))
    }
    pub fn cancel(self, timer: Timer) {
        call!(self, g_source_remove(timer.0));
    }

    /// F whenever WHAT has something to read, as long as it says true.
    pub fn when_ready<T: AsFd + 'static>(self, what: T, f: impl FnMut(&mut T) -> bool + 'static) {
        type Fun<T> = (T, Box<dyn FnMut(&mut T) -> bool>);
        unsafe extern "C" fn on_ready<T>(_: c_int, _: c_uint, data: P) -> c_int {
            // SAFETY: as in timer()
            let (what, f) = unsafe { &mut *data.cast::<Fun<T>>() };
            f(what).into()
        }
        let fd = what.as_fd().as_raw_fd();
        let data = Box::into_raw(Box::<Fun<T>>::new((what, Box::new(f)))).cast();
        call!(self, g_unix_fd_add_full(PRIORITY_DEFAULT, fd, IO_IN, on_ready::<T>, data, Some(free::<Fun<T>>)));
    }

    /// What reads a picture in another thread.
    pub fn pictures(self) -> Pictures {
        Pictures(self.f)
    }
}

unsafe extern "C" fn free<T>(data: P) {
    // SAFETY: DATA is a Box<T> that its source had, which has ended
    drop(unsafe { Box::from_raw(data.cast::<T>()) });
}

pub struct Timer(c_uint);

/// gdk-pixbuf, which any thread may use.
pub struct Pictures(&'static Functions);

/// A picture that is read; its one reference may change the thread.
pub struct Picture(P);
// SAFETY: a pixbuf's reference count is atomic, and nobody changes the picture
unsafe impl Send for Picture {}

impl Pictures {
    /// The picture FILE within SIZE x SIZE.
    pub fn read(&self, file: &Path, size: i32) -> Option<Picture> {
        let file = CString::new(file.as_os_str().as_encoded_bytes()).ok()?;
        // SAFETY: a path with its end; no error is asked for
        let p = unsafe { (self.0.gdk_pixbuf_new_from_file_at_size)(file.as_ptr(), size, size, null_mut()) };
        (!p.is_null()).then_some(Picture(p))
    }
}

#[derive(Clone, Copy)]
pub struct Widget {
    f: &'static Functions,
    at: P,
    here: PhantomData<*const ()>,
}

impl Widget {
    fn connect(&self, signal: &CStr, f: *const c_void, data: P) {
        call!(self, g_signal_connect_data(self.at, signal.as_ptr(), f, data, null_mut(), 0));
    }
    pub fn visible(&self, on: bool) {
        call!(self, gtk_widget_set_visible(self.at, on.into()));
    }
    pub fn size(&self, width: i32, height: i32) {
        call!(self, gtk_widget_set_size_request(self.at, width, height));
    }
    pub fn margin_top(&self, margin: i32) {
        call!(self, gtk_widget_set_margin_top(self.at, margin));
    }
    pub fn align(&self, horizontal: Align, vertical: Align) {
        call!(self, gtk_widget_set_halign(self.at, horizontal as c_int));
        call!(self, gtk_widget_set_valign(self.at, vertical as c_int));
    }
    pub fn class(&self, name: &str) {
        let style = call!(self, gtk_widget_get_style_context(self.at));
        call!(self, gtk_style_context_add_class(style, c(name).as_ptr()));
    }
    /// The keys go to it.
    pub fn focus(&self) {
        call!(self, gtk_widget_grab_focus(self.at));
    }
    pub fn draw_again(&self) {
        call!(self, gtk_widget_queue_draw(self.at));
    }
}

/// Of a window.
impl Widget {
    pub fn resizable(&self, on: bool) {
        call!(self, gtk_window_set_resizable(self.at, on.into()));
    }
    pub fn default_width(&self, width: i32) {
        call!(self, gtk_window_set_default_size(self.at, width, -1));
    }
    pub fn maximize(&self) {
        call!(self, gtk_window_maximize(self.at));
    }
    /// To be looked at: the keyboard stays where it is.
    pub fn splash(&self) {
        call!(self, gtk_window_set_type_hint(self.at, HINT_SPLASHSCREEN));
        call!(self, gtk_window_set_accept_focus(self.at, 0));
    }
    /// To be answered, from here on.
    pub fn dialog(&self) {
        call!(self, gtk_window_set_type_hint(self.at, HINT_DIALOG));
        call!(self, gtk_window_set_accept_focus(self.at, 1));
    }
    /// The keys go to nothing in it.
    pub fn unfocus(&self) {
        call!(self, gtk_window_set_focus(self.at, null_mut()));
    }
    /// F when the user closes it; it stays until the program ends.
    pub fn on_close(&self, f: impl Fn() + 'static) {
        unsafe extern "C" fn on_delete(_: P, _: P, data: P) -> c_int {
            // SAFETY: DATA is the function below, which is never freed
            (unsafe { &*data.cast::<Box<dyn Fn()>>() })();
            1
        }
        self.connect(c"delete-event", on_delete as *const c_void, function(f));
    }
    pub fn content(&self, child: Widget, border: u32) {
        call!(self, gtk_container_add(self.at, child.at));
        call!(self, gtk_container_set_border_width(child.at, border));
    }
}

/// Of a column.
impl Widget {
    pub fn append(&self, child: Widget) {
        call!(self, gtk_box_pack_start(self.at, child.at, 0, 0, 0));
    }
}

/// Of a label.
impl Widget {
    pub fn text(&self, text: &str) {
        call!(self, gtk_label_set_text(self.at, c(text).as_ptr()));
    }
    /// MARKUP: this program's own, never another's text
    pub fn markup(&self, markup: &'static str) {
        call!(self, gtk_label_set_markup(self.at, c(markup).as_ptr()));
    }
    /// A text too long for the window ends with "…".
    pub fn one_line(&self) {
        call!(self, gtk_label_set_ellipsize(self.at, ELLIPSIZE_END));
    }
    /// Lines of about WIDTH characters, centred.
    pub fn paragraph(&self, width: i32) {
        call!(self, gtk_label_set_line_wrap(self.at, 1));
        call!(self, gtk_label_set_justify(self.at, JUSTIFY_CENTER));
        call!(self, gtk_label_set_max_width_chars(self.at, width));
    }
    /// Its text can be selected and copied.
    pub fn selectable(&self) {
        call!(self, gtk_label_set_selectable(self.at, 1));
    }
    pub fn small(&self) {
        let list = call!(self, pango_attr_list_new());
        let small = call!(self, pango_attr_scale_new(SCALE_SMALL));
        call!(self, pango_attr_list_insert(list, small));
        call!(self, gtk_label_set_attributes(self.at, list));
        call!(self, pango_attr_list_unref(list));
    }
}

/// Of a progress bar, a button, an image.
impl Widget {
    pub fn share(&self, share: f64) {
        call!(self, gtk_progress_bar_set_fraction(self.at, share));
    }
    pub fn name(&self, text: &str) {
        call!(self, gtk_button_set_label(self.at, c(text).as_ptr()));
    }
    pub fn on_press(&self, f: impl Fn() + 'static) {
        unsafe extern "C" fn on_clicked(_: P, data: P) {
            // SAFETY: as in on_close()
            (unsafe { &*data.cast::<Box<dyn Fn()>>() })();
        }
        self.connect(c"clicked", on_clicked as *const c_void, function(f));
    }
    pub fn picture(&self, picture: Picture) {
        call!(self, gtk_image_set_from_pixbuf(self.at, picture.0));
        call!(self, g_object_unref(picture.0));
    }
}

/// F as the data of a signal, for as long as the program runs.
fn function(f: impl Fn() + 'static) -> P {
    Box::into_raw(Box::<Box<dyn Fn()>>::new(Box::new(f))).cast()
}

/// Cairo's context while a widget is drawn.
pub struct Canvas {
    f: &'static Functions,
    at: P,
}

#[derive(Clone, Copy)]
pub struct Colour(pub u8, pub u8, pub u8);

impl Colour {
    fn parts(self) -> [f64; 3] {
        [self.0, self.1, self.2].map(|v| f64::from(v) / 255.0)
    }
}

/// A gradient from top to bottom.
pub struct Gradient {
    f: &'static Functions,
    at: P,
}

impl Drop for Gradient {
    fn drop(&mut self) {
        call!(self, cairo_pattern_destroy(self.at));
    }
}

/// A part of a path.
pub enum Op {
    M(f64, f64),
    L(f64, f64),
    C(f64, f64, f64, f64, f64, f64),
    Z,
}

impl Canvas {
    /// What DRAW draws, moved, turned and scaled by what it does first; nothing of that stays.
    pub fn within(&self, draw: impl FnOnce()) {
        call!(self, cairo_save(self.at));
        draw();
        call!(self, cairo_restore(self.at));
    }
    pub fn translate(&self, x: f64, y: f64) {
        call!(self, cairo_translate(self.at, x, y));
    }
    pub fn scale(&self, x: f64, y: f64) {
        call!(self, cairo_scale(self.at, x, y));
    }
    pub fn rotate(&self, degrees: f64) {
        call!(self, cairo_rotate(self.at, degrees.to_radians()));
    }
    pub fn path(&self, path: &[Op]) {
        call!(self, cairo_new_sub_path(self.at));
        for op in path {
            match *op {
                Op::M(x, y) => call!(self, cairo_move_to(self.at, x, y)),
                Op::L(x, y) => call!(self, cairo_line_to(self.at, x, y)),
                Op::C(x1, y1, x2, y2, x, y) => call!(self, cairo_curve_to(self.at, x1, y1, x2, y2, x, y)),
                Op::Z => call!(self, cairo_close_path(self.at)),
            }
        }
    }
    /// A part of a circle around X, Y, in degrees.
    pub fn arc(&self, x: f64, y: f64, radius: f64, from: f64, to: f64) {
        call!(self, cairo_new_path(self.at));
        call!(self, cairo_arc(self.at, x, y, radius, from.to_radians(), to.to_radians()));
    }
    pub fn gradient(&self, from: (f64, Colour), to: (f64, Colour)) -> Gradient {
        let g = Gradient { f: self.f, at: call!(self, cairo_pattern_create_linear(0.0, from.0, 0.0, to.0)) };
        for (at, colour) in [(0.0, from.1), (1.0, to.1)] {
            let [r, gr, b] = colour.parts();
            call!(self, cairo_pattern_add_color_stop_rgb(g.at, at, r, gr, b));
        }
        g
    }
    pub fn colour(&self, colour: Colour, opacity: f64) {
        let [r, g, b] = colour.parts();
        call!(self, cairo_set_source_rgba(self.at, r, g, b, opacity));
    }
    pub fn colours(&self, gradient: &Gradient) {
        call!(self, cairo_set_source(self.at, gradient.at));
    }
    /// Lines with round ends.
    pub fn line(&self, width: f64) {
        const ROUND: c_int = 1;
        call!(self, cairo_set_line_width(self.at, width));
        call!(self, cairo_set_line_cap(self.at, ROUND));
    }
    pub fn fill(&self) {
        call!(self, cairo_fill(self.at));
    }
    pub fn stroke(&self) {
        call!(self, cairo_stroke(self.at));
    }
}

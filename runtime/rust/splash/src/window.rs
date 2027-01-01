//! The window at the compositor: its size and scale, the pictures' memory, and who closes it.

use base::{About, Failed, Result};
use rustix::fs::{ftruncate, memfd_create, MemfdFlags};
use std::fs::File;
use std::ops::Range;
use std::os::fd::AsFd;
use std::os::unix::fs::FileExt;
use wayland_client::protocol::{
    wl_buffer, wl_callback, wl_compositor, wl_keyboard, wl_output, wl_pointer, wl_registry, wl_seat, wl_shm, wl_shm_pool, wl_surface, wl_touch,
};
use wayland_client::{delegate_noop, Connection, Dispatch, EventQueue, QueueHandle, WEnum};
use wayland_protocols::wp::cursor_shape::v1::client::{wp_cursor_shape_device_v1, wp_cursor_shape_manager_v1};
use wayland_protocols::wp::fractional_scale::v1::client::{wp_fractional_scale_manager_v1, wp_fractional_scale_v1};
use wayland_protocols::wp::viewporter::client::{wp_viewport, wp_viewporter};
use wayland_protocols::xdg::activation::v1::client::{xdg_activation_token_v1, xdg_activation_v1};
use wayland_protocols::xdg::decoration::zv1::client::{zxdg_decoration_manager_v1, zxdg_toplevel_decoration_v1};
use wayland_protocols::xdg::shell::client::{xdg_surface, xdg_toplevel, xdg_wm_base};

/// The narrowest screen of a desktop; a narrower one is a phone's, whose windows fill it.
const DESKTOP: i32 = 600;
/// One is shown, one is drawn, one the compositor has not given back yet.
const PICTURES: usize = 3;
/// Escape, Enter and space, by the kernel's codes
const CLOSING_KEYS: [u32; 3] = [1, 28, 57];

#[derive(Default)]
struct Globals {
    compositor: Option<wl_compositor::WlCompositor>,
    shm: Option<wl_shm::WlShm>,
    base: Option<xdg_wm_base::XdgWmBase>,
    scales: Option<wp_fractional_scale_manager_v1::WpFractionalScaleManagerV1>,
    viewports: Option<wp_viewporter::WpViewporter>,
    decorations: Option<zxdg_decoration_manager_v1::ZxdgDecorationManagerV1>,
    cursors: Option<wp_cursor_shape_manager_v1::WpCursorShapeManagerV1>,
    activation: Option<xdg_activation_v1::XdgActivationV1>,
}

/// The first screen.
#[derive(Default)]
struct Screen {
    output: Option<wl_output::WlOutput>,
    pixels: (i32, i32),
    turned: bool,
    scale: i32,
}

struct Picture {
    memory: File,
    buffer: wl_buffer::WlBuffer,
    free: bool,
    /// the rows that are older than the canvas
    old: Vec<Range<usize>>,
}

pub struct Window {
    all: QueueHandle<Window>,
    globals: Globals,
    screen: Screen,
    surface: Option<wl_surface::WlSurface>,
    viewport: Option<wp_viewport::WpViewport>,
    /// the size it has where the compositor leaves it that
    own: (i32, i32),
    /// logical; none: the compositor has not said yet that the window may show
    pub size: Option<(i32, i32)>,
    asked: (i32, i32),
    /// the compositor's, in 1/120
    fraction: Option<u32>,
    /// the compositor wants the next picture
    pub ready: bool,
    /// somebody closed the window
    pub closed: bool,
    /// a click or a key was there
    pub touched: bool,
    pictures: Vec<Picture>,
    pictures_size: (usize, usize),
    /// the rows that changed since the last picture was handed over
    changed: Vec<Range<usize>>,
    /// the launcher's activation token, until the first picture
    token: Option<String>,
    seat: Option<wl_seat::WlSeat>,
    /// the keyboard is on the window, since this serial
    focus: Option<u32>,
    /// the answer to hand_on
    pub handed: Option<String>,
}

impl Window {
    /// NAME: the title; ID: the desktop entry; TOKEN: the launcher's (xdg-activation-v1).
    pub fn open(connection: &Connection, own: (i32, i32), name: &str, id: &str, token: Option<String>) -> Result<(Window, EventQueue<Window>)> {
        let mut queue = connection.new_event_queue();
        let all = queue.handle();
        connection.display().get_registry(&all, ());
        let mut w = Window {
            all: all.clone(),
            globals: Globals::default(),
            screen: Screen::default(),
            surface: None,
            viewport: None,
            own,
            size: None,
            asked: (0, 0),
            fraction: None,
            ready: true,
            closed: false,
            touched: false,
            pictures: vec![],
            pictures_size: (0, 0),
            changed: vec![],
            token,
            seat: None,
            focus: None,
            handed: None,
        };
        queue.roundtrip(&mut w).about("the compositor")?;
        queue.roundtrip(&mut w).about("the compositor")?; // (what the screen is)
        let g = &w.globals;
        let (Some(compositor), Some(base), Some(_)) = (&g.compositor, &g.base, &g.shm) else { return Err(Failed::new("the compositor has no windows")) };
        let surface = compositor.create_surface(&all, ());
        if let (Some(scales), Some(viewports)) = (&g.scales, &g.viewports) {
            scales.get_fractional_scale(&surface, &all, ());
            w.viewport = Some(viewports.get_viewport(&surface, &all, ()));
        }
        let toplevel = base.get_xdg_surface(&surface, &all, ()).get_toplevel(&all, ());
        toplevel.set_title(name.into());
        toplevel.set_app_id(id.into());
        if let Some(d) = &g.decorations {
            d.get_toplevel_decoration(&toplevel, &all, ()).set_mode(zxdg_toplevel_decoration_v1::Mode::ClientSide);
        }
        let s = &w.screen;
        let across = if s.turned { s.pixels.1 } else { s.pixels.0 } / s.scale.max(1);
        if (1..DESKTOP).contains(&across) {
            toplevel.set_maximized();
        } else {
            toplevel.set_min_size(own.0, own.1);
            toplevel.set_max_size(own.0, own.1);
        }
        surface.commit();
        w.surface = Some(surface);
        Ok((w, queue))
    }

    /// For the app's window, which takes this one's place: a token as the launcher's, which is good for one window. Empty: the user is at another window.
    pub fn hand_on(&mut self) {
        if let Some(unused) = self.token.take() {
            self.handed = Some(unused);
            return;
        }
        let (Some(activation), Some(seat), Some(surface), Some(serial)) = (&self.globals.activation, &self.seat, &self.surface, self.focus) else {
            self.handed = Some(String::new());
            return;
        };
        let token = activation.get_activation_token(&self.all, ());
        token.set_serial(serial, seat);
        token.set_surface(surface);
        token.commit();
    }

    /// Pixels per logical one; before the compositor says it, the screen's.
    pub fn scale(&self) -> f32 {
        self.fraction.map_or(self.screen.scale.max(1) as f32, |f| f as f32 / 120.0)
    }

    /// The compositor had all pictures when one was to be shown.
    pub fn behind(&self) -> bool {
        !self.changed.is_empty()
    }

    /// Hands over a picture, of WIDTH x HEIGHT; ROWS changed since the last call, PIXELS are the bytes of some. False: the compositor has all pictures, later.
    pub fn show(&mut self, pixels: impl Fn(Range<usize>) -> Vec<u8>, (width, height): (usize, usize), rows: Vec<Range<usize>>) -> Result<bool> {
        let (Some(surface), Some(shm), Some(size)) = (&self.surface, &self.globals.shm, self.size) else { return Ok(false) };
        if self.pictures_size != (width, height) {
            self.pictures.drain(..).for_each(|p| p.buffer.destroy());
            self.pictures_size = (width, height);
            self.changed.clear();
        }
        self.pictures.iter_mut().for_each(|p| p.old.extend(rows.iter().cloned()));
        self.changed.extend(rows);
        let stride = width * 4;
        let place = match self.pictures.iter().position(|p| p.free) {
            Some(place) => place,
            None if self.pictures.len() >= PICTURES => return Ok(false),
            None => {
                let memory = memfd_create(c"ahl-splash", MemfdFlags::CLOEXEC).about("memory")?;
                ftruncate(&memory, (stride * height) as u64).about("memory")?;
                let pool = shm.create_pool(memory.as_fd(), (stride * height) as i32, &self.all, ());
                let buffer = pool.create_buffer(0, width as i32, height as i32, stride as i32, wl_shm::Format::Argb8888, &self.all, ());
                pool.destroy();
                self.pictures.push(Picture { memory: memory.into(), buffer, free: true, old: std::iter::once(0..height).collect() });
                self.pictures.len() - 1
            }
        };
        let picture = &mut self.pictures[place];
        for r in picture.old.drain(..) {
            picture.memory.write_all_at(&pixels(r.clone()), (r.start * stride) as u64).about("memory")?;
        }
        picture.free = false;
        // before the first picture: the compositor decides with it when it shows the window
        if let (Some(token), Some(activation)) = (self.token.take(), &self.globals.activation) {
            activation.activate(token, surface);
        }
        surface.attach(Some(&picture.buffer), 0, 0);
        for r in self.changed.drain(..) {
            surface.damage_buffer(0, r.start as i32, width as i32, (r.end - r.start) as i32);
        }
        match &self.viewport {
            Some(v) => v.set_destination(size.0, size.1),
            None => surface.set_buffer_scale(self.scale() as i32),
        }
        surface.frame(&self.all, ());
        self.ready = false;
        surface.commit();
        Ok(true)
    }
}

impl Dispatch<wl_registry::WlRegistry, ()> for Window {
    fn event(w: &mut Self, r: &wl_registry::WlRegistry, e: wl_registry::Event, _: &(), _: &Connection, all: &QueueHandle<Self>) {
        let wl_registry::Event::Global { name, interface, version } = e else { return };
        let g = &mut w.globals;
        match interface.as_str() {
            "wl_compositor" => g.compositor = Some(r.bind(name, version.min(4), all, ())),
            "wl_shm" => g.shm = Some(r.bind(name, 1, all, ())),
            "xdg_wm_base" => g.base = Some(r.bind(name, 1, all, ())),
            "wp_fractional_scale_manager_v1" => g.scales = Some(r.bind(name, 1, all, ())),
            "wp_viewporter" => g.viewports = Some(r.bind(name, 1, all, ())),
            "zxdg_decoration_manager_v1" => g.decorations = Some(r.bind(name, 1, all, ())),
            "wp_cursor_shape_manager_v1" => g.cursors = Some(r.bind(name, 1, all, ())),
            "xdg_activation_v1" => g.activation = Some(r.bind(name, 1, all, ())),
            "wl_output" if w.screen.output.is_none() => w.screen.output = Some(r.bind(name, version.min(2), all, ())),
            "wl_seat" => w.seat = Some(r.bind(name, 1, all, ())),
            _ => {}
        }
    }
}

impl Dispatch<wl_output::WlOutput, ()> for Window {
    fn event(w: &mut Self, _: &wl_output::WlOutput, e: wl_output::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        match e {
            wl_output::Event::Geometry { transform: WEnum::Value(t), .. } => w.screen.turned = u32::from(t) % 2 == 1,
            wl_output::Event::Mode { flags: WEnum::Value(f), width, height, .. } if f.contains(wl_output::Mode::Current) => w.screen.pixels = (width, height),
            wl_output::Event::Scale { factor } => w.screen.scale = factor,
            _ => {}
        }
    }
}

impl Dispatch<xdg_wm_base::XdgWmBase, ()> for Window {
    fn event(_: &mut Self, base: &xdg_wm_base::XdgWmBase, e: xdg_wm_base::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        if let xdg_wm_base::Event::Ping { serial } = e {
            base.pong(serial);
        }
    }
}

impl Dispatch<xdg_toplevel::XdgToplevel, ()> for Window {
    fn event(w: &mut Self, _: &xdg_toplevel::XdgToplevel, e: xdg_toplevel::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        match e {
            xdg_toplevel::Event::Configure { width, height, .. } => w.asked = (width, height),
            xdg_toplevel::Event::Close => w.closed = true,
            _ => {}
        }
    }
}

impl Dispatch<xdg_surface::XdgSurface, ()> for Window {
    fn event(w: &mut Self, surface: &xdg_surface::XdgSurface, e: xdg_surface::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        if let xdg_surface::Event::Configure { serial } = e {
            surface.ack_configure(serial);
            let or = |asked: i32, own: i32| if asked > 0 { asked } else { own };
            w.size = Some((or(w.asked.0, w.own.0), or(w.asked.1, w.own.1)));
        }
    }
}

impl Dispatch<wp_fractional_scale_v1::WpFractionalScaleV1, ()> for Window {
    fn event(w: &mut Self, _: &wp_fractional_scale_v1::WpFractionalScaleV1, e: wp_fractional_scale_v1::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        if let wp_fractional_scale_v1::Event::PreferredScale { scale } = e {
            w.fraction = Some(scale);
        }
    }
}

impl Dispatch<wl_buffer::WlBuffer, ()> for Window {
    fn event(w: &mut Self, buffer: &wl_buffer::WlBuffer, _: wl_buffer::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        w.pictures.iter_mut().filter(|p| p.buffer == *buffer).for_each(|p| p.free = true);
    }
}

impl Dispatch<wl_callback::WlCallback, ()> for Window {
    fn event(w: &mut Self, _: &wl_callback::WlCallback, _: wl_callback::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        w.ready = true;
    }
}

impl Dispatch<wl_seat::WlSeat, ()> for Window {
    fn event(_: &mut Self, seat: &wl_seat::WlSeat, e: wl_seat::Event, _: &(), _: &Connection, all: &QueueHandle<Self>) {
        let wl_seat::Event::Capabilities { capabilities: WEnum::Value(has) } = e else { return };
        if has.contains(wl_seat::Capability::Pointer) {
            seat.get_pointer(all, ());
        }
        if has.contains(wl_seat::Capability::Keyboard) {
            seat.get_keyboard(all, ());
        }
        if has.contains(wl_seat::Capability::Touch) {
            seat.get_touch(all, ());
        }
    }
}

impl Dispatch<wl_pointer::WlPointer, ()> for Window {
    fn event(w: &mut Self, pointer: &wl_pointer::WlPointer, e: wl_pointer::Event, _: &(), _: &Connection, all: &QueueHandle<Self>) {
        match e {
            wl_pointer::Event::Enter { serial, .. } => {
                if let Some(c) = &w.globals.cursors {
                    let device = c.get_pointer(pointer, all, ());
                    device.set_shape(serial, wp_cursor_shape_device_v1::Shape::Default);
                    device.destroy();
                }
            }
            wl_pointer::Event::Button { state: WEnum::Value(wl_pointer::ButtonState::Pressed), .. } => w.touched = true,
            _ => {}
        }
    }
}

impl Dispatch<wl_keyboard::WlKeyboard, ()> for Window {
    fn event(w: &mut Self, _: &wl_keyboard::WlKeyboard, e: wl_keyboard::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        match e {
            wl_keyboard::Event::Enter { serial, .. } => w.focus = Some(serial),
            wl_keyboard::Event::Leave { .. } => w.focus = None,
            wl_keyboard::Event::Key { key, state: WEnum::Value(wl_keyboard::KeyState::Pressed), .. } => w.touched |= CLOSING_KEYS.contains(&key),
            _ => {}
        }
    }
}

impl Dispatch<wl_touch::WlTouch, ()> for Window {
    fn event(w: &mut Self, _: &wl_touch::WlTouch, e: wl_touch::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        w.touched |= matches!(e, wl_touch::Event::Down { .. });
    }
}

impl Dispatch<xdg_activation_token_v1::XdgActivationTokenV1, ()> for Window {
    fn event(
        w: &mut Self,
        t: &xdg_activation_token_v1::XdgActivationTokenV1,
        e: xdg_activation_token_v1::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        if let xdg_activation_token_v1::Event::Done { token } = e {
            w.handed = Some(token);
            t.destroy();
        }
    }
}

delegate_noop!(Window: ignore wl_compositor::WlCompositor);
delegate_noop!(Window: ignore wl_surface::WlSurface);
delegate_noop!(Window: ignore wl_shm::WlShm);
delegate_noop!(Window: ignore wl_shm_pool::WlShmPool);
delegate_noop!(Window: ignore wp_fractional_scale_manager_v1::WpFractionalScaleManagerV1);
delegate_noop!(Window: ignore wp_viewporter::WpViewporter);
delegate_noop!(Window: ignore wp_viewport::WpViewport);
delegate_noop!(Window: ignore zxdg_decoration_manager_v1::ZxdgDecorationManagerV1);
delegate_noop!(Window: ignore zxdg_toplevel_decoration_v1::ZxdgToplevelDecorationV1);
delegate_noop!(Window: ignore wp_cursor_shape_manager_v1::WpCursorShapeManagerV1);
delegate_noop!(Window: ignore wp_cursor_shape_device_v1::WpCursorShapeDeviceV1);
delegate_noop!(Window: ignore xdg_activation_v1::XdgActivationV1);

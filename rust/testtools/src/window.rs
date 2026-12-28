//! A window of one colour. The state of a program that has one hands its events on: `window!(State)`, and AsMut<Window>.

use base::{Failed, Result};
use rustix::fs::{ftruncate, memfd_create, MemfdFlags};
use std::fs::File;
use std::io::Write;
use std::os::fd::AsFd;
use wayland_client::protocol::{wl_buffer, wl_compositor, wl_registry, wl_shm, wl_shm_pool, wl_surface};
use wayland_client::{Connection, Dispatch, Proxy, QueueHandle};
use wayland_protocols::xdg::shell::client::{xdg_surface, xdg_toplevel, xdg_wm_base};

pub struct Window {
    size: i32,
    colour: u32,
    compositor: Option<wl_compositor::WlCompositor>,
    shm: Option<wl_shm::WlShm>,
    base: Option<xdg_wm_base::XdgWmBase>,
    pub surface: Option<wl_surface::WlSurface>,
    pub toplevel: Option<xdg_toplevel::XdgToplevel>,
    pub shown: bool,
    pub closed: bool,
}

impl Window {
    /// SIZE x SIZE in COLOUR (0xRRGGBB): one that no test app shows
    pub fn new(size: i32, colour: u32) -> Window {
        Window { size, colour, compositor: None, shm: None, base: None, surface: None, toplevel: None, shown: false, closed: false }
    }

    /// Takes what a window needs of the compositor's globals.
    pub fn global<D>(&mut self, registry: &wl_registry::WlRegistry, name: u32, interface: &str, all: &QueueHandle<D>)
    where
        D: Dispatch<wl_compositor::WlCompositor, ()> + Dispatch<wl_shm::WlShm, ()> + Dispatch<xdg_wm_base::XdgWmBase, ()> + 'static,
    {
        match interface {
            "wl_compositor" => self.compositor = Some(registry.bind(name, 4, all, ())),
            "wl_shm" => self.shm = Some(registry.bind(name, 1, all, ())),
            "xdg_wm_base" => self.base = Some(registry.bind(name, 1, all, ())),
            _ => {}
        }
    }

    /// The window with NAME as its app ID and title; it is there once `shown` is set.
    pub fn open<D>(&mut self, name: &str, all: &QueueHandle<D>) -> Result<()>
    where
        D: Dispatch<wl_surface::WlSurface, ()> + Dispatch<xdg_surface::XdgSurface, ()> + Dispatch<xdg_toplevel::XdgToplevel, ()> + 'static,
    {
        let (Some(compositor), Some(base), Some(_)) = (&self.compositor, &self.base, &self.shm) else { return Err(Failed::new("globals missing")) };
        let surface = compositor.create_surface(all, ());
        let toplevel = base.get_xdg_surface(&surface, all, ()).get_toplevel(all, ());
        toplevel.set_app_id(name.into());
        toplevel.set_title(name.into());
        surface.commit();
        (self.surface, self.toplevel) = (Some(surface), Some(toplevel));
        Ok(())
    }

    fn draw<D>(&mut self, all: &QueueHandle<D>) -> std::io::Result<()>
    where
        D: Dispatch<wl_shm_pool::WlShmPool, ()> + Dispatch<wl_buffer::WlBuffer, ()> + 'static,
    {
        let (Some(shm), Some(surface)) = (&self.shm, &self.surface) else { return Ok(()) };
        if !self.shown {
            let (n, bytes) = (self.size, self.size * self.size * 4);
            let memory = memfd_create(c"window", MemfdFlags::CLOEXEC)?;
            ftruncate(&memory, bytes as u64)?;
            File::from(memory.try_clone()?).write_all(&self.colour.to_le_bytes().repeat((n * n) as usize))?;
            let pool = shm.create_pool(memory.as_fd(), bytes, all, ());
            let buffer = pool.create_buffer(0, n, n, n * 4, wl_shm::Format::Xrgb8888, all, ());
            surface.attach(Some(&buffer), 0, 0);
            surface.damage(0, 0, n, n);
            self.shown = true;
        }
        surface.commit();
        Ok(())
    }
}

impl<D> Dispatch<xdg_wm_base::XdgWmBase, (), D> for Window
where
    D: Dispatch<xdg_wm_base::XdgWmBase, ()>,
{
    fn event(_: &mut D, base: &xdg_wm_base::XdgWmBase, e: xdg_wm_base::Event, _: &(), _: &Connection, _: &QueueHandle<D>) {
        if let xdg_wm_base::Event::Ping { serial } = e {
            base.pong(serial);
        }
    }
}

impl<D> Dispatch<xdg_surface::XdgSurface, (), D> for Window
where
    D: Dispatch<xdg_surface::XdgSurface, ()> + Dispatch<wl_shm_pool::WlShmPool, ()> + Dispatch<wl_buffer::WlBuffer, ()> + AsMut<Window> + 'static,
{
    fn event(d: &mut D, surface: &xdg_surface::XdgSurface, e: xdg_surface::Event, _: &(), _: &Connection, all: &QueueHandle<D>) {
        if let xdg_surface::Event::Configure { serial } = e {
            surface.ack_configure(serial);
            if let Err(e) = d.as_mut().draw(all) {
                eprintln!("the window: {e}");
            }
        }
    }
}

impl<D> Dispatch<xdg_toplevel::XdgToplevel, (), D> for Window
where
    D: Dispatch<xdg_toplevel::XdgToplevel, ()> + AsMut<Window>,
{
    fn event(d: &mut D, _: &xdg_toplevel::XdgToplevel, e: xdg_toplevel::Event, _: &(), _: &Connection, _: &QueueHandle<D>) {
        d.as_mut().closed |= matches!(e, xdg_toplevel::Event::Close);
    }
}

/// Is SURFACE the window's?
impl PartialEq<wl_surface::WlSurface> for Window {
    fn eq(&self, surface: &wl_surface::WlSurface) -> bool {
        self.surface.as_ref().is_some_and(|s| s.id() == surface.id())
    }
}

#[macro_export]
macro_rules! window {
    ($state:ty) => {
        wayland_client::delegate_dispatch!($state: [wayland_protocols::xdg::shell::client::xdg_wm_base::XdgWmBase: ()] => $crate::window::Window);
        wayland_client::delegate_dispatch!($state: [wayland_protocols::xdg::shell::client::xdg_surface::XdgSurface: ()] => $crate::window::Window);
        wayland_client::delegate_dispatch!($state: [wayland_protocols::xdg::shell::client::xdg_toplevel::XdgToplevel: ()] => $crate::window::Window);
        wayland_client::delegate_noop!($state: ignore wayland_client::protocol::wl_compositor::WlCompositor);
        wayland_client::delegate_noop!($state: ignore wayland_client::protocol::wl_surface::WlSurface);
        wayland_client::delegate_noop!($state: ignore wayland_client::protocol::wl_shm::WlShm);
        wayland_client::delegate_noop!($state: ignore wayland_client::protocol::wl_shm_pool::WlShmPool);
        wayland_client::delegate_noop!($state: ignore wayland_client::protocol::wl_buffer::WlBuffer);
        impl AsMut<$crate::window::Window> for $state {
            fn as_mut(&mut self) -> &mut $crate::window::Window {
                &mut self.window
            }
        }
    };
}

//! testlaunch APP_ID: a launcher of the desktop (a menu, a dock). A window of 64x64; once it has the keyboard it asks for an activation token for
//! APP_ID (xdg-activation-v1) as a launcher does for the program it starts: with its focus's serial, the seat and its surface (what KWin and Mutter
//! check). Prints "token TOKEN", then stays: its window is the active one until another is activated. Its log: stderr.

#![forbid(unsafe_code)]

use base::{About, Failed, Result};
use std::io::Write;
use std::process::ExitCode;
use testtools::window::Window;
use wayland_client::protocol::{wl_keyboard, wl_registry, wl_seat};
use wayland_client::{delegate_noop, Connection, Dispatch, QueueHandle, WEnum};
use wayland_protocols::xdg::activation::v1::client::{xdg_activation_token_v1 as token, xdg_activation_v1 as activation};

struct State {
    app: String,
    window: Window,
    seat: Option<wl_seat::WlSeat>,
    keyboard: Option<wl_keyboard::WlKeyboard>,
    activation: Option<activation::XdgActivationV1>,
    asked: bool,
}
testtools::window!(State);

fn log(text: impl std::fmt::Display) {
    eprint!("{}", testtools::line("testlaunch", text));
}

fn main() -> ExitCode {
    base::ended("testlaunch", run())
}

fn run() -> Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [app] = &args[..] else { return Err(Failed { status: 2, text: "usage: testlaunch APP_ID".into() }) };
    let window = Window::new(64, 0x3f1f7f);
    let mut state = State { app: app.clone(), window, seat: None, keyboard: None, activation: None, asked: false };
    let connection = base::wayland::connect()?;
    let mut queue = connection.new_event_queue();
    let all = queue.handle();
    connection.display().get_registry(&all, ());
    queue.roundtrip(&mut state).about("the globals")?;
    if state.seat.is_none() || state.activation.is_none() {
        return Err(Failed { status: 2, text: "no wl_seat or xdg_activation_v1".into() });
    }
    state.window.open("testlaunch", &all).map_err(|e| Failed { status: 2, ..e })?;
    let mut shown = false;
    while !state.window.closed && queue.blocking_dispatch(&mut state).is_ok() {
        if state.window.shown && !std::mem::replace(&mut shown, true) {
            log("shown");
        }
    }
    Ok(())
}

impl Dispatch<wl_registry::WlRegistry, ()> for State {
    fn event(s: &mut Self, r: &wl_registry::WlRegistry, e: wl_registry::Event, _: &(), _: &Connection, all: &QueueHandle<Self>) {
        let wl_registry::Event::Global { name, interface, .. } = e else { return };
        match interface.as_str() {
            "wl_seat" if s.seat.is_none() => s.seat = Some(r.bind(name, 1, all, ())),
            "xdg_activation_v1" => s.activation = Some(r.bind(name, 1, all, ())),
            _ => s.window.global(r, name, &interface, all),
        }
    }
}

impl Dispatch<wl_seat::WlSeat, ()> for State {
    fn event(s: &mut Self, seat: &wl_seat::WlSeat, e: wl_seat::Event, _: &(), _: &Connection, all: &QueueHandle<Self>) {
        if let wl_seat::Event::Capabilities { capabilities: WEnum::Value(has) } = e {
            if has.contains(wl_seat::Capability::Keyboard) && s.keyboard.is_none() {
                s.keyboard = Some(seat.get_keyboard(all, ()));
            }
        }
    }
}

impl Dispatch<wl_keyboard::WlKeyboard, ()> for State {
    fn event(s: &mut Self, _: &wl_keyboard::WlKeyboard, e: wl_keyboard::Event, _: &(), _: &Connection, all: &QueueHandle<Self>) {
        match e {
            wl_keyboard::Event::Enter { serial, surface, .. } => {
                log("keyboard focus");
                let (Some(activation), Some(seat)) = (&s.activation, &s.seat) else { return };
                if s.window != surface || std::mem::replace(&mut s.asked, true) {
                    return;
                }
                let token = activation.get_activation_token(all, ());
                token.set_serial(serial, seat);
                token.set_surface(&surface);
                token.set_app_id(s.app.clone());
                token.commit();
            }
            wl_keyboard::Event::Leave { .. } => log("keyboard focus lost"),
            _ => {}
        }
    }
}

impl Dispatch<token::XdgActivationTokenV1, ()> for State {
    fn event(s: &mut Self, t: &token::XdgActivationTokenV1, e: token::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        if let token::Event::Done { token } = e {
            println!("token {token}");
            let _ = std::io::stdout().flush();
            log(format_args!("token {token} for {}", s.app));
            t.destroy();
        }
    }
}
delegate_noop!(State: ignore activation::XdgActivationV1);

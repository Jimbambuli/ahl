//! testim: an input method (zwp_input_method_v1, the protocol KWin speaks to the one it starts with --inputmethod; Maliit, plasma-keyboard, IBus and
//! Fcitx use the same). Logs what the focused text field reports to the file $TESTIM_LOG (else to stderr) and composes once, on the first activation:
//! preedit "ü", preedit "üb", commit "über", then the 2 bytes before the cursor deleted and "erall" committed ("überall").

#![forbid(unsafe_code)]

use base::{Failed, Result};
use std::fmt::Display;
use std::fs::File;
use std::io::Write;
use std::process::ExitCode;
use std::time::{Duration, Instant};
use wayland_client::protocol::wl_registry;
use wayland_client::{event_created_child, Connection, Dispatch, Proxy, QueueHandle};
use wayland_protocols::wp::input_method::zv1::client::zwp_input_method_context_v1::{self as context, ZwpInputMethodContextV1 as Context};
use wayland_protocols::wp::input_method::zv1::client::zwp_input_method_v1::{self as method, ZwpInputMethodV1 as Method};

/// What is composed next.
#[derive(Clone, Copy)]
enum Next {
    Preedit(&'static str),
    Commit,
    Correct,
}

struct State {
    log: Box<dyn Write>,
    method: Option<Method>,
    field: Option<Context>,
    serial: u32,
    activations: u32,
    begun: bool,
    next: Option<(Next, Instant)>,
}

impl State {
    fn say(&mut self, text: impl Display) {
        let _ = self.log.write_all(testtools::line("testim", text).as_bytes()).and_then(|_| self.log.flush());
    }

    fn then(&mut self, next: Next, ms: u64) {
        self.next = Some((next, Instant::now() + Duration::from_millis(ms)));
    }

    fn compose(&mut self, next: Next) {
        let Some(field) = self.field.clone() else { return };
        match next {
            Next::Preedit(text) => {
                field.preedit_cursor(text.len() as i32);
                field.preedit_string(self.serial, text.into(), text.into());
                self.say(format_args!("sent preedit \"{text}\""));
                self.then(if text == "ü" { Next::Preedit("üb") } else { Next::Commit }, 400);
            }
            Next::Commit => {
                // (an empty preedit first: KWin otherwise commits the last one's text again on the next reset)
                field.preedit_string(self.serial, String::new(), String::new());
                field.commit_string(self.serial, "über".into());
                self.say("sent commit \"über\"");
                self.then(Next::Correct, 800);
            }
            Next::Correct => {
                field.delete_surrounding_text(-2, 2); // (in bytes: "er")
                field.commit_string(self.serial, "erall".into());
                self.say("sent delete 2 before, commit \"erall\"");
            }
        }
    }
}

fn main() -> ExitCode {
    let file = base::env("TESTIM_LOG").and_then(|f| File::options().append(true).create(true).open(f).ok());
    let log: Box<dyn Write> = file.map_or_else(|| Box::new(std::io::stderr()) as _, |f| Box::new(f) as _);
    let mut state = State { log, method: None, field: None, serial: 0, activations: 0, begun: false, next: None };
    let Err(failed) = run(&mut state);
    state.say(&failed.text);
    failed.status.into()
}

fn run(state: &mut State) -> Result<std::convert::Infallible> {
    let connection = base::wayland::connect().map_err(|_| Failed::new("no display"))?;
    let mut queue = connection.new_event_queue();
    connection.display().get_registry(&queue.handle(), ());
    let gone = |_| Failed { status: 0, text: "display gone".into() };
    queue.roundtrip(state).map_err(|e| gone(e.to_string()))?;
    let bound = state.method.is_some();
    state.say(format_args!("started, zwp_input_method_v1 {}", if bound { "bound" } else { "NOT offered" }));
    if !bound {
        return Err(Failed { status: 2, text: "nothing to do".into() });
    }
    loop {
        testtools::dispatch(&mut queue, state, state.next.map(|(_, at)| at)).map_err(|e| gone(e.text))?;
        if let Some((next, _)) = state.next.take_if(|(_, at)| *at <= Instant::now()) {
            state.compose(next);
        }
    }
}

impl Dispatch<wl_registry::WlRegistry, ()> for State {
    fn event(s: &mut Self, r: &wl_registry::WlRegistry, e: wl_registry::Event, _: &(), _: &Connection, all: &QueueHandle<Self>) {
        match e {
            wl_registry::Event::Global { name, interface, .. } if interface == "zwp_input_method_v1" => s.method = Some(r.bind(name, 1, all, ())),
            _ => {}
        }
    }
}

impl Dispatch<Method, ()> for State {
    fn event(s: &mut Self, _: &Method, e: method::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        match e {
            method::Event::Activate { id } => {
                if let Some(before) = s.field.replace(id) {
                    before.destroy();
                }
                s.activations += 1;
                s.say(format!("activate #{}", s.activations));
            }
            method::Event::Deactivate { context } => {
                s.say("deactivate");
                s.field.take_if(|f| f.id() == context.id());
                context.destroy();
            }
            _ => {}
        }
    }
    event_created_child!(State, Method, [method::EVT_ACTIVATE_OPCODE => (Context, ())]);
}

impl Dispatch<Context, ()> for State {
    fn event(s: &mut Self, _: &Context, e: context::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        match e {
            context::Event::SurroundingText { text, cursor, anchor } => s.say(format_args!("surrounding_text \"{text}\" cursor={cursor} anchor={anchor}")),
            context::Event::Reset => s.say("reset"),
            context::Event::ContentType { hint, purpose } => s.say(format_args!("content_type hint=0x{hint:x} purpose={purpose}")),
            context::Event::InvokeAction { button, index } => s.say(format_args!("invoke_action {button} {index}")),
            context::Event::PreferredLanguage { language } => s.say(format_args!("preferred_language {language}")),
            context::Event::CommitState { serial } => {
                s.serial = serial;
                s.say(format_args!("commit_state serial={serial}"));
                if s.activations == 1 && !s.begun {
                    s.begun = true;
                    s.then(Next::Preedit("ü"), 400);
                }
            }
            _ => {}
        }
    }
}

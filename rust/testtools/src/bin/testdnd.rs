//! testdnd [--ft] [--move] [--clip [--image|--file]] TEXT...: a program of the desktop with drag and drop, like a file manager or an editor. A brown window
//! of 100x100 (app ID testdnd); its log, to stderr, says what happens. The TEXTs are one, parted by spaces.
//! A press on its left part starts a drag that offers TEXT to copy, as text/plain;charset=utf-8 and text/plain; file://PATH and https://... also as
//! text/uri-list. A press on its right part (x >= 60) moves the window: tests place it beside an app's that way.
//! What is dropped on it: a FileTransfer with --ft ("received transfer LINE (N files, PATH)"), else links ("received file LINE (URI)", "received links URI"),
//! else text ("received TEXT"). LINE: the file's first.
//!   --ft    files also as a FileTransfer of the document portal (application/vnd.portal.filetransfer), and taken so
//!   --move  drags offer copy and move, drops ask for move first; the action that is left: "action N" as source, "drop action N" as target (1 copy, 2 move)
//!   --clip  no drags, the clipboard: once it has the keyboard, TEXT is the selection (also as UTF8_STRING, and as text/html <i>TEXT</i>), and it logs another
//!           program's while it has the keyboard ("selection text|html|uris|image/png ...", "selection none"). --image: the PNG file TEXT; --file: the file TEXT

#![forbid(unsafe_code)]

use base::bus::{body, zvariant, Bus, Call, CallError, Which, LIMIT};
use base::{About, Failed, Result};
use rustix::fs::{Mode, OFlags};
use std::collections::HashMap;
use std::fs::File;
use std::io::{BufRead, BufReader, Read, Write};
use std::process::ExitCode;
use testtools::window::Window;
use wayland_client::protocol::wl_data_device_manager::DndAction;
use wayland_client::protocol::{wl_data_device, wl_data_device_manager, wl_data_offer, wl_data_source, wl_keyboard, wl_pointer, wl_registry, wl_seat};
use wayland_client::{delegate_noop, event_created_child, Connection, Dispatch, Proxy, QueueHandle, WEnum};

const TEXT: &str = "text/plain;charset=utf-8";
const PLAIN: &str = "text/plain";
const HTML: &str = "text/html";
const LINKS: &str = "text/uri-list";
const PNG: &str = "image/png";
const TRANSFER: &str = "application/vnd.portal.filetransfer";
/// A selection that is longer is cut.
const LONGEST: u64 = 4 << 20;

fn log(text: impl std::fmt::Display) {
    eprint!("{}", testtools::line("testdnd", text));
}

/// What is done with the text.
#[derive(Clone, Copy, PartialEq, Debug)]
enum Does {
    Drag,
    Clip,
    ClipImage,
    ClipFile,
}

#[derive(PartialEq, Debug)]
struct Args {
    transfer: bool,
    moves: bool,
    does: Does,
    text: String,
}

impl Args {
    fn read(args: impl Iterator<Item = String>) -> Args {
        let mut args = args.peekable();
        let mut flag = |name: &str| args.next_if(|a| a == name).is_some();
        let (transfer, moves) = (flag("--ft"), flag("--move"));
        let does = match flag("--clip") {
            false => Does::Drag,
            true if flag("--image") => Does::ClipImage,
            true if flag("--file") => Does::ClipFile,
            true => Does::Clip,
        };
        let text = args.collect::<Vec<_>>().join(" ");
        Args { transfer, moves, does, text: if text.is_empty() { "testdnd".into() } else { text } }
    }

    /// The types TEXT is offered as.
    fn types(&self, transfer: bool) -> Vec<&'static str> {
        let transfer = transfer.then_some(TRANSFER);
        match self.does {
            Does::Drag => {
                let links = ["file://", "https://"].iter().any(|l| self.text.starts_with(l)).then_some(LINKS);
                transfer.into_iter().chain(links).chain([TEXT, PLAIN]).collect()
            }
            Does::Clip => vec![TEXT, PLAIN, "UTF8_STRING", HTML],
            Does::ClipImage => vec![PNG],
            Does::ClipFile => [LINKS].into_iter().chain(transfer).collect(),
        }
    }

    /// TEXT as one of them; KEY: the FileTransfer's.
    fn content(&self, of: &str, key: Option<&str>) -> Vec<u8> {
        match of {
            TRANSFER => key.unwrap_or_default().into(),
            LINKS if self.does == Does::ClipFile => format!("file://{}\r\n", self.text).into(),
            LINKS => self.text.split(' ').map(|l| format!("{l}\r\n")).collect::<String>().into(),
            HTML => format!("<i>{}</i>", self.text).into(),
            PNG => std::fs::read(&self.text).unwrap_or_default(),
            _ => self.text.clone().into(),
        }
    }
}

/// The document portal's FileTransfers.
struct Transfers {
    bus: Bus<()>,
    /// the one of the files that are offered; it lives as long as the connection
    key: Option<String>,
}

impl Transfers {
    fn call(&mut self, method: &str, with: &(impl serde::Serialize + zvariant::DynamicType)) -> std::result::Result<base::bus::Message, CallError> {
        let (portal, path) = ("org.freedesktop.portal.Documents", "/org/freedesktop/portal/documents");
        self.bus.ask(Call::new(portal, path, "org.freedesktop.portal.FileTransfer", method), with)
    }

    fn offer(&mut self, files: &[&str]) -> std::result::Result<(), CallError> {
        let options = HashMap::from([("autostop", zvariant::Value::from(false))]);
        let key: String = body(&self.call("StartTransfer", &(options,))?)?;
        let mut fds = vec![];
        for f in files {
            match rustix::fs::open(*f, OFlags::PATH | OFlags::CLOEXEC, Mode::empty()) {
                Ok(fd) => fds.push(zvariant::Fd::from(fd)),
                Err(_) => log(format_args!("filetransfer: {f} not there")),
            }
        }
        self.call("AddFiles", &(&key, fds, HashMap::<&str, zvariant::Value>::new()))?;
        log(format_args!("filetransfer key {key}"));
        self.key = Some(key);
        Ok(())
    }

    /// The files of another program's.
    fn files(&mut self, key: &str) -> std::result::Result<Vec<String>, CallError> {
        body(&self.call("RetrieveFiles", &(key, HashMap::<&str, zvariant::Value>::new()))?)
    }
}

/// The first line of the file PATH.
fn first_line(path: &str) -> String {
    let mut line = vec![];
    match File::open(path).and_then(|f| BufReader::new(f).take(256).read_until(b'\n', &mut line)) {
        Ok(_) => String::from_utf8_lossy(&line).trim_end_matches(['\r', '\n']).into(),
        Err(_) => format!("({path}: not readable)"),
    }
}

/// What another program offers.
struct Offer {
    offer: wl_data_offer::WlDataOffer,
    types: Vec<String>,
    /// the drag's action as the compositor chose it
    action: u32,
}

impl Offer {
    fn has(&self, name: &str) -> bool {
        self.types.iter().any(|t| t == name)
    }

    /// The offer as NAME, read to its end: another process writes it.
    fn read(&self, name: &str, connection: &Connection) -> Vec<u8> {
        let mut bytes = vec![];
        let Ok((from, to)) = rustix::pipe::pipe_with(rustix::pipe::PipeFlags::CLOEXEC) else { return bytes };
        self.offer.receive(name.into(), std::os::fd::AsFd::as_fd(&to));
        let sent = connection.flush();
        drop(to);
        if sent.is_ok() {
            let _ = File::from(from).take(LONGEST).read_to_end(&mut bytes);
        }
        bytes
    }

    fn text(&self, name: &str, connection: &Connection) -> String {
        String::from_utf8_lossy(&self.read(name, connection)).into_owned()
    }

    /// The first of its links.
    fn link(&self, connection: &Connection) -> String {
        self.text(LINKS, connection).split(['\r', '\n']).next().unwrap_or_default().into()
    }
}

struct State {
    args: Args,
    transfers: Option<Transfers>,
    window: Window,
    seat: Option<wl_seat::WlSeat>,
    manager: Option<wl_data_device_manager::WlDataDeviceManager>,
    device: Option<wl_data_device::WlDataDevice>,
    pointer: Option<wl_pointer::WlPointer>,
    keyboard: Option<wl_keyboard::WlKeyboard>,
    /// where the pointer is on the window
    x: f64,
    /// the latest offer: over the window, or the selection
    offer: Option<Offer>,
    /// this program's selection, while it is the selection; made once
    selection: Option<wl_data_source::WlDataSource>,
    selected: bool,
    /// the action the target left the drag with
    action: u32,
}
testtools::window!(State);

fn main() -> ExitCode {
    base::ended("testdnd", run())
}

fn run() -> Result<()> {
    let args = Args::read(std::env::args().skip(1));
    let transfers = if args.transfer { transfers(&args) } else { None };
    let window = Window::new(100, 0x7f3f1f);
    let mut state = State {
        args,
        transfers,
        window,
        seat: None,
        manager: None,
        device: None,
        pointer: None,
        keyboard: None,
        x: 0.0,
        offer: None,
        selection: None,
        selected: false,
        action: 0,
    };
    let connection = base::wayland::connect()?;
    let mut queue = connection.new_event_queue();
    let all = queue.handle();
    connection.display().get_registry(&all, ());
    queue.roundtrip(&mut state).about("the globals")?;
    let (Some(seat), Some(manager)) = (&state.seat, &state.manager) else { return Err(Failed { status: 2, text: "globals missing".into() }) };
    state.device = Some(manager.get_data_device(seat, &all, ()));
    state.window.open("testdnd", &all).map_err(|e| Failed { status: 2, ..e })?;
    let mut shown = false;
    while !state.window.closed && queue.blocking_dispatch(&mut state).is_ok() {
        if state.window.shown && !std::mem::replace(&mut shown, true) {
            log("shown");
        }
    }
    Ok(())
}

/// The portal, with the files of the text as a transfer.
fn transfers(args: &Args) -> Option<Transfers> {
    let bus = Bus::open(Which::Session, LIMIT).map_err(|e| log(format_args!("filetransfer: {}", e.text))).ok()?;
    let mut transfers = Transfers { bus, key: None };
    let files: Vec<&str> = match args.does {
        Does::ClipFile => vec![&args.text],
        _ => args.text.split(' ').filter_map(|t| t.strip_prefix("file://")).collect(),
    };
    if let Err(e) = transfers.offer(&files) {
        log(format_args!("filetransfer: {e}"));
    }
    Some(transfers)
}

impl State {
    fn key(&self) -> Option<&str> {
        self.transfers.as_ref()?.key.as_deref()
    }

    /// TEXT as a source with all its types.
    fn source(&self, all: &QueueHandle<State>) -> Option<wl_data_source::WlDataSource> {
        let source = self.manager.as_ref()?.create_data_source(all, ());
        self.args.types(self.key().is_some()).into_iter().for_each(|t| source.offer(t.into()));
        Some(source)
    }

    fn actions(&self) -> DndAction {
        if self.args.moves {
            DndAction::Copy | DndAction::Move
        } else {
            DndAction::Copy
        }
    }

    /// The type a drop is taken as.
    fn taken(&self) -> Option<&'static str> {
        let offer = self.offer.as_ref()?;
        [TRANSFER, LINKS, TEXT].into_iter().find(|t| offer.has(t) && (*t != TRANSFER || self.args.transfer))
    }

    fn received_transfer(&mut self, key: &str) {
        let Some(transfers) = &mut self.transfers else { return log("filetransfer: no bus") };
        match transfers.files(key) {
            Ok(files) => {
                let first = files.first();
                let line = first.map(|f| first_line(f)).unwrap_or_default();
                log(format_args!("received transfer {line} ({} files, {})", files.len(), first.map_or("none", |f| f)));
            }
            Err(e) => log(format_args!("filetransfer: RetrieveFiles: {e}")),
        }
    }

    fn dropped(&mut self, connection: &Connection) {
        let taken = self.taken();
        let (Some(offer), Some(taken)) = (self.offer.take(), taken) else { return log("drop without text") };
        let text = if taken == LINKS { offer.link(connection) } else { offer.text(taken, connection) };
        log(format_args!("drop action {}", offer.action));
        match (taken, text.strip_prefix("file://")) {
            (TRANSFER, _) => self.received_transfer(&text),
            (LINKS, Some(file)) => log(format_args!("received file {} ({text})", first_line(file))),
            (LINKS, None) => log(format_args!("received links {text}")),
            _ => log(format_args!("received {text}")),
        }
        if offer.action != 0 {
            offer.offer.finish();
        }
        offer.offer.destroy();
    }

    /// Another program's selection.
    fn selection_is(&mut self, offer: &Offer, connection: &Connection) {
        if offer.has(TEXT) {
            log(format_args!("selection text {}", offer.text(TEXT, connection)));
        }
        if offer.has(HTML) {
            log(format_args!("selection html {}", offer.text(HTML, connection)));
        }
        if offer.has(PNG) {
            let bytes = offer.read(PNG, connection);
            let png = if bytes.starts_with(b"\x89PNG\r\n\x1a\n") { "png" } else { "no png" };
            log(format_args!("selection image/png {} bytes {png}", bytes.len()));
        }
        if offer.has(LINKS) {
            let link = offer.link(connection);
            log(format_args!("selection uris {link} ({})", link.strip_prefix("file://").map(first_line).unwrap_or_default()));
        }
        if self.args.transfer && offer.has(TRANSFER) {
            let key = offer.text(TRANSFER, connection);
            self.received_transfer(&key);
        }
        if ![TEXT, HTML, PNG, LINKS].iter().any(|t| offer.has(t)) {
            log("selection without text");
        }
    }
}

impl Dispatch<wl_data_source::WlDataSource, ()> for State {
    fn event(s: &mut Self, source: &wl_data_source::WlDataSource, e: wl_data_source::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        use wl_data_source::Event;
        match e {
            Event::Target { mime_type } => log(format_args!("target accepts {}", mime_type.as_deref().unwrap_or("nothing"))),
            Event::Send { mime_type, fd } => {
                let content = s.args.content(&mime_type, s.key());
                let sent = if File::from(fd).write_all(&content).is_ok() { content.len() } else { 0 };
                match (s.args.does, mime_type.as_str()) {
                    (Does::Drag, _) => log(format_args!("sent {sent} bytes as {mime_type}")),
                    (_, PNG) => log(format_args!("selection read as {mime_type}: {sent} bytes")),
                    _ => log(format_args!("selection read as {mime_type}")),
                }
            }
            Event::Cancelled => {
                let own = s.selection.take_if(|o| o.id() == source.id()).is_some();
                log(if own { "selection replaced" } else { "cancelled" });
                source.destroy();
            }
            Event::DndDropPerformed => log(format_args!("dropped, action {}", s.action)),
            Event::DndFinished => {
                log("finished");
                source.destroy();
            }
            Event::Action { dnd_action } => {
                s.action = dnd_action.into();
                log(format_args!("action {}", s.action));
            }
            _ => {}
        }
    }
}

impl Dispatch<wl_data_offer::WlDataOffer, ()> for State {
    fn event(s: &mut Self, offer: &wl_data_offer::WlDataOffer, e: wl_data_offer::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        let Some(o) = s.offer.as_mut().filter(|o| o.offer.id() == offer.id()) else { return };
        match e {
            wl_data_offer::Event::Offer { mime_type } => o.types.push(mime_type),
            wl_data_offer::Event::Action { dnd_action } => o.action = dnd_action.into(),
            _ => {}
        }
    }
}

impl Dispatch<wl_data_device::WlDataDevice, ()> for State {
    fn event(s: &mut Self, _: &wl_data_device::WlDataDevice, e: wl_data_device::Event, _: &(), connection: &Connection, _: &QueueHandle<Self>) {
        use wl_data_device::Event;
        match e {
            Event::DataOffer { id } => s.offer = Some(Offer { offer: id, types: vec![], action: 0 }),
            Event::Enter { serial, id: Some(offer), .. } => {
                let taken = s.taken();
                offer.accept(serial, taken.map(String::from));
                let actions = if taken.is_some() { s.actions() } else { DndAction::empty() };
                offer.set_actions(actions, if s.args.moves { DndAction::Move } else { DndAction::Copy });
                let text = s.offer.as_ref().is_some_and(|o| o.has(TEXT));
                log(format_args!("drag enters, text {}, taken as {}", if text { "offered" } else { "not offered" }, taken.unwrap_or("nothing")));
            }
            Event::Drop => s.dropped(connection),
            Event::Selection { id } if s.args.does != Does::Drag => match (id, s.offer.take()) {
                (None, _) => log("selection none"),
                (Some(id), _) if s.selection.is_some() => id.destroy(), // (its own)
                (Some(id), Some(offer)) if offer.offer.id() == id.id() => {
                    s.selection_is(&offer, connection);
                    id.destroy();
                }
                (Some(id), _) => {
                    log("selection of unknown types");
                    id.destroy();
                }
            },
            _ => {}
        }
    }
    event_created_child!(State, wl_data_device::WlDataDevice, [wl_data_device::EVT_DATA_OFFER_OPCODE => (wl_data_offer::WlDataOffer, ())]);
}

impl Dispatch<wl_keyboard::WlKeyboard, ()> for State {
    fn event(s: &mut Self, _: &wl_keyboard::WlKeyboard, e: wl_keyboard::Event, _: &(), _: &Connection, all: &QueueHandle<Self>) {
        match e {
            wl_keyboard::Event::Enter { serial, .. } => {
                log("keyboard");
                if s.args.does == Does::Drag || std::mem::replace(&mut s.selected, true) {
                    return;
                }
                s.selection = s.source(all);
                if let Some(device) = &s.device {
                    device.set_selection(s.selection.as_ref(), serial);
                }
                log(format_args!("selection set {}", s.args.text));
            }
            wl_keyboard::Event::Leave { .. } => log("keyboard gone"),
            _ => {}
        }
    }
}

impl Dispatch<wl_pointer::WlPointer, ()> for State {
    fn event(s: &mut Self, _: &wl_pointer::WlPointer, e: wl_pointer::Event, _: &(), _: &Connection, all: &QueueHandle<Self>) {
        const LEFT: u32 = 0x110;
        match e {
            wl_pointer::Event::Enter { surface_x, .. } | wl_pointer::Event::Motion { surface_x, .. } => s.x = surface_x,
            wl_pointer::Event::Button { serial, button: LEFT, state: WEnum::Value(wl_pointer::ButtonState::Pressed), .. } => {
                if s.args.does != Does::Drag || s.x >= 60.0 {
                    if let (Some(window), Some(seat)) = (&s.window.toplevel, &s.seat) {
                        window._move(seat, serial);
                        log("move");
                    }
                    return;
                }
                let (Some(source), Some(device), Some(surface)) = (s.source(all), &s.device, &s.window.surface) else { return };
                source.set_actions(s.actions());
                device.start_drag(Some(&source), surface, None, serial);
                log("drag started");
            }
            _ => {}
        }
    }
}

impl Dispatch<wl_seat::WlSeat, ()> for State {
    fn event(s: &mut Self, seat: &wl_seat::WlSeat, e: wl_seat::Event, _: &(), _: &Connection, all: &QueueHandle<Self>) {
        let wl_seat::Event::Capabilities { capabilities: WEnum::Value(has) } = e else { return };
        if has.contains(wl_seat::Capability::Pointer) && s.pointer.is_none() {
            s.pointer = Some(seat.get_pointer(all, ()));
        }
        if has.contains(wl_seat::Capability::Keyboard) && s.keyboard.is_none() {
            s.keyboard = Some(seat.get_keyboard(all, ()));
        }
    }
}

impl Dispatch<wl_registry::WlRegistry, ()> for State {
    fn event(s: &mut Self, r: &wl_registry::WlRegistry, e: wl_registry::Event, _: &(), _: &Connection, all: &QueueHandle<Self>) {
        let wl_registry::Event::Global { name, interface, .. } = e else { return };
        match interface.as_str() {
            "wl_seat" if s.seat.is_none() => s.seat = Some(r.bind(name, 1, all, ())),
            "wl_data_device_manager" => s.manager = Some(r.bind(name, 3, all, ())),
            _ => s.window.global(r, name, &interface, all),
        }
    }
}
delegate_noop!(State: ignore wl_data_device_manager::WlDataDeviceManager);

#[cfg(test)]
mod tests {
    use super::*;

    fn args(line: &str) -> Args {
        Args::read(line.split_whitespace().map(String::from))
    }

    #[test]
    fn command_lines() {
        assert_eq!(args(""), Args { transfer: false, moves: false, does: Does::Drag, text: "testdnd".into() });
        assert_eq!(args("--ft --move a b"), Args { transfer: true, moves: true, does: Does::Drag, text: "a b".into() });
        assert_eq!(args("--ft --clip --file /a"), Args { transfer: true, moves: false, does: Does::ClipFile, text: "/a".into() });
    }

    #[test]
    fn what_is_offered() {
        let a = args("file:///a file:///b");
        assert_eq!(a.types(true), [TRANSFER, LINKS, TEXT, PLAIN]);
        assert_eq!(a.content(LINKS, None), b"file:///a\r\nfile:///b\r\n");
        assert_eq!(a.content(TRANSFER, Some("7")), b"7");
        assert_eq!(args("word").types(false), [TEXT, PLAIN]);
        let a = args("--clip --file /a");
        assert_eq!((a.types(false), a.content(LINKS, None)), (vec![LINKS], b"file:///a\r\n".to_vec()));
        assert_eq!(args("--clip x").content(HTML, None), b"<i>x</i>");
        assert_eq!(first_line("/nonexistent"), "(/nonexistent: not readable)");
    }
}

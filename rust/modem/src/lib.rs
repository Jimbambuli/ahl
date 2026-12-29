//! ahl_modem: the modem helper of AHL's radio HAL (aosp/vendor/ahl/hal/radio/Radio.cpp, bionic, no bus), which gets what the desktop's
//! ModemManager has of its modem from here over a socket (protocol ahl_modem.h).
//!
//!   ahl_modem                    prints "modem" if ModemManager (org.freedesktop.ModemManager1, system bus) has a modem now
//!   ahl_modem serve  beside the HAL (ahl sandbox hal), in a sandbox of its own: serves its end of a socket pair, the standard input
//!
//! The first modem is the world's (one SIM slot). The helper never switches the modem, enters a PIN or changes ModemManager's settings; it sends
//! the SMS Android sends (Messaging Create, Sms.Send; deleted when sent or once the status report is final) and hands the HAL those received
//! while it runs (signal Added), which stay ModemManager's. ModemManager asks polkit for org.freedesktop.ModemManager1.Messaging. It is not
//! started for this: without it (or the right to talk to it) there is no modem. No number, name, text or SIM identity in a log.

#![forbid(unsafe_code)]

mod hal;

use base::bus::zvariant::{OwnedObjectPath, Value};
use base::bus::{body, entry, Bus, Call, CallError, Change, Event, Message, Objects, Rule, Which};
use base::helper::{role, Role};
use base::{message, wait, About, Result};
use hal::{Content, Packet, Send};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::os::fd::{AsFd, OwnedFd};
use std::process::ExitCode;
use std::time::Duration;

const MM: &str = "org.freedesktop.ModemManager1";
const MM_PATH: &str = "/org/freedesktop/ModemManager1";
const MODEM: &str = "org.freedesktop.ModemManager1.Modem";
const MODEM3GPP: &str = "org.freedesktop.ModemManager1.Modem.Modem3gpp";
const SIGNAL: &str = "org.freedesktop.ModemManager1.Modem.Signal";
const MESSAGING: &str = "org.freedesktop.ModemManager1.Modem.Messaging";
const SIM: &str = "org.freedesktop.ModemManager1.Sim";
const SMS: &str = "org.freedesktop.ModemManager1.Sms";

/// MMSmsState, MMSmsPduType
const STATE_RECEIVED: u32 = 3;
const PDU_STATUS_REPORT: u32 = 3;
/// from here on no TP-Status: MM_SMS_DELIVERY_STATE_UNKNOWN
const DELIVERY_UNKNOWN: u32 = 0x100;

const BUS_LIMIT: Duration = Duration::from_secs(5);
const CREATE_LIMIT: Duration = Duration::from_secs(30);
/// sending takes as long as the network does: ModemManager's own limits apply
const SEND_LIMIT: Duration = Duration::from_secs(300);

pub fn main() -> ExitCode {
    base::ended("ahl_modem", run())
}

fn run() -> Result<()> {
    match role(0)? {
        Role::Serving(hal, _) => Modem::new(hal)?.serve(),
        Role::Asked => {
            match has_modem() {
                Ok(true) => println!("modem"),
                Ok(false) => eprintln!("ahl_modem: ModemManager has no modem"),
                Err(e) => eprintln!("ahl_modem: no ModemManager: {e}"),
            }
            Ok(())
        }
    }
}

fn has_modem() -> std::result::Result<bool, CallError> {
    let mut bus = Bus::<()>::open(Which::System, BUS_LIMIT).map_err(|e| CallError::Unfit(e.text))?;
    let call = Call::new(MM, MM_PATH, "org.freedesktop.DBus.ObjectManager", "GetManagedObjects").no_start().within(BUS_LIMIT);
    let mut objects = Objects::new(MM, MM_PATH);
    objects.managed(&bus.ask(call, &())?)?;
    let has = objects.with(MODEM).next().is_some();
    Ok(has)
}

/// What an event of the bus is about.
#[derive(Clone)]
enum On {
    Manager,
    Objects,
    Messaging,
    All,
    /// the properties of an object that is none of the object manager's: a SIM, a received SMS
    Sim(String),
    Received(String),
    /// the steps of an SMS that is sent, by the HAL's number
    Created(u32),
    Sent(u32),
    Report(u32),
}

/// The SIM of the modem, whose properties are asked for on their own.
#[derive(PartialEq)]
enum Sim {
    None,
    /// no state goes to the HAL until its answer is there: for Android the SIM would go and come
    Asked(String),
    There(String),
    Refused(String),
}

impl Sim {
    fn path(&self) -> Option<&str> {
        match self {
            Sim::None => None,
            Sim::Asked(p) | Sim::There(p) | Sim::Refused(p) => Some(p),
        }
    }
}

/// An SMS that is sent, from the HAL's message to its end: created, sent, its status report awaited.
struct Outgoing {
    modem: String,
    report: bool,
    /// ModemManager's object, once it is created; deleted at the end
    path: Option<String>,
    /// the status reported last
    status: Option<u32>,
}

struct Modem {
    hal: OwnedFd,
    bus: Bus<On>,
    objects: Objects,
    /// ModemManager has said what it has, or there is none
    known: bool,
    sim: Sim,
    /// the received SMS that were handed over or are waited for, by their objects
    received: HashSet<String>,
    /// (in the HAL's order)
    outgoing: BTreeMap<u32, Outgoing>,
    /// the state sent last
    last: Vec<u8>,
}

impl Modem {
    fn new(hal: OwnedFd) -> Result<Modem> {
        let mut bus = Bus::open_or_none(Which::System, BUS_LIMIT)?;
        let objects = Objects::new(MM, MM_PATH);
        objects.listen(&mut bus, &On::Objects)?;
        bus.listen(On::Messaging, &Rule { sender: Some(MM), path: Some(MM_PATH), below: true, interface: Some(MESSAGING), signal: None })?;
        bus.watch(On::Manager, MM)?;
        Ok(Modem { hal, bus, objects, known: false, sim: Sim::None, received: HashSet::new(), outgoing: BTreeMap::new(), last: vec![] })
    }

    fn serve(mut self) -> Result<()> {
        let mut buffer = vec![0; hal::MAX];
        loop {
            let ready = wait::any(&[self.hal.as_fd(), self.bus.as_fd()], self.bus.end()).about("waiting")?;
            if ready[0].input {
                match message::receive(&self.hal, &mut buffer) {
                    Ok(Some((n, _))) => match Send::try_from(&buffer[..n]) {
                        Ok(s) => self.send(s),
                        Err(e) => eprintln!("ahl_modem: {}", e.text),
                    },
                    Ok(None) => return Ok(()),
                    Err(e) if e.kind() == std::io::ErrorKind::InvalidData => eprintln!("ahl_modem: {e}"),
                    Err(e) => return Err(e).about("the HAL"),
                }
            }
            for event in self.bus.events() {
                self.event(event);
            }
            self.state();
        }
    }

    fn event(&mut self, event: Event<On>) {
        match event {
            Event::Owner(On::Manager, Some(_)) => {
                self.gone();
                self.objects.ask_all(&mut self.bus, On::All);
            }
            Event::Owner(..) => {
                self.gone();
                self.known = true;
            }
            Event::Answer(On::All, answer) => {
                if let Err(e) = answer.and_then(|m| self.objects.managed(&m)) {
                    eprintln!("ahl_modem: ModemManager: {e}");
                }
                self.known = true;
            }
            Event::Signal(On::Objects, m) => match self.objects.signal(&m) {
                Some(Change::Properties { path, interface, .. }) if interface == SMS => self.sms_changed(&path),
                Some(Change::Removed(_)) => self.modem_gone(),
                _ => {}
            },
            Event::Signal(_, m) => self.messaging(&m),
            Event::Answer(On::Sim(path), answer) if self.sim == Sim::Asked(path.clone()) => {
                self.sim = match answer.and_then(|m| self.objects.properties(&path, SIM, &m)) {
                    Ok(()) => Sim::There(path),
                    Err(e) => {
                        eprintln!("ahl_modem: the SIM: {e}");
                        Sim::Refused(path)
                    }
                };
            }
            Event::Answer(On::Received(path), answer) if self.received.contains(&path) => match answer.and_then(|m| self.objects.properties(&path, SMS, &m)) {
                Ok(()) => self.hand_over(&path),
                Err(e) => eprintln!("ahl_modem: a received SMS: {e}"),
            },
            Event::Answer(On::Created(id), answer) => self.created(id, answer.and_then(|m| body::<OwnedObjectPath>(&m))),
            Event::Answer(On::Sent(id), answer) => self.sent(id, answer),
            Event::Answer(On::Report(id), answer) => self.report_awaited(id, answer),
            Event::Answer(..) | Event::Call(_) | Event::Closed => {}
        }
    }

    /// ModemManager is gone, or another one is there: nothing of the one before is left.
    fn gone(&mut self) {
        self.objects.clear();
        self.known = false;
        self.sim = Sim::None;
        self.received.clear(); // (the next one gives its SMS the same paths)
        self.modem_gone();
    }

    /// The SMS of a modem that is gone get no status report any more.
    fn modem_gone(&mut self) {
        let there: HashSet<&str> = self.objects.with(MODEM).collect();
        self.outgoing.retain(|_, o| there.contains(&*o.modem) || o.path.is_none());
    }

    fn modem(&self) -> Option<&str> {
        self.objects.with(MODEM).next()
    }

    // ---- the state

    /// Sends the HAL what has changed.
    fn state(&mut self) {
        if !self.known {
            return;
        }
        let modem = self.modem().map(str::to_string);
        self.follow_sim(modem.as_deref());
        if matches!(self.sim, Sim::Asked(_)) {
            return;
        }
        let packet = self.packet(modem.as_deref());
        if packet.bytes() == self.last {
            return;
        }
        self.last = packet.bytes().to_vec();
        self.to_hal(&packet);
        // (nothing of the SIM itself)
        eprintln!("ahl_modem: state: modem {} sim {}", u8::from(modem.is_some()), u8::from(matches!(self.sim, Sim::There(_))));
    }

    fn follow_sim(&mut self, modem: Option<&str>) {
        let path = modem.and_then(|m| self.objects.value(m, MODEM, "Sim"));
        let path = if let Some(Value::ObjectPath(p)) = path { Some(p.to_string()).filter(|p| p != "/") } else { None };
        if path.as_deref() == self.sim.path() {
            return;
        }
        if let Some(old) = self.sim.path() {
            self.objects.forget(old);
        }
        self.sim = path.map_or(Sim::None, |p| {
            self.objects.ask_one(&mut self.bus, On::Sim(p.clone()), &p, SIM);
            Sim::Asked(p)
        });
    }

    fn packet(&self, modem: Option<&str>) -> Packet {
        let mut p = Packet::new("state");
        let Some(modem) = modem else {
            p.put("modem", 0);
            return p;
        };
        p.put("modem", 1);
        let value = |interface, name| self.objects.value(modem, interface, name);
        for (key, name) in [
            ("state", "State"),
            ("unlock", "UnlockRequired"),
            ("caps", "CurrentCapabilities"),
            ("manufacturer", "Manufacturer"),
            ("model", "Model"),
            ("revision", "Revision"),
            ("tech", "AccessTechnologies"),
        ] {
            put(&mut p, key, value(MODEM, name));
        }
        if let Some(Value::Structure(s)) = value(MODEM, "SignalQuality") {
            put(&mut p, "quality", s.fields().first().filter(|v| matches!(v, Value::U32(_))));
        }
        put(&mut p, "own", list(value(MODEM, "OwnNumbers")).first());
        for (key, name) in [("imei", "Imei"), ("reg", "RegistrationState"), ("opcode", "OperatorCode"), ("opname", "OperatorName")] {
            put(&mut p, key, value(MODEM3GPP, name));
        }
        for (dict, prefix, keys) in [
            ("Gsm", "gsm", &["rssi"][..]),
            ("Umts", "umts", &["rssi", "rscp", "ecio"]),
            ("Lte", "lte", &["rssi", "rsrp", "rsrq", "snr"]),
            ("Nr5g", "nr", &["rsrp", "rsrq", "snr"]),
        ] {
            for key in keys {
                let v = value(SIGNAL, dict).and_then(|d| entry::<f64>(d, key)).filter(|v| v.is_finite());
                p.put_some(&format!("{prefix}.{key}"), v.map(|v| format!("{v:.1}")));
            }
        }
        let Sim::There(sim) = &self.sim else {
            p.put("sim", 0);
            return p;
        };
        p.put("sim", 1);
        for (key, name) in [("iccid", "SimIdentifier"), ("imsi", "Imsi"), ("simop", "OperatorIdentifier"), ("simopname", "OperatorName")] {
            put(&mut p, key, self.objects.value(sim, SIM, name));
        }
        if let Some(numbers @ Value::Array(_)) = self.objects.value(sim, SIM, "EmergencyNumbers") {
            let numbers: Vec<&str> = list(Some(numbers)).iter().filter_map(text).collect();
            p.put("emergency", numbers.join(","));
        }
        p
    }

    fn to_hal(&self, p: &Packet) {
        if let Err(e) = message::send(&self.hal, p.bytes(), &[]) {
            eprintln!("ahl_modem: the HAL: {e}");
        }
    }

    // ---- received SMS

    fn messaging(&mut self, m: &Message) {
        let header = m.header();
        let (Some(member), Some(path)) = (header.member(), header.path()) else { return };
        match member.as_str() {
            "Added" if self.modem() == Some(path.as_str()) => {
                let Ok((sms, true)) = body::<(OwnedObjectPath, bool)>(m) else { return };
                if self.received.insert(sms.to_string()) {
                    self.objects.ask_one(&mut self.bus, On::Received(sms.to_string()), &sms, SMS);
                }
            }
            "Deleted" => {
                // (its path may be another's later)
                let Ok(sms) = body::<OwnedObjectPath>(m) else { return };
                if self.received.remove(sms.as_str()) {
                    self.objects.forget(&sms);
                }
            }
            _ => {}
        }
    }

    /// The received SMS PATH goes to the HAL as soon as all its parts are there.
    fn hand_over(&mut self, path: &str) {
        let value = |name| self.objects.value(path, SMS, name);
        let number = |name| self.objects.get::<u32>(path, SMS, name);
        // (a status report is the DeliveryState of the SMS it is for)
        if number("PduType") != Some(PDU_STATUS_REPORT) {
            if number("State") != Some(STATE_RECEIVED) {
                return;
            }
            let mut p = Packet::new("sms");
            put(&mut p, "number", value("Number"));
            put(&mut p, "smsc", value("SMSC"));
            put(&mut p, "time", value("Timestamp"));
            p.put("class", self.objects.get::<i32>(path, SMS, "Class").unwrap_or(-1));
            let text = value("Text").and_then(text).unwrap_or_default();
            let data: Vec<u8> = list(value("Data")).iter().filter_map(|b| u8::try_from(b).ok()).collect();
            if text.is_empty() && !data.is_empty() {
                p.put_hex("data", &data);
            } else {
                p.put_hex("text", text.as_bytes());
            }
            self.to_hal(&p);
            eprintln!("ahl_modem: an SMS received");
        }
        self.objects.forget(path);
    }

    fn sms_changed(&mut self, path: &str) {
        if self.received.contains(path) {
            self.hand_over(path);
        } else if let Some(id) = self.outgoing.iter().find(|(_, o)| o.path.as_deref() == Some(path)).map(|(id, _)| *id) {
            self.report(id);
        }
    }

    // ---- SMS that are sent

    fn send(&mut self, s: Send) {
        let refuse = |name: &str, text: &str| CallError::Refused { name: format!("org.freedesktop.DBus.Error.{name}"), text: text.into() };
        if self.outgoing.contains_key(&s.id) {
            // (the HAL's numbers come once: the one before has ended for it)
            self.end(s.id);
        }
        let Some(modem) = self.modem().map(str::to_string) else { return self.result(s.id, Some(refuse("ServiceUnknown", "no modem"))) };
        let mut sms = HashMap::from([("number", Value::from(s.number))]);
        match s.content {
            Some(Content::Text(t)) => sms.insert("text", t.into()),
            Some(Content::Data(d)) => sms.insert("data", d.into()),
            None => return self.result(s.id, Some(refuse("InvalidArgs", "no text"))),
        };
        if let Some(smsc) = s.smsc {
            sms.insert("smsc", smsc.into());
        }
        if s.report {
            sms.insert("delivery-report-request", true.into());
        }
        self.bus.call(On::Created(s.id), Call::new(MM, &modem, MESSAGING, "Create").no_start().within(CREATE_LIMIT), &(sms,));
        self.outgoing.insert(s.id, Outgoing { modem, report: s.report, path: None, status: None });
    }

    fn created(&mut self, id: u32, answer: std::result::Result<OwnedObjectPath, CallError>) {
        let Some(o) = self.outgoing.get_mut(&id) else { return };
        match answer {
            Ok(path) => {
                o.path = Some(path.to_string());
                self.bus.call(On::Sent(id), Call::new(MM, &path, SMS, "Send").no_start().within(SEND_LIMIT), &());
            }
            Err(e) => {
                self.result(id, Some(e));
                self.end(id);
            }
        }
    }

    fn sent(&mut self, id: u32, answer: std::result::Result<Message, CallError>) {
        let error = answer.err();
        let ok = error.is_none();
        self.result(id, error);
        match self.outgoing.get(&id) {
            Some(Outgoing { report: true, path: Some(path), .. }) if ok => self.objects.ask_one(&mut self.bus, On::Report(id), path, SMS),
            _ => self.end(id),
        }
    }

    /// What became of sending the SMS ID, for the HAL.
    fn result(&self, id: u32, error: Option<CallError>) {
        let mut p = Packet::new("sent");
        p.put("id", id);
        p.put("result", u8::from(error.is_some()));
        match error {
            Some(e) => {
                p.put("error", if e.name().is_empty() { "none" } else { e.name() });
                eprintln!("ahl_modem: SMS {id} not sent: {}", if e.name().is_empty() { e.to_string() } else { e.name().into() });
            }
            None => eprintln!("ahl_modem: SMS {id} sent"),
        }
        self.to_hal(&p);
    }

    fn report_awaited(&mut self, id: u32, answer: std::result::Result<Message, CallError>) {
        let Some(path) = self.outgoing.get(&id).and_then(|o| o.path.clone()) else { return };
        match answer.and_then(|m| self.objects.properties(&path, SMS, &m)) {
            Ok(()) => self.report(id), // (one that came before)
            Err(e) => {
                eprintln!("ahl_modem: the status report of SMS {id}: {e}");
                self.end(id);
            }
        }
    }

    /// The status report of the SMS ID: its DeliveryState until that is final (TS 23.040 9.2.3.15: below 0x20 done, from 0x40 on failed, between them
    /// still trying).
    fn report(&mut self, id: u32) {
        let Some(o) = self.outgoing.get_mut(&id) else { return };
        let Some(path) = o.path.as_deref() else { return };
        let Some(status) = self.objects.get::<u32>(path, SMS, "DeliveryState").filter(|s| *s < DELIVERY_UNKNOWN && o.status != Some(*s)) else { return };
        o.status = Some(status);
        let mut p = Packet::new("report");
        p.put("id", id);
        p.put("status", status);
        for (key, name) in [("number", "Number"), ("time", "Timestamp"), ("discharge", "DischargeTimestamp")] {
            put(&mut p, key, self.objects.value(path, SMS, name));
        }
        self.to_hal(&p);
        eprintln!("ahl_modem: SMS {id} status report {status}");
        if !(0x20..0x40).contains(&status) {
            self.end(id);
        }
    }

    /// The SMS ID is done; ModemManager keeps one that was created until it is deleted.
    fn end(&mut self, id: u32) {
        let Some(Outgoing { modem, path: Some(path), .. }) = self.outgoing.remove(&id) else { return };
        self.objects.forget(&path);
        if let Ok(sms) = OwnedObjectPath::try_from(path) {
            self.bus.tell(Call::new(MM, &modem, MESSAGING, "Delete").no_start(), &(sms,));
        }
    }
}

/// A value of ModemManager's as a line, if it is a text or a number.
fn put(p: &mut Packet, key: &str, value: Option<&Value>) {
    match value {
        Some(Value::Str(s)) => p.put(key, s),
        Some(Value::I32(n)) => p.put(key, n),
        Some(Value::U32(n)) => p.put(key, n),
        _ => {}
    }
}

fn list<'a>(value: Option<&'a Value<'a>>) -> &'a [Value<'a>] {
    if let Some(Value::Array(a)) = value {
        a.inner()
    } else {
        &[]
    }
}

fn text<'a>(value: &'a Value) -> Option<&'a str> {
    if let Value::Str(s) = value {
        Some(s.as_str())
    } else {
        None
    }
}

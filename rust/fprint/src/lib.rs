//! ahl_fprint: the fingerprint helper of AHL's fingerprint HAL (aosp/vendor/ahl/hal/fingerprint/Fingerprint.cpp, bionic, no bus), which gets what
//! the desktop's fprintd has of the user's fingers and verifications from here over a socket (protocol ahl_fprint.h).
//!
//!   ahl_fprint                    prints "fingerprint" if fprintd (net.reactivated.Fprint on the system bus) has a device now
//!   ahl_fprint serve  beside the HAL (ahl sandbox hal), in a sandbox of its own: serves its end of a socket pair, the standard input
//!
//! fprintd's default device is the world's, its fingers the desktop user's. Fingers are enrolled at the desktop: the helper never enrolls or
//! deletes a print. While Android verifies the device is claimed (Device.Claim): the desktop cannot use it meanwhile, and a device another
//! program holds is busy for Android. fprintd is started by the bus if it does not run; without it, a device, or the right to talk to it there
//! is no reader. The helper never ends before the HAL: a missing bus or fprintd is an answer, not an exit.

#![forbid(unsafe_code)]

mod hal;

use base::bus::zvariant::OwnedObjectPath;
use base::bus::{body, Bus, Call, CallError, Event, Message, Rule, Which};
use base::helper::{role, Role};
use base::{message, wait, About, Result};
use hal::{finger, FromHal, Status, ToHal, Verdict};
use std::os::fd::{AsFd, OwnedFd};
use std::process::ExitCode;
use std::time::Duration;

const FPRINT: &str = "net.reactivated.Fprint";
const MANAGER: &str = "net.reactivated.Fprint.Manager";
const MANAGER_PATH: &str = "/net/reactivated/Fprint/Manager";
const DEVICE: &str = "net.reactivated.Fprint.Device";
/// a call of fprintd
const LIMIT: Duration = Duration::from_secs(10);
const BUS_LIMIT: Duration = Duration::from_secs(5);

pub fn main() -> ExitCode {
    base::ended("ahl_fprint", run())
}

fn run() -> Result<()> {
    match role(0)? {
        Role::Serving(hal, _) => Fprint::new(hal)?.serve(),
        Role::Asked => {
            match has_device() {
                Ok(true) => println!("fingerprint"),
                Ok(false) => eprintln!("ahl_fprint: fprintd has no device"),
                Err(e) => eprintln!("ahl_fprint: no fprintd: {e}"),
            }
            Ok(())
        }
    }
}

fn manager(method: &str) -> Call<'_> {
    Call::new(FPRINT, MANAGER_PATH, MANAGER, method).within(LIMIT)
}

fn has_device() -> std::result::Result<bool, CallError> {
    let mut bus = Bus::<()>::open(Which::System, BUS_LIMIT).map_err(|e| CallError::Unfit(e.text))?;
    let devices: Vec<OwnedObjectPath> = body(&bus.ask(manager("GetDevices"), &())?)?;
    Ok(!devices.is_empty())
}

/// The calls of a verification, one after the other.
#[derive(Clone, Copy, Debug, PartialEq)]
enum Step {
    Device,
    Claim,
    Start,
    /// after a result that does not end it: started again
    StopForNext,
    Stop,
    Release,
}

#[derive(Clone)]
enum On {
    Service,
    Device,
    ListDevice,
    List,
    /// the answer to a step of the verification with this number
    Step(u32, Step),
}

/// A verification, from the HAL's VERIFY until the device is released.
struct Verification {
    /// the helper's own: an answer that comes when its verification is over is known by it
    number: u32,
    op: u32,
    device: Option<OwnedObjectPath>,
    /// the call whose answer is awaited; Start: or was, and fprintd verifies
    step: Step,
    /// the HAL waits for results; false: it only has to end
    live: bool,
    finger: u32,
}

struct Fprint {
    hal: OwnedFd,
    bus: Bus<On>,
    now: Option<Verification>,
    /// the HAL's operation that begins once the device is released
    next: Option<u32>,
    last: u32,
}

impl Fprint {
    fn new(hal: OwnedFd) -> Result<Fprint> {
        let mut bus = Bus::open_or_none(Which::System, BUS_LIMIT)?;
        bus.listen(On::Device, &Rule { sender: Some(FPRINT), interface: Some(DEVICE), ..Rule::default() })?;
        bus.watch(On::Service, FPRINT)?;
        Ok(Fprint { hal, bus, now: None, next: None, last: 0 })
    }

    fn serve(mut self) -> Result<()> {
        let mut buffer = [0; hal::SIZE];
        loop {
            if wait::any(&[self.hal.as_fd(), self.bus.as_fd()], self.bus.end()).about("waiting")?[0].input {
                match message::receive(&self.hal, &mut buffer) {
                    Ok(Some((n, _))) => match FromHal::try_from(&buffer[..n]) {
                        Ok(m) => self.hal_says(&m),
                        Err(e) => eprintln!("ahl_fprint: {}", e.text),
                    },
                    Ok(None) => return Ok(()),
                    Err(e) if e.kind() == std::io::ErrorKind::InvalidData => eprintln!("ahl_fprint: {e}"),
                    Err(e) => return Err(e).about("the HAL"),
                }
            }
            for event in self.bus.events() {
                self.event(event);
            }
        }
    }

    fn to_hal(&self, m: &ToHal) {
        if let Err(e) = message::send(&self.hal, &m.bytes(), &[]) {
            eprintln!("ahl_fprint: the HAL: {e}");
        }
    }

    fn hal_says(&mut self, m: &FromHal) {
        match *m {
            FromHal::List => self.bus.call(On::ListDevice, manager("GetDefaultDevice"), &()),
            FromHal::Verify(op) => {
                // (one that runs still ends first)
                self.next = Some(op);
                self.stop();
                self.begin();
            }
            FromHal::Stop(op) => {
                self.next = self.next.filter(|n| *n != op);
                if self.now.as_ref().is_some_and(|v| v.op == op) {
                    self.stop();
                }
            }
        }
    }

    fn event(&mut self, event: Event<On>) {
        match event {
            Event::Owner(_, None) => self.gone(),
            Event::Signal(_, m) => self.said(&m),
            Event::Answer(On::Step(number, step), answer) => self.answered(number, step, answer),
            Event::Answer(On::ListDevice, answer) => match answer.and_then(|m| body::<OwnedObjectPath>(&m)) {
                Ok(device) => self.bus.call(On::List, Call::new(FPRINT, &device, DEVICE, "ListEnrolledFingers").within(LIMIT), &("",)),
                Err(e) => {
                    eprintln!("ahl_fprint: no device: {e}");
                    self.fingers(0, status_of(&e));
                }
            },
            Event::Answer(On::List, answer) => match answer.and_then(|m| body::<Vec<String>>(&m)) {
                Ok(names) => self.fingers(names.iter().map(|n| finger(n)).filter(|n| *n > 0).fold(0, |mask, n| mask | (1 << (n - 1))), Status::Ok),
                // none enrolled: an empty list
                Err(e) if status_of(&e) == Status::None => self.fingers(0, Status::Ok),
                Err(e) => {
                    eprintln!("ahl_fprint: the fingers: {e}");
                    self.fingers(0, status_of(&e));
                }
            },
            _ => {}
        }
    }

    fn fingers(&self, mask: u32, status: Status) {
        eprintln!("ahl_fprint: fingers 0x{mask:03x} status {}", status as u32);
        self.to_hal(&ToHal::Fingers(mask, status));
    }

    // ---- a verification

    fn begin(&mut self) {
        if self.now.is_some() {
            return;
        }
        let Some(op) = self.next.take() else { return };
        self.last = self.last.wrapping_add(1);
        self.now = Some(Verification { number: self.last, op, device: None, step: Step::Device, live: true, finger: 0 });
        self.bus.call(On::Step(self.last, Step::Device), manager("GetDefaultDevice"), &());
    }

    /// It is over and the device free: the one that waits begins.
    fn over(&mut self) {
        self.now = None;
        self.begin();
    }

    fn step(&mut self, step: Step) {
        let Some(v) = &mut self.now else { return };
        let Some(device) = &v.device else { return };
        v.step = step;
        let on = On::Step(v.number, step);
        let call = |method| Call::new(FPRINT, device, DEVICE, method).within(LIMIT);
        match step {
            Step::Device => {}
            Step::Claim => self.bus.call(on, call("Claim"), &("",)),
            Step::Start => self.bus.call(on, call("VerifyStart"), &("any",)),
            Step::StopForNext | Step::Stop => self.bus.call(on, call("VerifyStop"), &()),
            Step::Release => self.bus.call(on, call("Release"), &()),
        }
    }

    /// The HAL wants no more of it: it stops and the device is released.
    fn stop(&mut self) {
        let Some(v) = &mut self.now else { return };
        if !std::mem::replace(&mut v.live, false) {
            return;
        }
        match v.step {
            Step::Start => self.step(Step::Stop),
            Step::StopForNext => v.step = Step::Stop,
            // (their answers go on with it)
            Step::Device | Step::Claim | Step::Stop | Step::Release => {}
        }
    }

    fn result(&self, verdict: Verdict, status: Status) {
        if let Some(v) = self.now.as_ref().filter(|v| v.live) {
            self.to_hal(&ToHal::Result { op: v.op, verdict, status, finger: v.finger });
        }
    }

    fn answered(&mut self, number: u32, step: Step, answer: std::result::Result<Message, CallError>) {
        // (the HAL may have ended it while VerifyStop for the next start was on its way)
        let Some(v) = self.now.as_mut().filter(|v| v.number == number && (v.step == step || (v.step, step) == (Step::Stop, Step::StopForNext))) else { return };
        match (step, answer) {
            (Step::Device, answer) => match answer.and_then(|m| body::<OwnedObjectPath>(&m)) {
                Ok(_) if !v.live => self.over(),
                Ok(device) => {
                    v.device = Some(device);
                    self.step(Step::Claim);
                }
                Err(e) => {
                    eprintln!("ahl_fprint: no device: {e}");
                    self.result(Verdict::Error, status_of(&e));
                    self.over();
                }
            },
            (Step::Claim, Ok(_)) if !v.live => self.step(Step::Release),
            (Step::Claim, Ok(_)) => {
                eprintln!("ahl_fprint: verify (op {})", v.op);
                self.step(Step::Start);
            }
            (Step::Claim, Err(e)) => {
                eprintln!("ahl_fprint: Claim: {e}");
                self.result(Verdict::Error, status_of(&e));
                if e == CallError::Late {
                    // (fprintd may have done it later)
                    return self.step(Step::Release);
                }
                self.over();
            }
            (Step::Start, Ok(_)) => {}
            (Step::Start, Err(e)) => {
                eprintln!("ahl_fprint: VerifyStart: {e}");
                v.finger = 0;
                self.result(Verdict::Error, status_of(&e));
                self.stop();
            }
            // (errors are nothing: fprintd may have ended it already)
            (Step::StopForNext, _) if v.live => self.step(Step::Start),
            (Step::StopForNext | Step::Stop, _) => self.step(Step::Release),
            (Step::Release, _) => {
                eprintln!("ahl_fprint: released (op {})", v.op);
                self.over();
            }
        }
    }

    /// A signal of a device.
    fn said(&mut self, m: &Message) {
        let header = m.header();
        let Some(v) =
            self.now.as_mut().filter(|v| v.live && v.step == Step::Start && v.device.as_ref().map(|d| d.as_str()) == header.path().map(|p| p.as_str()))
        else {
            return;
        };
        match header.member().map(|m| m.as_str()) {
            Some("VerifyFingerSelected") => {
                // ("any": the device identifies among all of them)
                v.finger = body::<String>(m).map_or(v.finger, |f| finger(&f));
            }
            Some("VerifyStatus") => {
                let Ok((status, done)) = body::<(String, bool)>(m) else { return };
                eprintln!("ahl_fprint: {status}{} (op {})", if done { ", done" } else { "" }, v.op);
                let verdict = Verdict::of(&status);
                self.result(verdict, Status::Ok);
                if done && verdict == Verdict::NoMatch {
                    // (Android goes on until a match, a cancel or its lockout, which is a STOP)
                    self.step(Step::StopForNext);
                } else if done {
                    self.stop();
                }
            }
            _ => {}
        }
    }

    /// fprintd is gone, and the claim with it.
    fn gone(&mut self) {
        // (without a claim the answer that is awaited says it)
        let Some(v) = self.now.as_mut().filter(|v| !matches!(v.step, Step::Device | Step::Claim)) else { return };
        eprintln!("ahl_fprint: fprintd gone while verifying (op {})", v.op);
        v.finger = 0;
        self.result(Verdict::Disconnected, Status::Ok);
        self.over();
    }
}

fn status_of(e: &CallError) -> Status {
    if *e == CallError::Closed {
        return Status::NoDevice;
    }
    match e.name() {
        "net.reactivated.Fprint.Error.AlreadyInUse" => Status::Busy,
        "net.reactivated.Fprint.Error.PermissionDenied" => Status::Denied,
        "net.reactivated.Fprint.Error.NoEnrolledPrints" => Status::None,
        // (AccessDenied: the bus filter without the right)
        "net.reactivated.Fprint.Error.NoSuchDevice"
        | "org.freedesktop.DBus.Error.ServiceUnknown"
        | "org.freedesktop.DBus.Error.NameHasNoOwner"
        | "org.freedesktop.DBus.Error.UnknownObject"
        | "org.freedesktop.DBus.Error.UnknownMethod"
        | "org.freedesktop.DBus.Error.AccessDenied" => Status::NoDevice,
        _ => Status::Failed,
    }
}

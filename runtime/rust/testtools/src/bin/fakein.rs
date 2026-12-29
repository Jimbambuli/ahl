//! fakein STEP...: puts input into the tests' KWin (org_kde_kwin_fake_input). Steps:
//!   abs X Y | rel X Y              the pointer (a locked one sees only rel)
//!   btn CODE 0|1 | key CODE 0|1    a button, a key (linux/input-event-codes.h)
//!   axis VALUE | haxis VALUE       the wheel, down and across
//!   tdown ID X Y | tmove ID X Y | tup ID | tframe | tcancel      a finger
//!   sleep MS
//!   hold                           stays until it is killed (KWin's seat has a pointer, touch and keyboard only while such a client is there)
//!   mark PATH | until PATH MS      makes PATH once KWin has all steps so far; waits for it (the test's steps meanwhile, not a fixed time)
//! A step that is none ends it before the first one: an input that is missing would look like an app that does not react.

#![forbid(unsafe_code)]

use base::{About, Failed, Result};
use std::path::PathBuf;
use std::process::ExitCode;
use std::time::Duration;
use testtools::fake_input::org_kde_kwin_fake_input::OrgKdeKwinFakeInput;
use wayland_client::protocol::wl_registry;
use wayland_client::{delegate_noop, Connection, Dispatch, EventQueue, QueueHandle};

#[derive(Debug, PartialEq)]
enum Step {
    Abs(f64, f64),
    Rel(f64, f64),
    Button(u32, u32),
    Key(u32, u32),
    Axis(u32, f64),
    Down(u32, f64, f64),
    Move(u32, f64, f64),
    Up(u32),
    Frame,
    Cancel,
    Sleep(Duration),
    Hold,
    Mark(PathBuf),
    Until(PathBuf, Duration),
}

/// The steps of the command line.
fn steps(args: &[String]) -> Result<Vec<Step>> {
    let mut left = args.iter();
    let mut steps = vec![];
    while let Some(name) = left.next() {
        steps.push(step(name, &mut left).ok_or_else(|| Failed { status: 2, text: format!("unknown or incomplete step '{name}'") })?);
    }
    Ok(steps)
}

fn step<'a>(name: &str, left: &mut impl Iterator<Item = &'a String>) -> Option<Step> {
    fn number(text: &str) -> Option<u32> {
        text.strip_prefix("0x").map_or_else(|| text.parse().ok(), |hex| u32::from_str_radix(hex, 16).ok())
    }
    let mut next = || left.next();
    macro_rules! place {
        () => {
            next()?.parse::<f64>().ok().filter(|v| v.is_finite())?
        };
    }
    macro_rules! code {
        () => {
            number(next()?)?
        };
    }
    macro_rules! time {
        () => {
            Duration::try_from_secs_f64(place!() / 1000.0).ok()?
        };
    }
    Some(match name {
        "abs" => Step::Abs(place!(), place!()),
        "rel" => Step::Rel(place!(), place!()),
        "btn" => Step::Button(code!(), code!()),
        "key" => Step::Key(code!(), code!()),
        "axis" => Step::Axis(0, place!()),
        "haxis" => Step::Axis(1, place!()),
        "tdown" => Step::Down(code!(), place!(), place!()),
        "tmove" => Step::Move(code!(), place!(), place!()),
        "tup" => Step::Up(code!()),
        "tframe" => Step::Frame,
        "tcancel" => Step::Cancel,
        "sleep" => Step::Sleep(time!()),
        "hold" => Step::Hold,
        "mark" => Step::Mark(next()?.into()),
        "until" => Step::Until(next()?.into(), time!()),
        _ => return None,
    })
}

#[derive(Default)]
struct State {
    input: Option<OrgKdeKwinFakeInput>,
}

fn main() -> ExitCode {
    base::ended("fakein", run())
}

fn run() -> Result<()> {
    let steps = steps(&std::env::args().skip(1).collect::<Vec<_>>())?;
    let connection = base::wayland::connect()?;
    let (mut queue, mut state) = (connection.new_event_queue(), State::default());
    connection.display().get_registry(&queue.handle(), ());
    queue.roundtrip(&mut state).about("the globals")?;
    let input = state.input.clone().ok_or_else(|| Failed { status: 2, text: "org_kde_kwin_fake_input not offered".into() })?;
    input.authenticate("fakein".into(), "test input".into());
    for step in steps {
        if step == Step::Hold {
            while queue.blocking_dispatch(&mut state).is_ok() {}
            return Ok(());
        }
        make(step, &input, &mut queue, &mut state)?;
        queue.flush().about("KWin")?;
    }
    arrived(&mut queue, &mut state)
}

/// Until KWin has all steps so far.
fn arrived(queue: &mut EventQueue<State>, state: &mut State) -> Result<()> {
    queue.roundtrip(state).map(|_| ()).map_err(|e| Failed { status: 3, text: format!("protocol error: {e}") })
}

fn make(step: Step, input: &OrgKdeKwinFakeInput, queue: &mut EventQueue<State>, state: &mut State) -> Result<()> {
    match step {
        Step::Abs(x, y) => input.pointer_motion_absolute(x, y),
        Step::Rel(x, y) => input.pointer_motion(x, y),
        Step::Button(code, down) => input.button(code, down),
        Step::Key(code, down) => input.keyboard_key(code, down),
        Step::Axis(axis, value) => input.axis(axis, value),
        Step::Down(id, x, y) => input.touch_down(id, x, y),
        Step::Move(id, x, y) => input.touch_motion(id, x, y),
        Step::Up(id) => input.touch_up(id),
        Step::Frame => input.touch_frame(),
        Step::Cancel => input.touch_cancel(),
        Step::Hold => {}
        Step::Sleep(time) => {
            arrived(queue, state)?;
            std::thread::sleep(time);
        }
        Step::Mark(path) => {
            arrived(queue, state)?;
            std::fs::write(&path, "").about(path.display())?;
        }
        Step::Until(path, time) => {
            arrived(queue, state)?;
            base::wait::until_there(&[&path], None, time).about(path.display())?;
        }
    }
    Ok(())
}

impl Dispatch<wl_registry::WlRegistry, ()> for State {
    fn event(s: &mut Self, r: &wl_registry::WlRegistry, e: wl_registry::Event, _: &(), _: &Connection, all: &QueueHandle<Self>) {
        match e {
            wl_registry::Event::Global { name, interface, version } if interface == "org_kde_kwin_fake_input" => {
                s.input = Some(r.bind(name, version.min(4), all, ()));
            }
            _ => {}
        }
    }
}
delegate_noop!(State: ignore OrgKdeKwinFakeInput);

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_command_line() {
        let steps = |line: &str| steps(&line.split(' ').map(String::from).collect::<Vec<_>>());
        let all = steps("abs 5 -5.5 btn 0x110 1 sleep 80 tdown 0 1 2 tframe until /a 50 hold").unwrap();
        let ms = Duration::from_millis;
        let want = [
            Step::Abs(5.0, -5.5),
            Step::Button(272, 1),
            Step::Sleep(ms(80)),
            Step::Down(0, 1.0, 2.0),
            Step::Frame,
            Step::Until("/a".into(), ms(50)),
            Step::Hold,
        ];
        assert_eq!(all, want);
        for wrong in ["at 5 5", "abs 5", "abs 5 x", "btn -1 1", "sleep -1", "tup", "mark"] {
            assert_eq!(steps(wrong).unwrap_err().status, 2, "{wrong}");
        }
    }
}

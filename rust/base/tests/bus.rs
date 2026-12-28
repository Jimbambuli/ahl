//! base::bus on a bus of its own (dbus-daemon with AHL's data/bus.conf, which starts no service).

use base::bus::{body, Bus, Call, CallError, Event, Rule, Which};
use base::wait;
use std::io::{BufRead, BufReader};
use std::os::fd::AsFd;
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

const LONG: Duration = Duration::from_secs(20);
const NAME: &str = "test.ahl.Service";

struct Daemon(Child, String);

impl Daemon {
    fn new() -> Daemon {
        let conf = concat!("--config-file=", env!("CARGO_MANIFEST_DIR"), "/../../data/bus.conf");
        let mut d = Command::new("dbus-daemon").args([conf, "--nofork", "--print-address"]).stdout(Stdio::piped()).spawn().expect("dbus-daemon");
        let mut address = String::new();
        BufReader::new(d.stdout.take().unwrap()).read_line(&mut address).unwrap();
        Daemon(d, address.trim().into())
    }

    fn bus(&self) -> Bus<&'static str> {
        Bus::open(Which::At(&self.1), LONG).unwrap()
    }
}

impl Drop for Daemon {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

/// The next event of BUS.
fn next(bus: &mut Bus<&'static str>, kept: &mut Vec<Event<&'static str>>) -> Event<&'static str> {
    let end = Instant::now() + LONG;
    while kept.is_empty() {
        assert!(Instant::now() < end, "nothing came");
        wait::any(&[bus.as_fd()], bus.end().or(Some(end))).unwrap();
        kept.extend(bus.events());
    }
    kept.remove(0)
}

fn dbus(method: &str) -> Call<'_> {
    Call::new("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", method)
}

fn own(bus: &mut Bus<&'static str>, method: &str) {
    let answer = if method == "RequestName" { bus.ask(dbus(method), &(NAME, 4u32)) } else { bus.ask(dbus(method), &(NAME,)) };
    assert_eq!(body::<u32>(&answer.unwrap()).unwrap(), 1);
}

fn call(method: &str) -> Call<'_> {
    Call::new(NAME, "/a", "a.B", method)
}

/// Answers N calls: Echo with its argument, Refuse with an error, others not at all.
fn serve(mut bus: Bus<&'static str>, n: u32) -> Bus<&'static str> {
    let (mut kept, mut came) = (vec![], 0);
    while came < n {
        let Event::Call(m) = next(&mut bus, &mut kept) else { continue };
        came += 1;
        match m.header().member().unwrap().as_str() {
            "Echo" => bus.reply(&m, &(body::<String>(&m).unwrap(),)).unwrap(),
            "Refuse" => bus.refuse(&m, "a.Error", "no").unwrap(),
            _ => {}
        }
    }
    bus
}

#[test]
fn calls_and_their_answers() {
    let daemon = Daemon::new();
    let (mut service, mut client, mut kept) = (daemon.bus(), daemon.bus(), vec![]);
    own(&mut service, "RequestName");
    service.take_calls();
    let serving = std::thread::spawn(move || serve(service, 4));
    client.call("echo", call("Echo"), &("x",));
    client.call("silent", call("Silent").within(Duration::from_millis(300)), &());
    client.call("refuse", call("Refuse"), &());
    let Event::Answer("echo", Ok(m)) = next(&mut client, &mut kept) else { panic!() };
    assert_eq!(body::<String>(&m).unwrap(), "x");
    assert!(matches!(body::<u32>(&m), Err(CallError::Unfit(_))));
    let Event::Answer("refuse", Err(e)) = next(&mut client, &mut kept) else { panic!() };
    assert_eq!(e, CallError::Refused { name: "a.Error".into(), text: "no".into() });
    assert!(matches!(next(&mut client, &mut kept), Event::Answer("silent", Err(CallError::Late))));
    // one that waits keeps what comes meanwhile
    client.call("nobody", Call::new("test.ahl.Nobody", "/", "a.B", "C"), &());
    assert_eq!(body::<String>(&client.ask(call("Echo"), &("y",)).unwrap()).unwrap(), "y");
    let Event::Answer("nobody", Err(e)) = next(&mut client, &mut kept) else { panic!() };
    assert_eq!(e.name(), "org.freedesktop.DBus.Error.ServiceUnknown");
    client.call("no path", Call::new(NAME, "a", "a.B", "C"), &());
    assert!(matches!(next(&mut client, &mut kept), Event::Answer("no path", Err(CallError::Unfit(_)))));
    // a program that serves nothing says so to who calls it
    let me = client.me();
    let asking = std::thread::spawn(move || {
        let mut other = serving.join().unwrap();
        other.ask(Call::new(&me, "/", "a.B", "C"), &()).unwrap_err()
    });
    while !asking.is_finished() {
        wait::any(&[client.as_fd()], Some(Instant::now() + Duration::from_millis(50))).unwrap();
        assert!(client.events().is_empty());
    }
    assert_eq!(asking.join().unwrap().name(), "org.freedesktop.DBus.Error.UnknownObject");
}

#[test]
fn names_and_signals() {
    let daemon = Daemon::new();
    let (mut service, mut other, mut client, mut kept) = (daemon.bus(), daemon.bus(), daemon.bus(), vec![]);
    client.watch("name", NAME).unwrap();
    assert!(matches!(next(&mut client, &mut kept), Event::Owner("name", None)));
    let rule = Rule { sender: Some(NAME), path: Some("/a"), below: true, interface: Some("a.B"), signal: None };
    let listening = client.listen("signal", &rule).unwrap();
    own(&mut service, "RequestName");
    assert!(matches!(next(&mut client, &mut kept), Event::Owner("name", Some(o)) if o == service.me()));
    let mut came = |client: &mut Bus<&'static str>| {
        let Event::Signal("signal", m) = next(client, &mut kept) else { panic!() };
        body::<u32>(&m).unwrap()
    };
    // of what is sent only what the rule names, and only from the owner of the name, also where another sends it to this connection alone
    for (path, interface, n) in [("/a", "a.B", 1u32), ("/ab", "a.B", 2), ("/a/b", "a.B", 3), ("/a", "a.C", 4)] {
        other.emit(path, interface, "S", &(n + 10,)).unwrap();
        service.emit(path, interface, "S", &(n,)).unwrap();
    }
    send_to(&daemon, &client.me());
    service.emit("/a", "a.B", "S", &(5u32,)).unwrap();
    assert_eq!([came(&mut client), came(&mut client), came(&mut client)], [1, 3, 5]);
    client.forget(listening);
    client.ask(dbus("GetId"), &()).unwrap();
    service.emit("/a", "a.B", "S", &(6u32,)).unwrap();
    own(&mut service, "ReleaseName");
    assert!(matches!(next(&mut client, &mut kept), Event::Owner("name", None)));
    own(&mut other, "RequestName");
    assert!(matches!(next(&mut client, &mut kept), Event::Owner("name", Some(o)) if o == other.me()));
    assert!(client.watch("no", "not a name").is_err());
}

/// A signal of another program sent to the connection TO alone, which no match rule holds up.
fn send_to(daemon: &Daemon, to: &str) {
    futures_lite::future::block_on(async {
        let c = zbus::connection::Builder::address(&*daemon.1).unwrap().build().await.unwrap();
        c.emit_signal(Some(to), "/a", "a.B", "S", &(99u32,)).await.unwrap();
        // (the bus has it before it answers)
        c.call_method(Some("org.freedesktop.DBus"), "/", Some("org.freedesktop.DBus"), "GetId", &()).await.unwrap();
    });
}

#[test]
fn a_bus_that_ends_or_hangs() {
    let daemon = Daemon::new();
    let (mut client, mut service, mut kept) = (daemon.bus(), daemon.bus(), vec![]);
    own(&mut service, "RequestName");
    client.watch("name", NAME).unwrap();
    assert!(matches!(next(&mut client, &mut kept), Event::Owner("name", Some(_))));
    service.take_calls();
    client.call("open", Call { limit: None, ..call("Silent") }, &());
    client.ask(dbus("GetId"), &()).unwrap();
    drop(daemon);
    assert!(matches!(next(&mut client, &mut kept), Event::Answer("open", Err(CallError::Closed))));
    assert!(matches!(next(&mut client, &mut kept), Event::Owner("name", None)));
    assert!(matches!(next(&mut client, &mut kept), Event::Closed));
    client.call("after", call("Echo"), &());
    assert!(matches!(next(&mut client, &mut kept), Event::Answer("after", Err(CallError::Closed))));
    assert_eq!(client.ask(call("Echo"), &()).unwrap_err(), CallError::Closed);
    // one that takes the connection and says nothing
    let at = std::env::temp_dir().join(format!("ahl-bus-{}", std::process::id()));
    let _socket = std::os::unix::net::UnixListener::bind(&at).unwrap();
    let begin = Instant::now();
    assert!(Bus::<u8>::open(Which::At(&format!("unix:path={}", at.display())), Duration::from_millis(200)).is_err());
    assert!(begin.elapsed() < Duration::from_secs(5));
    std::fs::remove_file(at).unwrap();
    assert!(Bus::<u8>::open(Which::At("unix:path=/none/there"), LONG).is_err());
    let mut none = Bus::open_or_none(Which::At("unix:path=/none/there"), LONG).unwrap();
    none.watch("name", NAME).unwrap();
    none.call("call", call("Echo"), &());
    let mut kept = vec![];
    assert!(matches!(next(&mut none, &mut kept), Event::Owner("name", None)));
    assert!(matches!(next(&mut none, &mut kept), Event::Answer("call", Err(CallError::Closed))));
}

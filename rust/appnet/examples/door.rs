//! door PROGRAM NAME PATH: as `ahl sandbox` for an app, for tests/appnet.sh.

#![forbid(unsafe_code)]

fn main() {
    let a: Vec<String> = std::env::args().skip(1).collect();
    let [program, name, path] = &a[..] else { panic!("door PROGRAM NAME PATH") };
    if let Err(e) = appnet::door(program.as_ref(), name, path.as_ref()) {
        eprintln!("door: {}", e.text);
        std::process::exit(1);
    }
}

//! door PROGRAM UID[s] NAME PATH (s: the sandbox of the system's packages): as `ahl sandbox` for an app, for tests/appnet.sh.

#![forbid(unsafe_code)]

fn main() {
    let a: Vec<String> = std::env::args().skip(1).collect();
    let [program, uid, name, path] = &a[..] else { panic!("door PROGRAM UID[s] NAME PATH") };
    let sandbox = appnet::Sandbox { uid: uid.trim_end_matches('s').parse().unwrap(), shared: uid.ends_with('s'), name };
    if let Err(e) = appnet::door(program.as_ref(), &sandbox, path.as_ref()) {
        eprintln!("door: {}", e.text);
        std::process::exit(1);
    }
}

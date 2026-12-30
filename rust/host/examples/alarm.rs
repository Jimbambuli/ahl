//! host::alarm alone, as TREE/own/bin/ahl beside ahl_desktop, for tests/alarm.sh: follow SECONDS [beside a world for that long], remove [as ahl --uninstall],
//! boot [what the timer runs: when, into $HOME/boot].

use base::Result;
use host::alarm::{ask, remove, Alarm};
use std::io::Write;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

fn main() -> Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let ahl = host::Install::find()?;
    match args.iter().map(|a| &**a).collect::<Vec<_>>()[..] {
        ["follow", seconds] => {
            let Some(mut alarm) = Alarm::new(&ahl, ask(&ahl))? else {
                println!("nothing wakes this computer");
                return Ok(());
            };
            let end = Instant::now() + Duration::from_secs(seconds.parse().unwrap());
            while Instant::now() < end {
                alarm.follow()?;
                std::thread::sleep(Duration::from_millis(100));
            }
        }
        ["remove"] => remove(&ahl)?,
        ["boot"] => {
            let file = std::env::var("HOME").unwrap() + "/boot";
            let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs();
            writeln!(std::fs::File::options().create(true).append(true).open(file).unwrap(), "{now}").unwrap();
        }
        _ => println!("usage: follow SECONDS | remove | boot"),
    }
    Ok(())
}

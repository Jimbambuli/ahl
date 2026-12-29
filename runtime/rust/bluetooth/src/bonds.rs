//! The pairings this world made, the only ones it may remove: their addresses in the file AHL_BLUETOOTH_BONDS, one in a line.

use crate::protocol::Address;
use std::collections::BTreeSet;
use std::path::PathBuf;

pub struct Bonds {
    file: Option<PathBuf>,
    all: BTreeSet<Address>,
}

impl Bonds {
    pub fn load(file: Option<PathBuf>) -> Bonds {
        let text = file.as_ref().and_then(|f| std::fs::read_to_string(f).ok()).unwrap_or_default();
        Bonds { file, all: text.lines().filter_map(|l| Address::parse(l, ':')).collect() }
    }

    pub fn has(&self, a: Address) -> bool {
        self.all.contains(&a)
    }

    pub fn add(&mut self, a: Address) {
        eprintln!("ahl_bluetooth: paired with {a}");
        if self.all.insert(a) {
            self.save();
        }
    }

    /// Forgets those that GONE says of.
    pub fn forget(&mut self, gone: impl Fn(Address) -> bool) {
        let before = self.all.len();
        self.all.retain(|a| {
            let gone = gone(*a);
            if gone {
                eprintln!("ahl_bluetooth: the pairing with {a} is gone");
            }
            !gone
        });
        if self.all.len() != before {
            self.save();
        }
    }

    /// Whole or as before.
    fn save(&self) {
        let Some(file) = &self.file else { return };
        let text: String = self.all.iter().flat_map(|a| [a.to_string(), "\n".into()]).collect();
        let new = file.with_extension("new");
        if let Err(e) = std::fs::write(&new, text).and_then(|()| std::fs::rename(&new, file)) {
            eprintln!("ahl_bluetooth: {}: {e}", file.display());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn kept_in_the_file() {
        let file = std::env::temp_dir().join(format!("ahl-bonds-{}", std::process::id()));
        std::fs::write(&file, "01:02:03:04:05:06\nno address\n\n01:02:03:04:05:06\n").unwrap();
        let (one, two) = (Address([1, 2, 3, 4, 5, 6]), Address([1, 2, 3, 4, 5, 7]));
        let mut b = Bonds::load(Some(file.clone()));
        assert!(b.has(one) && !b.has(two));
        b.add(two);
        b.forget(|a| a == one);
        assert_eq!(std::fs::read_to_string(&file).unwrap(), "01:02:03:04:05:07\n");
        assert!(Bonds::load(Some(file.clone())).has(two));
        std::fs::remove_file(file).unwrap();
        assert!(!Bonds::load(None).has(two));
    }
}

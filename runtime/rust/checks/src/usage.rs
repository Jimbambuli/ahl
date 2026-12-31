//! What AHL takes of the machine without the apps, for AHL Settings: the memory and the processor time of all its processes, those beside the world's
//! sandbox and in its sandboxes too. Asked here because the kernel shows another process' memory only to who made its user namespace; that is the user's
//! process outside. Only sums go out.
//!
//! AHL's processes are those of the session `ahl broker` leads and all below them, with the AppImage's own. An app's are its sandbox's first process, which
//! the broker names by its number in the world, and all below that: the app's render server too.

use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::time::{Duration, Instant};

/// The kernel walks a process' pages to count them: some 60 ms for all of AHL's.
const MEMORY_AGE: Duration = Duration::from_secs(10);

/// A process as last seen.
struct Seen {
    started: u64,
    /// utime and stime (clock ticks)
    ticks: u64,
    /// its number in the world, 0: not in it
    inner: u32,
}

struct Stat {
    above: u32,
    session: u32,
    ticks: u64,
    started: u64,
}

pub struct Usage {
    proc: PathBuf,
    cgroups: PathBuf,
    seen: HashMap<u32, Seen>,
    /// the world's first process, of which pid namespace
    world: Option<(u32, u64, u64)>,
    /// used by AHL without the apps since the first look
    ticks: u64,
    memory: Option<(Instant, u64, u64)>,
}

impl Default for Usage {
    fn default() -> Usage {
        Usage::at("/proc".into(), "/sys/fs/cgroup".into())
    }
}

impl Usage {
    pub fn at(proc: PathBuf, cgroups: PathBuf) -> Usage {
        Usage { proc, cgroups, seen: HashMap::new(), world: None, ticks: 0, memory: None }
    }

    /// WORLD: the inode of the world's pid namespace; APPS: the apps' first processes, as the world numbers them. "KB KB_WITH_APPS TICKS", memory as PSS: what processes
    /// share counts once.
    pub fn answer(&mut self, world: u64, apps: &HashSet<u32>) -> Option<String> {
        let all = self.processes();
        let (first, level) = self.first(&all, world)?;
        let session = all.get(&first)?.session;
        let mut below: HashMap<u32, Vec<u32>> = HashMap::new();
        all.iter().for_each(|(p, s)| below.entry(s.above).or_default().push(*p));

        let looked = !self.seen.is_empty();
        let mut now = HashMap::new();
        let (mut own, mut of_apps) = (vec![], vec![]);
        let mut todo: Vec<(u32, bool)> = all.iter().filter(|(_, s)| s.session == session).map(|(p, _)| (*p, false)).collect();
        todo.extend(self.image(session).into_iter().map(|p| (p, false)));
        // (an app's process is found below its sandbox's first one, not by its session: those have others)
        while let Some((p, in_app)) = todo.pop() {
            let Some(s) = all.get(&p).filter(|_| !now.contains_key(&p)) else { continue };
            let before = self.seen.get(&p).filter(|b| b.started == s.started);
            let inner = before.map_or_else(|| self.inner(p, level), |b| b.inner);
            let in_app = in_app || apps.contains(&inner);
            // (one that is new since the last look has used all its time since then)
            if !in_app && looked {
                self.ticks += s.ticks.saturating_sub(before.map_or(0, |b| b.ticks));
            }
            if in_app { &mut of_apps } else { &mut own }.push(p);
            now.insert(p, Seen { started: s.started, ticks: s.ticks, inner });
            todo.extend(below.get(&p).into_iter().flatten().map(|c| (*c, in_app)));
        }
        self.seen = now;
        if self.memory.is_none_or(|(at, ..)| at.elapsed() >= MEMORY_AGE) {
            let sum = |of: &[u32]| of.iter().map(|p| self.pss(*p)).sum::<u64>();
            let without = sum(&own);
            self.memory = Some((Instant::now(), without, without + sum(&of_apps)));
        }
        let (_, without, with) = self.memory?;
        Some(format!("{without} {with} {}\n", self.ticks))
    }

    fn text(&self, p: u32, file: &str) -> Option<String> {
        std::fs::read(self.proc.join(p.to_string()).join(file)).ok().map(|t| String::from_utf8_lossy(&t).into_owned())
    }

    fn processes(&self) -> HashMap<u32, Stat> {
        let numbers = std::fs::read_dir(&self.proc).into_iter().flatten().flatten().filter_map(|e| e.file_name().to_str()?.parse().ok());
        numbers.filter_map(|p| Some((p, stat(&self.text(p, "stat")?)?))).collect()
    }

    /// The process' numbers, from this pid namespace inwards.
    fn numbers(&self, p: u32) -> Vec<u32> {
        let status = self.text(p, "status").unwrap_or_default();
        status.lines().find_map(|l| l.strip_prefix("NSpid:")).unwrap_or("").split_whitespace().filter_map(|n| n.parse().ok()).collect()
    }

    fn inner(&self, p: u32, level: usize) -> u32 {
        self.numbers(p).get(level).copied().unwrap_or(0)
    }

    /// The world's first process, and how far in its numbers are.
    fn first(&mut self, all: &HashMap<u32, Stat>, world: u64) -> Option<(u32, usize)> {
        let known = self.world.filter(|(p, started, of)| *of == world && all.get(p).is_some_and(|s| s.started == *started));
        let first = known.map(|w| w.0).or_else(|| {
            let is_world =
                |p: &u32| std::fs::read_link(self.proc.join(p.to_string()).join("ns/pid")).is_ok_and(|l| l.as_os_str() == &*format!("pid:[{world}]"));
            all.keys().copied().filter(is_world).find(|p| self.numbers(*p).last() == Some(&1))
        })?;
        if known.is_none() {
            // (another world: nothing of the one before counts)
            self.seen.clear();
            self.memory = None;
            self.world = Some((first, all.get(&first)?.started, world));
        }
        Some((first, self.numbers(first).len().checked_sub(1)?))
    }

    /// In a scope of its own (host::scope) AHL has the process that serves the AppImage's mount in its cgroup, which is not below it.
    fn image(&self, session: u32) -> Vec<u32> {
        let own = self.text(session, "cgroup").unwrap_or_default();
        let Some(c) = own.lines().find_map(|l| l.strip_prefix("0::/")).filter(|c| c.ends_with(".scope/world")) else { return vec![] };
        let all = std::fs::read_to_string(self.cgroups.join(c).join("cgroup.procs")).unwrap_or_default();
        all.lines().filter_map(|l| l.parse().ok()).collect()
    }

    fn pss(&self, p: u32) -> u64 {
        let all = self.text(p, "smaps_rollup").unwrap_or_default(); // (ended meanwhile)
        all.lines().find_map(|l| l.strip_prefix("Pss:")).and_then(|l| l.trim().strip_suffix(" kB")?.parse().ok()).unwrap_or(0)
    }
}

/// /proc/PID/stat; the name in it may have any character.
fn stat(text: &str) -> Option<Stat> {
    let f: Vec<&str> = text.get(text.rfind(')')? + 1..)?.split_whitespace().collect();
    let n = |i: usize| f.get(i)?.parse::<u64>().ok();
    Some(Stat { above: n(1)? as u32, session: n(3)? as u32, ticks: n(11)? + n(12)?, started: n(19)? })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

    /// NUMBERS: from the outermost pid namespace, 76, inwards
    fn process(at: &Path, p: u32, above: u32, session: u32, ticks: u64, numbers: &str, kb: u64) {
        let d = at.join(p.to_string());
        std::fs::create_dir_all(d.join("ns")).unwrap();
        let zeros = "0 ".repeat(6);
        std::fs::write(d.join("stat"), format!("{p} (a) b) S {above} 0 {session} 0 0 0 0 0 0 0 {ticks} 0 {zeros}{}", p + 1000)).unwrap();
        std::fs::write(d.join("status"), format!("Name:\ta\nNSpid:\t{numbers}\n")).unwrap();
        std::fs::write(d.join("smaps_rollup"), format!("00-ff ---p [rollup]\nRss: 9999 kB\nPss:   {kb} kB\nPss_Dirty: 1 kB\n")).unwrap();
        let _ = std::os::unix::fs::symlink(format!("pid:[{}]", 76 + numbers.matches(' ').count()), d.join("ns/pid"));
    }

    #[test]
    fn ahl_without_its_apps() {
        let at = std::env::temp_dir().join(format!("ahl-usage-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&at);
        process(&at, 5, 1, 5, 500, "5", 9000); // somebody else's
        process(&at, 10, 1, 10, 7, "10", 1); // ahl broker
        process(&at, 11, 10, 10, 1, "11", 2);
        process(&at, 12, 11, 10, 1, "12 1", 4); // the world's first
        process(&at, 13, 12, 13, 100, "13 2", 8); // of a session of its own
        process(&at, 20, 13, 13, 50, "20 40", 16); // an app's sandbox
        process(&at, 21, 20, 21, 50, "21 41 1", 32);
        process(&at, 30, 1, 10, 0, "30", 64); // its parent ended
        let mut u = Usage::at(at.clone(), at.clone());
        assert_eq!(u.answer(99, &HashSet::new()), None);
        let apps = HashSet::from([40]);
        assert_eq!(u.answer(77, &apps).as_deref(), Some("79 127 0\n"));
        process(&at, 13, 12, 13, 103, "13 2", 8);
        process(&at, 21, 20, 21, 90, "21 41 1", 32);
        process(&at, 14, 13, 13, 5, "14 3", 8); // new
        assert_eq!(u.answer(77, &apps).as_deref(), Some("79 127 8\n")); // (the memory is not counted again yet)
        std::fs::remove_dir_all(at.join("14")).unwrap();
        assert_eq!(u.answer(77, &apps).as_deref(), Some("79 127 8\n"));
        u.memory = None;
        assert_eq!(u.answer(77, &HashSet::new()).as_deref(), Some("127 127 8\n")); // (the app's time before counts nowhere)
        std::fs::remove_dir_all(&at).unwrap();
    }
}

//! How far a start is: the bar goes as the time does, by when each step came in the last ones. Each start that ends well writes the file TIMES anew, `MS STEP` a line, the mean
//! of what it was and what it is now. Until there is one, the times AHL brings along (data/splash-times.txt: such a file); without any each step is a point (`points N`).

use std::io::Read;
use std::path::PathBuf;
use std::time::Instant;

/// More than a start has; the lines are the world's.
const STEPS: usize = 1000;
const LONGEST: usize = 100;

pub struct Times {
    file: PathBuf,
    begun: Instant,
    /// the last starts' steps, this computer's OWN or those given; and this one's
    own: bool,
    known: Vec<(String, u32)>,
    now: Vec<(String, u32)>,
    /// the last step that is known: when it came then, and now
    at: (u32, u32),
    /// how many steps there are
    points: usize,
    /// this start does what later ones need not
    first: bool,
}

/// A step's name, which stays when others come or go: without its number. None: not one of a start.
fn name(line: &str) -> Option<String> {
    let mut words = line.split(' ');
    let word = words.next()?;
    let rest = words.collect::<Vec<_>>();
    let name = match (word, rest.as_slice()) {
        ("app" | "done", []) => word.into(),
        ("step", [_]) => line.into(),
        ("services" | "appstep", [_, _, name @ ..]) => format!("{word} {}", name.join(" ")),
        _ => return None,
    };
    (name.len() <= LONGEST).then_some(name)
}

impl Times {
    pub fn read(file: PathBuf, given: Option<PathBuf>, begun: Instant) -> Times {
        let text = |file: &PathBuf| {
            let mut text = String::new();
            std::fs::File::open(file).and_then(|f| f.take((STEPS * (LONGEST + 12)) as u64).read_to_string(&mut text)).ok().map(|_| text)
        };
        let own = text(&file);
        let (own, text) = (own.is_some(), own.or_else(|| given.as_ref().and_then(text)).unwrap_or_default());
        let step = |l: &str| l.split_once(' ').and_then(|(ms, name)| Some((name.to_string(), ms.parse().ok()?)));
        Times { file, begun, own, known: text.lines().filter_map(step).collect(), now: vec![], at: (0, 0), points: 0, first: false }
    }

    fn known(&self, name: &str) -> Option<u32> {
        self.known.iter().find(|(n, _)| n == name).map(|(_, ms)| *ms)
    }

    pub fn came(&mut self, line: &str, now: Instant) {
        self.first |= line == "first";
        if let Some(n) = line.strip_prefix("points ").and_then(|n| n.parse().ok()) {
            self.points = n;
        }
        let Some(name) = name(line).filter(|n| self.now.len() < STEPS && !self.now.iter().any(|(o, _)| o == n)) else { return };
        let ms = (now - self.begun).as_millis() as u32;
        if let Some(then) = self.known(&name).filter(|t| *t >= self.at.0) {
            self.at = (then, ms);
        }
        let done = name == "done";
        self.now.push((name, ms));
        if done && !self.first && self.now.iter().any(|(n, _)| n.starts_with("services ")) {
            let _ = self.write(); // (the next bar is as this one)
        }
    }

    fn write(&self) -> std::io::Result<()> {
        let mean = |(name, ms): &(String, u32)| format!("{} {name}\n", self.known(name).filter(|_| self.own).map_or(*ms, |k| k.midpoint(*ms)));
        let new = self.file.with_extension("new");
        std::fs::write(&new, self.now.iter().map(mean).collect::<String>())?;
        std::fs::rename(new, &self.file)
    }

    /// How full the bar is. By the time: not beyond the step that is next. NOW: none, if it moves with the steps alone.
    pub fn level(&self, now: Option<Instant>) -> f32 {
        let Some(whole) = self.known("done").filter(|w| *w > 0) else {
            return (self.now.len() as f32 / self.points.max(1) as f32).min(1.0);
        };
        let next = self.known.iter().map(|(_, ms)| *ms).filter(|ms| *ms > self.at.0).min().unwrap_or(whole);
        let since = now.map_or(0, |n| ((n - self.begun).as_millis() as u32).saturating_sub(self.at.1));
        (self.at.0.saturating_add(since).min(next) as f32 / whole as f32).min(1.0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    #[test]
    fn names() {
        for (line, want) in [
            ("services 3 181 native service a", Some("services native service a")),
            ("appstep 1 3 task", Some("appstep task")),
            ("step Gpu", Some("step Gpu")),
            ("app", Some("app")),
            ("app Hello", None),
            ("start", None),
            ("percent 4", None),
        ] {
            assert_eq!(name(line).as_deref(), want, "{line}");
        }
        assert_eq!(name(&format!("step {}", "x".repeat(LONGEST))), None);
    }

    #[test]
    fn the_next_start_goes_as_the_last() {
        let file = std::env::temp_dir().join(format!("ahl-times-{}", std::process::id()));
        let given = file.with_extension("given");
        let begun = Instant::now();
        let at = |ms| begun + Duration::from_millis(ms);
        let start = |steps: &[(&str, u64)]| {
            let mut t = Times::read(file.clone(), Some(given.clone()), begun);
            steps.iter().for_each(|(l, ms)| t.came(l, at(*ms)));
        };
        let mut t = Times::read(file.clone(), None, begun);
        for (line, want) in [
            ("start", 0.0),
            ("points 4", 0.0),
            ("step Gpu", 0.25),
            ("services 1 2 a", 0.5),
            ("services 1 2 a", 0.5),
            ("app Hello", 0.5),
            ("app", 0.75),
            ("appstep 1 3 task", 1.0),
        ] {
            t.came(line, at(5));
            assert_eq!(t.level(Some(at(9000))), want, "{line}");
        }
        start(&[("first", 1), ("services 1 2 a", 500), ("done", 90_000)]); // (not as the others)
        start(&[("app", 100), ("done", 200)]); // (the world ran)
        assert!(!file.exists());

        // those given until there are own ones, which they do not change
        std::fs::write(&given, "3000 step Gpu\n6000 done\n").unwrap();
        let mut t = Times::read(file.clone(), Some(given.clone()), begun);
        t.came("step Gpu", at(1000));
        assert_eq!(t.level(Some(at(1000))), 0.5);
        start(&[("step Gpu", 1000), ("services 1 2 a", 2000), ("services 2 2 b", 6000), ("done", 10_000)]);
        let mut t = Times::read(file.clone(), None, begun);
        let level = |t: &Times, ms| (t.level(Some(at(ms))) * 100.0).round();
        assert_eq!((level(&t, 0), level(&t, 500), level(&t, 9000)), (0.0, 5.0, 10.0));
        t.came("services 1 3 a", at(1000)); // (sooner than the last time)
        assert_eq!((level(&t, 1000), level(&t, 3000), level(&t, 9000)), (20.0, 40.0, 60.0));
        t.came("step Gpu", at(3000)); // (later than another that it was before)
        t.came("services 2 3 new", at(3000));
        assert_eq!(level(&t, 3000), 40.0);
        t.came("done", at(6000));
        assert_eq!(level(&t, 6000), 100.0);
        assert_eq!(std::fs::read_to_string(&file).unwrap(), "1500 services a\n2000 step Gpu\n3000 services new\n8000 done\n");
        [file, given].iter().for_each(|f| std::fs::remove_file(f).unwrap());
    }
}

//! How far appimageupdatetool is: "12.5% done (3.10 of 24.80 MiB)...", both of the whole file, and once "... from seed files: 80.25% ...", what need not be loaded.

#[derive(Default)]
pub struct Progress {
    /// all in hundredths: per cent, per cent, MiB
    done: Option<u64>,
    seed: Option<u64>,
    size: Option<u64>,
    told: Option<(u64, u64)>,
}

impl Progress {
    /// What it said; true: it went on.
    pub fn read(&mut self, said: &str) -> bool {
        if let Some((_, rest)) = said.split_once("from seed files: ") {
            let n = rest.split_once('%').and_then(|(n, _)| hundredths(n));
            self.seed = n.or(self.seed);
        }
        let Some((before, after)) = said.split_once("% done") else { return false };
        let number = before.rfind(|c: char| !c.is_ascii_digit() && c != '.').map_or(before, |i| &before[i + 1..]);
        let Some(done) = hundredths(number) else { return false };
        if let Some((_, size)) = after.strip_prefix(" (").and_then(|a| a.split_once(" of ")) {
            let end = size.find(|c: char| !c.is_ascii_digit() && c != '.').unwrap_or(size.len());
            self.size = hundredths(&size[..end]).or(self.size);
        }
        self.done.replace(done) != Some(done)
    }

    /// Of the differences: bytes loaded and to load, where that has changed.
    pub fn amounts(&mut self) -> Option<(u64, u64)> {
        let (done, seed, size) = (self.done?, self.seed?, self.size?);
        let bytes = size.checked_mul(1 << 20)? / 100;
        let part = |of: u64| (u128::from(bytes) * u128::from(of) / 10000) as u64;
        let now = (part(done.min(10000).saturating_sub(seed)), part(10000u64.saturating_sub(seed)));
        (self.told.replace(now) != Some(now)).then_some(now)
    }
}

fn hundredths(number: &str) -> Option<u64> {
    let (whole, part) = number.split_once('.').unwrap_or((number, ""));
    let digits = |s: &str| s.bytes().all(|c| c.is_ascii_digit());
    if number.is_empty() || !digits(whole) || !digits(part) {
        return None;
    }
    let whole: u64 = if whole.is_empty() { 0 } else { whole.parse().ok()? };
    let part: u64 = part.bytes().chain(*b"00").take(2).fold(0, |n, c| n * 10 + u64::from(c - b'0'));
    whole.checked_mul(100)?.checked_add(part)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn how_far() {
        let mut p = Progress::default();
        assert!(p.read("\u{1b}[2K\r0% done (0.00 of 20.00 MiB)...") && p.amounts().is_none());
        assert!(!p.read("Usable data from seed files: 95.50%\n"));
        assert_eq!(p.amounts(), Some((0, 943_718)));
        assert!(p.read("97.7512% done (19.54 of 20.00 MiB)...") && !p.read("97.7512% done (19.54 of 20.00 MiB)..."));
        assert_eq!(p.amounts(), Some((471_859, 943_718)));
        assert_eq!(p.amounts(), None);
        for odd in
            ["% done", "a% done", "1.2.3% done", "99999999999999999999999% done", "from seed files: ", "5% done ( of )", "5% done (1 of 99999999999999999 MiB"]
        {
            p.read(odd);
            p.amounts();
        }
        assert_eq!(
            [hundredths("7"), hundredths("0.5"), hundredths(".25"), hundredths("08.999"), hundredths("")],
            [Some(700), Some(50), Some(25), Some(899), None]
        );
    }
}

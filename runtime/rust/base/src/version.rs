//! AHL's versions in their order: a release YEAR.MONTH.DAY, before it that day's builds in development, YEAR.MONTH.DAY-HHMM-COMMIT (components/version.sh), and before them all those of the
//! first releases' kinds (1.0.0-beta.1, 2026.12.31-0003)

use std::cmp::Ordering;

/// Is version A before B? Builds of one minute are equal: their commits have no order.
pub fn older(a: &str, b: &str) -> bool {
    let of = |v: &str| {
        let commit = v.match_indices('-').nth(1).filter(|_| in_development(v));
        form(commit.map_or(v, |(at, _)| &v[..at])).into_bytes()
    };
    let (a, b) = (of(a), of(b));
    compare(&a, &b).then_with(|| a.cmp(&b)) == Ordering::Less
}

/// As the packages' versions have it (components/version.sh): what has a - is before what has none.
fn form(v: &str) -> String {
    v.replacen('-', "~", 1).replace('-', ".")
}

/// YEAR.MONTH.DAY-HHMM-COMMIT, and -local of changes that are in no commit
fn in_development(v: &str) -> bool {
    let commit = v.split('-').nth(2).unwrap_or_default();
    commit.len() == 7 && commit.bytes().all(|c| c.is_ascii_hexdigit())
}

/// As `sort -V` has it: numbers by their value, ~ before everything, even the end.
fn compare(mut a: &[u8], mut b: &[u8]) -> Ordering {
    let digit = |s: &[u8]| s.first().is_some_and(u8::is_ascii_digit);
    let rank = |s: &[u8]| match s.first() {
        None => -1,
        Some(c) if c.is_ascii_digit() => 0,
        Some(b'~') => -2,
        Some(c) if c.is_ascii_alphabetic() => i32::from(*c),
        Some(c) => i32::from(*c) + 256,
    };
    while !a.is_empty() || !b.is_empty() {
        while (!a.is_empty() && !digit(a)) || (!b.is_empty() && !digit(b)) {
            match rank(a).cmp(&rank(b)) {
                Ordering::Equal => (a, b) = (&a[1..], &b[1..]),
                other => return other,
            }
        }
        let (x, y);
        ((x, a), (y, b)) = (number(a), number(b));
        match x.len().cmp(&y.len()).then_with(|| x.cmp(y)) {
            Ordering::Equal => {}
            other => return other,
        }
    }
    Ordering::Equal
}

/// The digits S begins with, without leading zeros, and what is behind them.
fn number(s: &[u8]) -> (&[u8], &[u8]) {
    let (digits, rest) = s.split_at(s.iter().position(|c| !c.is_ascii_digit()).unwrap_or(s.len()));
    (&digits[digits.iter().position(|c| *c != b'0').unwrap_or(digits.len())..], rest)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn versions_of_the_parts() {
        for order in [
            &["17.2026.12.01", "17.2026.12.01.2", "17.2026.12.05", "17.2027.01.05", "18.2027.01.05"][..],
            // (a part in development, tools/parts.py)
            &["17.2027.01.05-202701080943", "17.2027.01.05", "17.2027.01.05.1-202701080943", "17.2027.01.05.1-202701080943-local"],
            &["17.2027.01.05.1-202701080943-local", "17.2027.01.05.1-202701090001", "17.2027.01.05.2"],
            &["160.0.8195.60", "160.0.8195.60.2", "160.0.8195.100", "164.0.1.1"],
            &["17.1", "17.2", "17.10"],
        ] {
            for w in order.windows(2) {
                assert!(older(w[0], w[1]) && !older(w[1], w[0]) && !older(w[0], w[0]), "{w:?}");
            }
        }
    }

    #[test]
    fn versions_in_their_order() {
        let order = [
            "1.0.0-beta.1",
            "1.0.0-beta.2",
            "2026.12.30-0001",
            "2026.12.30-0002",
            "2026.12.30-0010",
            "2026.12.31-0003",
            "2027.01.01-0000-ffffff0",
            "2027.01.01-0943-a67ae30",
            "2027.01.01",
            "2027.01.01.1",
            "2027.01.01.10",
            "2027.01.02-0000-0000001",
            "2027.10.01",
        ];
        for (i, a) in order.iter().enumerate() {
            for (j, b) in order.iter().enumerate() {
                assert_eq!(older(a, b), i < j, "{a} {b}");
            }
        }
        let of = |commit| format!("2027.01.08-0943-{commit}");
        assert!(!older(&of("000000a"), &of("fffffff-local")) && !older(&of("fffffff-local"), &of("000000a")));
    }

    /// Against coreutils' sort where it is there.
    #[test]
    fn as_sort_has_it() {
        let mut seed = 7u64;
        let mut next = |n: usize| {
            seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
            (seed >> 33) as usize % n
        };
        let mut version = || {
            let mut v = format!("{}.{}", next(3), next(12));
            for _ in 0..next(4) {
                v += [".0", ".00", ".1", ".10", "-0002", "-0010", "-dev", "-beta.09", ".7a1"][next(9)];
            }
            v
        };
        for _ in 0..300 {
            let (a, b) = (version(), version());
            let (x, y) = (form(&a), form(&b));
            let script = r#"printf '%s\n' "$1" "$2" | LC_ALL=C sort -V | head -1"#;
            let Ok(o) = std::process::Command::new("sh").args(["-c", script, "sh", &x, &y]).output() else { return };
            if o.stdout.is_empty() {
                return;
            }
            let first = String::from_utf8(o.stdout).unwrap();
            assert_eq!(older(&a, &b), x != y && first.trim_end() == x, "{a} {b}");
        }
    }
}

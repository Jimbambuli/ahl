//! Where the world's GPS has its locations from: the broker's file /data/misc/ahl_location/place (ahl.HostLocation), AHL_LOCATION_CONF.

use crate::hal::Fix;

/// AHL_LOCATION_GPS_ACCURACY, m
const ACCURACY: f64 = 5.0;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Source {
    /// the desktop's satellite receiver
    Desktop,
    /// nothing: the place set by hand is the network provider's alone, so network and GPS never differ
    Nothing,
    /// the place set by hand, also as GPS
    Place(Fix),
}

impl Source {
    pub fn now() -> Source {
        // (without the file: as AHL Settings' default)
        base::env("AHL_LOCATION_CONF").and_then(|f| std::fs::read_to_string(f).ok()).map_or(Source::Desktop, |text| Source::of(&text))
    }

    fn of(text: &str) -> Source {
        let (mut by_hand, mut gps, mut latitude, mut longitude, mut altitude) = (false, false, None, None, None);
        for line in text.lines() {
            let number = |v: &str| v.trim().parse::<f64>().ok();
            match line.split_once(' ') {
                Some(("mode", "gps")) => (by_hand, gps) = (true, true),
                Some(("mode", "manual")) => (by_hand, gps) = (true, false),
                Some(("lat", v)) => latitude = number(v),
                Some(("lon", v)) => longitude = number(v),
                Some(("alt", v)) => altitude = number(v).filter(|a| a.is_finite()),
                _ => {}
            }
        }
        if !by_hand {
            return Source::Desktop;
        }
        let (true, Some(latitude), Some(longitude)) = (gps, latitude, longitude) else { return Source::Nothing };
        let fix = Fix { latitude, longitude, accuracy: ACCURACY, altitude, speed: None, bearing: None, time_ms: 0 };
        if fix.valid() {
            Source::Place(fix)
        } else {
            Source::Nothing
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn of_the_brokers_file() {
        let place = "lat 55.676\nlon 12.5683\nalt 540\nacc 1000\n";
        assert_eq!((Source::of(""), Source::of(place), Source::of("mode desktop\n")), (Source::Desktop, Source::Desktop, Source::Desktop));
        assert_eq!(Source::of(&format!("{place}mode manual\n")), Source::Nothing);
        let Source::Place(fix) = Source::of(&format!("mode gps\n{place}")) else { panic!() };
        assert_eq!((fix.latitude, fix.longitude, fix.altitude, fix.accuracy), (55.676, 12.5683, Some(540.0), 5.0));
        // no place is none, not one at 0, 0
        for lines in ["", "lat 1\n", "lat x\nlon 2\n", "lat 91\nlon 2\n", "lat nan\nlon 2\n"] {
            assert_eq!(Source::of(&format!("mode gps\n{lines}")), Source::Nothing, "{lines}");
        }
    }
}

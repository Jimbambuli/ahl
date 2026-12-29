//! The messages of the GNSS HAL's socket (aosp/vendor/ahl/hal/gnss/ahl_location.h).

use base::wire::Reader;
use base::{Failed, Result};

/// sizeof(struct ahl_location_msg)
pub const SIZE: usize = 72;

#[derive(Debug, PartialEq)]
pub enum FromHal {
    /// locations are wanted, with the shortest time between two of them in ms
    Start(u32),
    Stop,
}

impl TryFrom<&[u8]> for FromHal {
    type Error = Failed;

    fn try_from(message: &[u8]) -> Result<FromHal> {
        if message.len() != SIZE {
            return Err(Failed::new("a message of the HAL of another size"));
        }
        let mut r = Reader::new(message);
        let (kind, _, interval) = (r.u32()?, r.u32()?, r.u32()?);
        match kind {
            1 => Ok(FromHal::Start(interval)),
            2 => Ok(FromHal::Stop),
            _ => Err(Failed::new("a message of the HAL of a kind that is not known")),
        }
    }
}

/// AHL_LOCATION_STATE's
#[derive(Clone, Copy)]
pub enum State {
    Refused,
    Started,
    Failed,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Fix {
    pub latitude: f64,
    pub longitude: f64,
    /// m
    pub accuracy: f64,
    pub altitude: Option<f64>,
    /// m/s
    pub speed: Option<f64>,
    /// degrees, 0 north, clockwise
    pub bearing: Option<f64>,
    /// since the epoch
    pub time_ms: i64,
}

fn message(kind: u32, has: u32, state: u32, values: [f64; 6], time_ms: i64) -> Vec<u8> {
    let mut b = Vec::with_capacity(SIZE);
    [kind, has, state, 0].iter().for_each(|v| b.extend(v.to_le_bytes()));
    values.iter().for_each(|v| b.extend(v.to_le_bytes()));
    b.extend(time_ms.to_le_bytes());
    b
}

impl State {
    pub fn bytes(self) -> Vec<u8> {
        message(17, 0, self as u32, [0.0; 6], 0)
    }
}

impl Fix {
    pub fn bytes(&self) -> Vec<u8> {
        let has = [self.altitude, self.speed, self.bearing].iter().enumerate().map(|(i, v)| u32::from(v.is_some()) << i).sum();
        let or = Option::unwrap_or_default;
        message(16, has, 0, [self.latitude, self.longitude, self.accuracy, or(self.altitude), or(self.speed), or(self.bearing)], self.time_ms)
    }

    /// Latitude and longitude are a place on the earth, the accuracy a distance.
    pub fn valid(&self) -> bool {
        self.latitude.abs() <= 90.0 && self.longitude.abs() <= 180.0 && self.accuracy.is_finite() && self.accuracy >= 0.0
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn both_ways() {
        let read = |kind: u32, size: usize| {
            let mut m = [kind.to_le_bytes(), [0; 4], 1500u32.to_le_bytes()].concat();
            m.resize(size, 0);
            FromHal::try_from(&m[..])
        };
        assert_eq!((read(1, SIZE).unwrap(), read(2, SIZE).unwrap()), (FromHal::Start(1500), FromHal::Stop));
        assert!(read(3, SIZE).is_err() && read(1, SIZE - 1).is_err() && read(1, SIZE + 1).is_err() && FromHal::try_from(&[][..]).is_err());
        let fix = Fix { latitude: 1.0, longitude: 2.0, accuracy: 3.0, altitude: None, speed: Some(5.0), bearing: Some(6.0), time_ms: -7 };
        let b = fix.bytes();
        assert_eq!((b.len(), State::Failed.bytes().len()), (SIZE, SIZE));
        // (the offsets of the structure)
        assert_eq!(
            (&b[4..8], &b[16..24], &b[56..64], &b[64..]),
            (&6u32.to_le_bytes()[..], &1f64.to_le_bytes()[..], &6f64.to_le_bytes()[..], &(-7i64).to_le_bytes()[..])
        );
        assert_eq!(&State::Failed.bytes()[8..12], &2u32.to_le_bytes());
        assert!(
            fix.valid() && !Fix { latitude: f64::NAN, ..fix }.valid() && !Fix { longitude: 181.0, ..fix }.valid() && !Fix { accuracy: -1.0, ..fix }.valid()
        );
    }
}

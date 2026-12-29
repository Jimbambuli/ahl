//! The messages of the sensors HAL's socket (aosp/vendor/ahl/hal/sensors/ahl_sensors.h).

use base::wire::Reader;
use base::{Failed, Result};

/// sizeof(struct ahl_sensors_msg)
pub const SIZE: usize = 72;

/// The sensors, by their numbers of the protocol.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Sensor {
    Light,
    Proximity,
    Orientation,
    MagneticField,
    MagneticFieldUncalibrated,
}

impl Sensor {
    pub const ALL: [Sensor; 5] = [Sensor::Light, Sensor::Proximity, Sensor::Orientation, Sensor::MagneticField, Sensor::MagneticFieldUncalibrated];

    /// Its name in BOOT and in what the program prints.
    pub fn name(self) -> &'static str {
        match self {
            Sensor::Light => "light",
            Sensor::Proximity => "proximity",
            Sensor::Orientation => "orientation",
            Sensor::MagneticField => "magnetic_field",
            Sensor::MagneticFieldUncalibrated => "magnetic_field_uncalibrated",
        }
    }

    /// SensorFW's; the others are iio-sensor-proxy's.
    pub fn magnetic(self) -> bool {
        matches!(self, Sensor::MagneticField | Sensor::MagneticFieldUncalibrated)
    }
}

#[derive(Debug, PartialEq)]
pub enum FromHal {
    Start,
    Activate(Sensor, bool),
    /// the period wanted, in microseconds
    Rate(Sensor, i64),
}

impl TryFrom<&[u8]> for FromHal {
    type Error = Failed;

    fn try_from(message: &[u8]) -> Result<FromHal> {
        if message.len() != SIZE {
            return Err(Failed::new("a message of the HAL of another size"));
        }
        let mut r = Reader::new(message);
        let (kind, sensor, value) = (r.u32()?, r.u32()?, r.f64()?);
        let sensor = || Sensor::ALL.get(sensor as usize).copied().ok_or_else(|| Failed::new("a sensor that is not known"));
        match kind {
            16 => Ok(FromHal::Start),
            17 => Ok(FromHal::Activate(sensor()?, value != 0.0)),
            18 => Ok(FromHal::Rate(sensor()?, value as i64)),
            _ => Err(Failed::new("a message of the HAL of a kind that is not known")),
        }
    }
}

/// What a continuous sensor can do, as its source says.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Info {
    pub min_us: i32,
    pub max_us: i32,
    /// in µT
    pub range: f32,
    pub resolution: f32,
}

pub enum ToHal {
    Boot(Sensor, Info),
    Ready,
    /// none: it is gone
    Present(Sensor, Option<Info>),
    Value(Sensor, f64),
    Field {
        sensor: Sensor,
        time: i64,
        field: [f32; 6],
        accuracy: i32,
    },
    Activated(Sensor, bool),
}

impl ToHal {
    pub fn bytes(&self) -> Vec<u8> {
        let (mut time, mut field, mut accuracy, mut info) = (0, [0.0; 6], 0, Info::default());
        let (kind, sensor, value) = match *self {
            ToHal::Boot(s, i) => {
                info = i;
                (1u32, s, 0.0)
            }
            ToHal::Ready => (2, Sensor::Light, 0.0),
            ToHal::Present(s, i) => {
                info = i.unwrap_or_default();
                (3, s, f64::from(u8::from(i.is_some())))
            }
            ToHal::Value(s, v) => (4, s, v),
            ToHal::Field { sensor, time: t, field: f, accuracy: a } => {
                (time, field, accuracy) = (t, f, a);
                (4, sensor, 0.0)
            }
            ToHal::Activated(s, on) => (5, s, f64::from(u8::from(on))),
        };
        let mut b = Vec::with_capacity(SIZE);
        b.extend(kind.to_le_bytes());
        b.extend((sensor as u32).to_le_bytes());
        b.extend(value.to_le_bytes());
        b.extend(i64::to_le_bytes(time));
        field.iter().for_each(|v| b.extend(v.to_le_bytes()));
        b.extend(i32::to_le_bytes(accuracy));
        b.extend(info.min_us.to_le_bytes());
        b.extend(info.max_us.to_le_bytes());
        b.extend(info.range.to_le_bytes());
        b.extend(info.resolution.to_le_bytes());
        b.resize(SIZE, 0);
        b
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn message(kind: u32, sensor: u32, value: f64) -> Vec<u8> {
        let mut m = [&kind.to_le_bytes()[..], &sensor.to_le_bytes(), &value.to_le_bytes()].concat();
        m.resize(SIZE, 0);
        m
    }

    #[test]
    fn what_the_hal_says() {
        let read = |m: &[u8]| FromHal::try_from(m);
        assert_eq!(read(&message(16, 99, 0.0)).unwrap(), FromHal::Start);
        assert_eq!(read(&message(17, 2, 1.0)).unwrap(), FromHal::Activate(Sensor::Orientation, true));
        assert_eq!(read(&message(18, 4, 2e5)).unwrap(), FromHal::Rate(Sensor::MagneticFieldUncalibrated, 200_000));
        assert_eq!(read(&message(18, 4, f64::NAN)).unwrap(), FromHal::Rate(Sensor::MagneticFieldUncalibrated, 0));
        for m in [&message(17, 5, 1.0)[..], &message(3, 0, 1.0), &message(16, 0, 0.0)[..SIZE - 1], b""] {
            assert!(read(m).is_err());
        }
    }

    #[test]
    fn what_the_hal_gets() {
        let field = ToHal::Field { sensor: Sensor::MagneticField, time: -2, field: [1.0, 2.0, 3.0, 4.0, 5.0, 6.0], accuracy: 3 }.bytes();
        let info = ToHal::Present(Sensor::MagneticField, Some(Info { min_us: 7, max_us: 8, range: 9.0, resolution: 0.5 })).bytes();
        assert!(field.len() == SIZE && info.len() == SIZE && ToHal::Ready.bytes().len() == SIZE);
        // (the offsets of the structure)
        assert_eq!((&field[16..24], &field[44..48], &field[48..52]), (&(-2i64).to_le_bytes()[..], &6f32.to_le_bytes()[..], &3i32.to_le_bytes()[..]));
        assert_eq!((&info[8..16], &info[52..56], &info[64..68]), (&1f64.to_le_bytes()[..], &7i32.to_le_bytes()[..], &0.5f32.to_le_bytes()[..]));
    }
}

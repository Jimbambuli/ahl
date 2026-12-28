//! The messages of the fingerprint HAL's socket (aosp/vendor/ahl/hal/fingerprint/ahl_fprint.h).

use base::wire::Reader;
use base::{Failed, Result};

/// sizeof(struct ahl_fprint_msg)
pub const SIZE: usize = 20;

/// fprintd's finger names by number - 1 (fprintd's src/device.c fingers[], libfprint's FpFinger)
const FINGERS: [&str; 10] = [
    "left-thumb",
    "left-index-finger",
    "left-middle-finger",
    "left-ring-finger",
    "left-little-finger",
    "right-thumb",
    "right-index-finger",
    "right-middle-finger",
    "right-ring-finger",
    "right-little-finger",
];

/// A finger's number, 1 to 10; 0: any, or not known.
pub fn finger(name: &str) -> u32 {
    FINGERS.iter().zip(1..).find(|(f, _)| **f == name).map_or(0, |(_, n)| n)
}

#[derive(Debug, PartialEq)]
pub enum FromHal {
    List,
    /// with the HAL's number of the operation
    Verify(u32),
    Stop(u32),
}

impl TryFrom<&[u8]> for FromHal {
    type Error = Failed;

    fn try_from(message: &[u8]) -> Result<FromHal> {
        if message.len() != SIZE {
            return Err(Failed::new("a message of the HAL of another size"));
        }
        let mut r = Reader::new(message);
        let (kind, op) = (r.u32()?, r.u32()?);
        match kind {
            1 => Ok(FromHal::List),
            2 => Ok(FromHal::Verify(op)),
            3 => Ok(FromHal::Stop(op)),
            _ => Err(Failed::new("a message of the HAL of a kind that is not known")),
        }
    }
}

/// enum ahl_fprint_status
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Status {
    Ok,
    NoDevice,
    Busy,
    Denied,
    None,
    Failed,
}

/// enum ahl_fprint_result
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Verdict {
    Match = 1,
    NoMatch,
    RetryScan,
    SwipeTooShort,
    NotCentered,
    RemoveAndRetry,
    Disconnected,
    UnknownError,
    Error,
}

impl Verdict {
    /// Of fprintd's VerifyStatus.
    pub fn of(status: &str) -> Verdict {
        match status {
            "verify-match" => Verdict::Match,
            "verify-no-match" => Verdict::NoMatch,
            "verify-retry-scan" => Verdict::RetryScan,
            "verify-swipe-too-short" => Verdict::SwipeTooShort,
            "verify-finger-not-centered" => Verdict::NotCentered,
            "verify-remove-and-retry" => Verdict::RemoveAndRetry,
            "verify-disconnected" => Verdict::Disconnected,
            _ => Verdict::UnknownError,
        }
    }
}

pub enum ToHal {
    /// bit N-1 for the finger N
    Fingers(u32, Status),
    Result {
        op: u32,
        verdict: Verdict,
        status: Status,
        finger: u32,
    },
}

impl ToHal {
    pub fn bytes(&self) -> Vec<u8> {
        let fields = match *self {
            ToHal::Fingers(mask, status) => [16, 0, mask, status as u32, 0],
            ToHal::Result { op, verdict, status, finger } => [17, op, verdict as u32, status as u32, finger],
        };
        fields.iter().flat_map(|f| f.to_le_bytes()).collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn both_ways() {
        let read = |fields: &[u32]| FromHal::try_from(&fields.iter().flat_map(|f| f.to_le_bytes()).collect::<Vec<_>>()[..]);
        assert_eq!(read(&[1, 0, 0, 0, 0]).unwrap(), FromHal::List);
        assert_eq!((read(&[2, 7, 0, 0, 0]).unwrap(), read(&[3, 8, 0, 0, 0]).unwrap()), (FromHal::Verify(7), FromHal::Stop(8)));
        assert!(read(&[17, 1, 1, 0, 0]).is_err() && read(&[2, 7, 0, 0]).is_err() && read(&[2, 7, 0, 0, 0, 0]).is_err() && read(&[]).is_err());
        let b = ToHal::Result { op: 7, verdict: Verdict::Error, status: Status::Failed, finger: 10 }.bytes();
        assert_eq!(b, [17u32, 7, 9, 5, 10].iter().flat_map(|f| f.to_le_bytes()).collect::<Vec<_>>());
        assert_eq!((finger("left-thumb"), finger("right-little-finger"), finger("any"), finger("")), (1, 10, 0, 0));
        // (nothing but fprintd's own word is a match)
        assert_eq!(
            (Verdict::of("verify-match"), Verdict::of("verify-match "), Verdict::of("")),
            (Verdict::Match, Verdict::UnknownError, Verdict::UnknownError)
        );
    }
}

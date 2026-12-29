//! Reading a message of another process field by field: every field is there or the message is refused. Numbers are little endian, as on
//! every machine AHL runs on, so the structures of the HALs' headers are read by it too (their padding with skip).

use crate::{Failed, Result};

pub struct Reader<'a> {
    left: &'a [u8],
}

macro_rules! numbers {
    ($($name:ident: $type:ty)*) => {$(
        pub fn $name(&mut self) -> Result<$type> {
            let mut b = [0; size_of::<$type>()];
            b.copy_from_slice(self.bytes(size_of::<$type>())?);
            Ok(<$type>::from_le_bytes(b))
        }
    )*};
}

impl<'a> Reader<'a> {
    pub fn new(message: &'a [u8]) -> Reader<'a> {
        Reader { left: message }
    }

    pub fn bytes(&mut self, n: usize) -> Result<&'a [u8]> {
        let (b, left) = self.left.split_at_checked(n).ok_or_else(|| Failed::new("a message that is too short"))?;
        self.left = left;
        Ok(b)
    }

    pub fn skip(&mut self, n: usize) -> Result<()> {
        self.bytes(n).map(|_| ())
    }

    numbers! { u8: u8 u16: u16 i16: i16 i32: i32 u32: u32 i64: i64 u64: u64 f32: f32 f64: f64 }

    pub fn left(&self) -> usize {
        self.left.len()
    }

    /// Nothing may be left.
    pub fn end(self) -> Result<()> {
        if self.left.is_empty() {
            Ok(())
        } else {
            Err(Failed::new("a message that is too long"))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn whole_or_refused() {
        let m = [&7u32.to_le_bytes()[..], &(-1.5f64).to_le_bytes(), b"ab"].concat();
        let mut r = Reader::new(&m);
        assert_eq!((r.u32().unwrap(), r.f64().unwrap(), r.left()), (7, -1.5, 2));
        assert!(r.u32().is_err());
        assert_eq!(r.bytes(2).unwrap(), b"ab");
        assert!(r.u8().is_err() && r.end().is_ok() && Reader::new(&m).end().is_err());
    }
}

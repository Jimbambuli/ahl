//! Values of D-Bus in the body of a frame, a byte stream.
//!   to the bus, by D-Bus type: b u8; y n q i u x t i64; h i32 (index into the frame's descriptors); d f64; s o g string; v string (its type) + value;
//!     ay i32 n + bytes; a{..} and other arrays i32 n + entries/elements; (..) the members.
//!   from the bus, tagged: 'N' none, 'b' u8, 'i' i32 (y n q i), 'l' i64 (u x t), 'd' f64, 's' string, 'B' bytes, 'L' i32 n + values, 'M' i32 n + key/value,
//!     'T' i32 n + values, 'h' i32 index into the descriptors sent along.
//!   string: i32 length (-1: null) + UTF-8.

use base::bus::zvariant::{DynamicType, ObjectPath, Signature, Str, Structure, Value};
use base::bus::{signature, Message};
use base::wire::Reader;
use base::{About, Failed, Result};
use serde::ser::{SerializeMap, SerializeSeq, SerializeStruct, SerializeTuple};
use serde::{Serialize, Serializer};
use std::os::fd::{AsFd, OwnedFd};

/// Deeper than any message of D-Bus may be.
const DEEPEST: u32 = 64;

/// A value on its way to the bus. (Not zvariant's Value: that sorts a dictionary, and has 64 bytes for each byte of a picture.)
enum Typed {
    /// of a type without others in it
    Plain(Value<'static>),
    Bytes(Vec<u8>),
    Array(Vec<Typed>),
    /// in the broker's order
    Dict(Vec<(Typed, Typed)>),
    Structure(Vec<Typed>),
    Variant(Signature, Box<Typed>),
}

impl Serialize for Typed {
    fn serialize<S: Serializer>(&self, s: S) -> std::result::Result<S::Ok, S::Error> {
        match self {
            Typed::Plain(v) => match v {
                Value::Bool(v) => v.serialize(s),
                Value::U8(v) => v.serialize(s),
                Value::I16(v) => v.serialize(s),
                Value::U16(v) => v.serialize(s),
                Value::I32(v) => v.serialize(s),
                Value::U32(v) => v.serialize(s),
                Value::I64(v) => v.serialize(s),
                Value::U64(v) => v.serialize(s),
                Value::F64(v) => v.serialize(s),
                Value::Str(v) => v.serialize(s),
                Value::ObjectPath(v) => v.serialize(s),
                Value::Signature(v) => v.serialize(s),
                Value::Fd(v) => v.serialize(s),
                _ => Err(serde::ser::Error::custom("a value with others in it")),
            },
            Typed::Bytes(b) => s.serialize_bytes(b),
            Typed::Array(all) => {
                let mut a = s.serialize_seq(Some(all.len()))?;
                all.iter().try_for_each(|x| a.serialize_element(x))?;
                a.end()
            }
            Typed::Dict(all) => {
                let mut d = s.serialize_map(Some(all.len()))?;
                all.iter().try_for_each(|(k, v)| d.serialize_entry(k, v))?;
                d.end()
            }
            Typed::Structure(all) => members(all, s),
            // (as zvariant's Value has it)
            Typed::Variant(signature, v) => {
                let mut x = s.serialize_struct("Variant", 2)?;
                x.serialize_field("signature", signature)?;
                x.serialize_field("value", v)?;
                x.end()
            }
        }
    }
}

fn members<S: Serializer>(all: &[Typed], s: S) -> std::result::Result<S::Ok, S::Error> {
    let mut t = s.serialize_tuple(all.len())?;
    all.iter().try_for_each(|x| t.serialize_element(x))?;
    t.end()
}

/// The arguments of a call, an answer or a signal, with their types.
pub struct Arguments(Signature, Vec<Typed>);

impl Serialize for Arguments {
    fn serialize<S: Serializer>(&self, s: S) -> std::result::Result<S::Ok, S::Error> {
        if self.1.is_empty() {
            ().serialize(s)
        } else {
            members(&self.1, s)
        }
    }
}

impl DynamicType for Arguments {
    fn signature(&self) -> Signature {
        self.0.clone()
    }
}

pub fn string(r: &mut Reader) -> Result<Option<String>> {
    let n = r.i32()?;
    let Ok(n) = usize::try_from(n) else { return Ok(None) };
    let s = std::str::from_utf8(r.bytes(n)?).about("a text")?;
    if s.contains('\0') {
        return Err(Failed::new("a text with a zero in it"));
    }
    Ok(Some(s.into()))
}

/// The arguments of the types SIGNATURE from the stream.
pub fn arguments(r: &mut Reader, signature: &str, fds: &[OwnedFd]) -> Result<Arguments> {
    if signature.is_empty() {
        return Ok(Arguments(Signature::Unit, vec![]));
    }
    let types = one_type(&format!("({signature})"))?;
    let Signature::Structure(fields) = &types else { return Err(Failed::new("no list of types")) };
    let all = fields.iter().map(|f| typed(r, f, fds, 0)).collect::<Result<_>>()?;
    Ok(Arguments(types, all))
}

/// TEXT as the signature of a single type.
fn one_type(text: &str) -> Result<Signature> {
    let s = Signature::try_from(text).about("a signature")?;
    // (several would be read as a structure of them)
    if s == Signature::Unit || s.to_string() != text {
        return Err(Failed::new("a signature that is not of one type"));
    }
    Ok(s)
}

fn typed(r: &mut Reader, signature: &Signature, fds: &[OwnedFd], depth: u32) -> Result<Typed> {
    if depth > DEEPEST {
        return Err(Failed::new("values nested too deep"));
    }
    let text = |r: &mut Reader| Ok(string(r)?.unwrap_or_default());
    // (each element is at least a byte)
    let count = |r: &mut Reader| {
        let n = r.i32()?;
        usize::try_from(n).ok().filter(|n| *n <= r.left()).ok_or_else(|| Failed::new("more elements than there is"))
    };
    Ok(Typed::Plain(match signature {
        Signature::Bool => Value::Bool(r.u8()? != 0),
        Signature::U8 => Value::U8(r.i64()? as u8),
        Signature::I16 => Value::I16(r.i64()? as i16),
        Signature::U16 => Value::U16(r.i64()? as u16),
        Signature::I32 => Value::I32(r.i64()? as i32),
        Signature::U32 => Value::U32(r.i64()? as u32),
        Signature::I64 => Value::I64(r.i64()?),
        Signature::U64 => Value::U64(r.i64()? as u64),
        Signature::F64 => Value::F64(r.f64()?),
        Signature::Str => Value::Str(Str::from(text(r)?)),
        Signature::ObjectPath => Value::ObjectPath(ObjectPath::try_from(text(r)?).about("an object path")?),
        Signature::Signature => Value::Signature(Signature::try_from(&*text(r)?).about("a signature")?),
        Signature::Fd => {
            let fd = usize::try_from(r.i32()?).ok().and_then(|i| fds.get(i)).ok_or_else(|| Failed::new("a descriptor that is not there"))?;
            Value::Fd(fd.try_clone().about("a descriptor")?.into())
        }
        Signature::Variant => {
            let inner = one_type(&text(r)?)?;
            let value = typed(r, &inner, fds, depth + 1)?;
            return Ok(Typed::Variant(inner, Box::new(value)));
        }
        Signature::Array(element) if *element.signature() == Signature::U8 => {
            let n = count(r)?;
            return Ok(Typed::Bytes(r.bytes(n)?.to_vec()));
        }
        Signature::Array(element) => {
            let n = count(r)?;
            return Ok(Typed::Array((0..n).map(|_| typed(r, element.signature(), fds, depth + 1)).collect::<Result<_>>()?));
        }
        Signature::Dict { key, value } => {
            let n = count(r)?;
            let entry = |_| Ok((typed(r, key.signature(), fds, depth + 1)?, typed(r, value.signature(), fds, depth + 1)?));
            return Ok(Typed::Dict((0..n).map(entry).collect::<Result<_>>()?));
        }
        Signature::Structure(fields) => return Ok(Typed::Structure(fields.iter().map(|f| typed(r, f, fds, depth + 1)).collect::<Result<_>>()?)),
        Signature::Unit => return Err(Failed::new("a type that is none")),
    }))
}

/// The body of a frame for the broker, and its descriptors.
#[derive(Default)]
pub struct Out {
    pub bytes: Vec<u8>,
    pub fds: Vec<OwnedFd>,
}

impl Out {
    pub fn u8(&mut self, v: u8) -> &mut Out {
        self.bytes.push(v);
        self
    }

    pub fn i32(&mut self, v: i32) -> &mut Out {
        self.bytes.extend(v.to_le_bytes());
        self
    }

    pub fn i64(&mut self, v: i64) -> &mut Out {
        self.bytes.extend(v.to_le_bytes());
        self
    }

    pub fn string(&mut self, s: &str) -> &mut Out {
        self.count(s.len());
        self.bytes.extend(s.as_bytes());
        self
    }

    fn count(&mut self, n: usize) {
        // (no message of the bus has as many)
        self.i32(i32::try_from(n).unwrap_or(i32::MAX));
    }

    /// The arguments M came with; WITH_FDS: with the descriptors in them.
    pub fn message(&mut self, m: &Message, with_fds: bool) -> Result<()> {
        let body = m.body();
        if *body.signature() == Signature::Unit {
            self.u8(b'T').i32(0);
            return Ok(());
        }
        let all: Structure = body.deserialize().about("a message of the desktop's")?;
        let types = signature(m);
        if types.starts_with('(') && one_type(&types).is_ok() {
            // (one argument, which is a structure)
            self.u8(b'T').i32(1);
        }
        self.fields(all.fields(), with_fds)
    }

    fn fields(&mut self, fields: &[Value], with_fds: bool) -> Result<()> {
        self.u8(b'T').count(fields.len());
        fields.iter().try_for_each(|f| self.value(f, with_fds))
    }

    fn value(&mut self, v: &Value, with_fds: bool) -> Result<()> {
        match v {
            Value::Bool(b) => self.u8(b'b').u8((*b).into()),
            Value::U8(n) => self.u8(b'i').i32((*n).into()),
            Value::I16(n) => self.u8(b'i').i32((*n).into()),
            Value::U16(n) => self.u8(b'i').i32((*n).into()),
            Value::I32(n) => self.u8(b'i').i32(*n),
            Value::U32(n) => self.u8(b'l').i64((*n).into()),
            Value::I64(n) => self.u8(b'l').i64(*n),
            Value::U64(n) => self.u8(b'l').i64(*n as i64),
            Value::F64(d) => self.u8(b'd').i64(d.to_bits() as i64),
            Value::Str(s) => self.u8(b's').string(s),
            Value::ObjectPath(p) => self.u8(b's').string(p),
            Value::Signature(s) => self.u8(b's').string(&s.to_string_no_parens()),
            Value::Value(inner) => return self.value(inner, with_fds),
            Value::Fd(fd) if with_fds => {
                let index = i32::try_from(self.fds.len()).about("a descriptor")?;
                self.fds.push(fd.as_fd().try_clone_to_owned().about("a descriptor")?);
                self.u8(b'h').i32(index)
            }
            Value::Fd(_) => self.u8(b'i').i32(-1),
            Value::Array(a) if *a.element_signature() == Signature::U8 => {
                self.u8(b'B').count(a.len());
                self.bytes.extend(a.inner().iter().map(|b| if let Value::U8(b) = b { *b } else { 0 }));
                self
            }
            Value::Array(a) => {
                self.u8(b'L').count(a.len());
                return a.inner().iter().try_for_each(|x| self.value(x, with_fds));
            }
            Value::Dict(d) => {
                self.u8(b'M').count(d.iter().count());
                return d.iter().try_for_each(|(k, v)| self.value(k, with_fds).and_then(|()| self.value(v, with_fds)));
            }
            Value::Structure(s) => return self.fields(s.fields(), with_fds),
        };
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A stream of the broker's.
    #[derive(Default)]
    struct Stream(Vec<u8>);

    impl Stream {
        fn n(mut self, v: i64) -> Self {
            self.0.extend(v.to_le_bytes());
            self
        }
        fn c(mut self, v: i32) -> Self {
            self.0.extend(v.to_le_bytes());
            self
        }
        fn s(self, v: &str) -> Self {
            let mut s = self.c(v.len() as i32);
            s.0.extend(v.as_bytes());
            s
        }
        fn b(mut self, v: &[u8]) -> Self {
            self.0.extend(v);
            self
        }
    }

    fn there_and_back(signature: &str, stream: Stream, fds: &[OwnedFd]) -> Result<Out> {
        let mut r = Reader::new(&stream.0);
        let all = arguments(&mut r, signature, fds)?;
        r.end()?;
        let m = Message::signal("/a", "a.B", "C").unwrap().build(&all).about("the message")?;
        assert_eq!(super::signature(&m), signature);
        let mut out = Out::default();
        out.message(&m, true)?;
        Ok(out)
    }

    fn s() -> Stream {
        Stream::default()
    }

    #[test]
    fn every_type() {
        assert_eq!(there_and_back("", s(), &[]).unwrap().bytes, s().b(b"T").c(0).0);
        let numbers = there_and_back("ynqiuxtbd", s().n(255).n(-2).n(3).n(-4).n(5).n(-6).n(-1).b(&[1]).b(&1.5f64.to_le_bytes()), &[]).unwrap();
        let i = |s: Stream, v| s.b(b"i").c(v);
        let l = |s: Stream, v| s.b(b"l").n(v);
        let expected = l(l(l(i(i(i(i(s().b(b"T").c(9), 255), -2), 3), -4), 5), -6), -1).b(b"b").b(&[1]).b(b"d").b(&1.5f64.to_le_bytes());
        assert_eq!(numbers.bytes, expected.0);
        // (null is empty; a value in a value is itself)
        let texts = there_and_back("sogv", s().c(-1).s("/a/b").s("a{sv}").s("v").s("s").s("x"), &[]).unwrap();
        assert_eq!(texts.bytes, s().b(b"T").c(4).b(b"s").s("").b(b"s").s("/a/b").b(b"s").s("a{sv}").b(b"s").s("x").0);
        let (empty, full) = (s().c(0).c(0).c(0), s().c(2).b(&[7, 8]).c(1).s("k").s("as").c(1).s("e").c(1).n(4).c(1).s("t").c(1).b(&[9]));
        let none = there_and_back("aya{sv}a(ia{say})", empty, &[]).unwrap();
        assert_eq!(none.bytes, s().b(b"T").c(3).b(b"B").c(0).b(b"M").c(0).b(b"L").c(0).0);
        let all = there_and_back("aya{sv}a(ia{say})", full, &[]).unwrap();
        let expected = s().b(b"T").c(3).b(b"B").c(2).b(&[7, 8]).b(b"M").c(1).b(b"s").s("k").b(b"L").c(1).b(b"s").s("e");
        assert_eq!(all.bytes, expected.b(b"L").c(1).b(b"T").c(2).b(b"i").c(4).b(b"M").c(1).b(b"s").s("t").b(b"B").c(1).b(&[9]).0);
    }

    #[test]
    fn structures_as_arguments() {
        // (polkit's answer is one)
        let one = || s().b(&[1, 0]).c(1).s("k").s("v");
        let out = there_and_back("(bba{ss})", one(), &[]).unwrap();
        let members = |s: Stream| s.b(b"T").c(3).b(b"b").b(&[1]).b(b"b").b(&[0]).b(b"M").c(1).b(b"s").s("k").b(b"s").s("v");
        assert_eq!(out.bytes, members(s().b(b"T").c(1)).0);
        assert_eq!(there_and_back("bba{ss}", one(), &[]).unwrap().bytes, members(s()).0);
        let two = there_and_back("(i)(i)", s().n(1).n(2), &[]).unwrap();
        assert_eq!(two.bytes, s().b(b"T").c(2).b(b"T").c(1).b(b"i").c(1).b(b"T").c(1).b(b"i").c(2).0);
        assert_eq!(there_and_back("((i))", s().n(1), &[]).unwrap().bytes, s().b(b"T").c(1).b(b"T").c(1).b(b"T").c(1).b(b"i").c(1).0);
    }

    #[test]
    fn a_dictionary_keeps_its_order() {
        let stream = s().c(3).s("z").s("i").n(1).s("a").s("i").n(2).s("m").s("i").n(3).0;
        let all = arguments(&mut Reader::new(&stream), "a{sv}", &[]).unwrap();
        let m = Message::signal("/a", "a.B", "C").unwrap().build(&all).unwrap();
        let bytes = m.body().data().bytes().to_vec();
        let at = |k: u8| bytes.windows(6).position(|w| w == [1, 0, 0, 0, k, 0]).unwrap();
        assert!(at(b'z') < at(b'a') && at(b'a') < at(b'm'));
    }

    #[test]
    fn descriptors() {
        let fds: Vec<OwnedFd> = ["/dev/null", "/dev/zero"].iter().map(|f| std::fs::File::open(f).unwrap().into()).collect();
        let out = there_and_back("hah", s().c(1).c(2).c(0).c(1), &fds).unwrap();
        assert_eq!(out.fds.len(), 3);
        assert_eq!(out.bytes, s().b(b"T").c(2).b(b"h").c(0).b(b"L").c(2).b(b"h").c(1).b(b"h").c(2).0);
        assert!(there_and_back("h", s().c(2), &fds).is_err() && there_and_back("h", s().c(-1), &fds).is_err());
    }

    #[test]
    fn what_does_not_fit() {
        for (signature, stream) in [
            ("s", s().c(5).b(b"abc")),
            ("s", s().s("a\0b")),
            ("s", s().c(2).b(&[0xff, 0xfe])),
            ("o", s().s("a/b")),
            ("g", s().s("a")),
            ("v", s().s("ii").n(1).n(1)),
            ("v", s().s("").n(1)),
            ("v", s().s("(").n(1)),
            ("ay", s().c(3).b(&[1, 2])),
            ("as", s().c(i32::MAX).s("a")),
            ("as", s().c(-1)),
            ("i", s().b(&[1])),
            ("i", s().n(1).n(2)),
            ("z", s()),
            ("a", s().c(0)),
            ("i)(i", s().n(1).n(1)),
        ] {
            assert!(there_and_back(signature, stream, &[]).is_err(), "{signature}");
        }
        // (nested deeper than it may be)
        let deep = (0..100).fold(s(), |t, _| t.s("v")).s("y").n(1);
        assert!(there_and_back("v", deep, &[]).is_err());
    }
}

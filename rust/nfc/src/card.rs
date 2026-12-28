//! A card on a contactless reader as a tag of Android's: what it is, and the answers to the frames the HAL has for it. A card of ISO 14443-4
//! takes APDUs as they are; the commands of storage cards become those of PC/SC part 3 to the reader (READ BINARY, UPDATE BINARY, LOAD KEYS,
//! GENERAL AUTHENTICATE), any other a transparent exchange where the reader has one.

use crate::protocol::{Kind, Reply, Tag, MAX_DATA};
use std::ops::RangeInclusive;

/// The way to a card and its reader.
pub trait Link {
    /// The answer to COMMAND, with its status word; the class FF is the reader's. None: the card is gone or did not answer.
    fn apdu(&mut self, command: &[u8]) -> Option<Vec<u8>>;
    /// WHAT, with no other program's command in between; None also if that cannot be had.
    fn alone<T>(&mut self, what: impl FnOnce(&mut Self) -> Option<T>) -> Option<T>
    where
        Self: Sized;
}

/// How a reader's command went.
enum Said {
    Done(Vec<u8>),
    Refused,
}

/// None: no answer at all.
fn ask(link: &mut impl Link, command: &[u8]) -> Option<Said> {
    let mut answer = link.apdu(command)?;
    let data = answer.len().checked_sub(2)?;
    Some(if answer[data..] == [0x90, 0x00] {
        answer.truncate(data);
        Said::Done(answer)
    } else {
        Said::Refused
    })
}

fn done(said: Said) -> Option<Vec<u8>> {
    match said {
        Said::Done(data) => Some(data),
        Said::Refused => None,
    }
}

/// The historical bytes of an ATR that a reader made of a contactless card's answers (PC/SC part 3, 3.1.3.2.3: 3B 8n 80 01, n bytes, a checksum).
pub fn contactless(atr: &[u8]) -> Option<&[u8]> {
    let (head, rest) = atr.split_first_chunk::<4>()?;
    let (_, historical) = rest.split_last()?;
    let n = head[1] & 0x0F;
    let whole = *head == [0x3B, 0x80 | n, 0x80, 0x01] && historical.len() == n.into() && atr[1..].iter().fold(0, |x, b| x ^ b) == 0;
    whole.then_some(historical)
}

/// Parts of the names of contactless readers and slots (the CCID driver's: the maker, the product, its interface), in small letters.
const NAMES: &[&str] = &[
    "contactless",
    "picc",
    "nfc",
    "rfid",
    " cl ",
    "-cl",
    "acr122",
    "acr125",
    "acr128",
    "acr1311",
    "omnikey 5x21",
    "5021",
    "5022",
    "5023",
    "5025",
    "5321",
    "5421",
    "5422",
    "5427",
    "scl01",
    "scl3711",
    "sdi01",
    "3700 f",
    "3701 f",
    "4701 f",
    "4711 f",
    "prox",
    "pasori",
    "rc-s",
    "springcard",
];

/// PC/SC tells no reader's kind: one is contactless by the card on it, or without a card by its name.
pub fn contactless_reader(name: &str, atr: Option<&[u8]>) -> bool {
    let name = name.to_ascii_lowercase();
    atr.map_or_else(|| NAMES.iter().any(|n| name.contains(n)), |a| contactless(a).is_some())
}

/// The reader's way for a tag's own commands, as far as it is known.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Through {
    Untried,
    /// PC/SC part 3's transparent exchange
    Transparent,
    /// a PN532's InCommunicateThru (ACS ACR122U)
    Pn532,
    None,
}

pub struct Card<L> {
    link: L,
    tag: Tag,
    through: Through,
}

/// Why there is no answer of the tag's to pass on.
#[derive(PartialEq, Eq, Debug)]
enum No {
    Answer,
    /// the reader answered: the tag did not do it
    Success,
}

impl<L: Link> Card<L> {
    /// The card with this ATR on the reader of this name; none: no kind of tag for Android.
    pub fn identify(mut link: L, reader: &str, atr: &[u8]) -> Option<Card<L>> {
        let tag = identify(&mut link, contactless(atr)?)?;
        let through = if reader.to_ascii_lowercase().contains("acr122") { Through::Pn532 } else { Through::Untried };
        Some(Card { link, tag, through })
    }

    pub fn tag(&self) -> &Tag {
        &self.tag
    }

    /// The answer to a FRAME as NCI's data packets have it.
    pub fn exchange(&mut self, frame: &[u8]) -> Reply {
        match self.tag.kind {
            Kind::IsoDepA | Kind::IsoDepB => self.iso_dep(frame),
            Kind::Type2 => self.type2(frame),
            Kind::MifareClassic => self.mifare(frame),
            Kind::Type5 => self.type5(frame),
        }
    }

    fn iso_dep(&mut self, frame: &[u8]) -> Reply {
        match frame.first() {
            None => Reply::Timeout,
            // the class FF is the reader's (its keys, its lights): no card has it, so none of an app's commands reaches the reader
            Some(0xFF) => Reply::Data(vec![0x6E, 0x00]),
            Some(_) => self.link.apdu(frame).filter(|a| a.len() >= 2).map_or(Reply::Timeout, Reply::Data),
        }
    }

    fn type2(&mut self, frame: &[u8]) -> Reply {
        let r = match *frame {
            [0x50, _] => return Reply::Silent, // halt
            [0x30, page] => read_type2(&mut self.link, page).map(|d| Reply::Data(d.to_vec())),
            [0xA2, page, ref data @ ..] if data.len() == 4 => write(&mut self.link, page, data).map(|()| Reply::Ack(0x0A)),
            _ => {
                return match self.through(frame) {
                    Some(a) if a.len() == 1 => Reply::Ack(a[0]),
                    Some(a) => Reply::Data(a),
                    None => Reply::Timeout,
                }
            }
        };
        r.unwrap_or_else(|no| if no == No::Success { Reply::Ack(0x00) } else { Reply::Timeout })
    }

    /// As rw_mfc.cc and android.nfc.tech.MifareClassic have it: one byte, 0 is yes, another no.
    fn mifare(&mut self, frame: &[u8]) -> Reply {
        let r = match *frame {
            [0x50, _] => return Reply::Silent,
            // which key, the block, 4 bytes of the UID, the key
            [which @ (0x60 | 0x61), block, _, _, _, _, ref key @ ..] if key.len() == 6 => self.authenticate(which, block, key),
            [0x30, block] => match read::<16>(&mut self.link, block) {
                Ok(data) => return Reply::Data(data.to_vec()),
                Err(no) => Err(no),
            },
            [0xA0, block, ref data @ ..] if data.len() == 16 => write(&mut self.link, block, data),
            _ => Err(No::Success),
        };
        match r {
            Ok(()) => Reply::Data(vec![0x00]),
            Err(No::Success) => Reply::Data(vec![0x03]),
            Err(No::Answer) => Reply::Timeout,
        }
    }

    fn authenticate(&mut self, which: u8, block: u8, key: &[u8]) -> Result<(), No> {
        // (the reader's place for a key is every program's)
        let r = self.link.alone(|l| {
            let mut load = [&[0xFF, 0x82, 0x00, 0x00, 0x06], key].concat();
            if let Said::Refused = ask(l, &load)? {
                load[2] = 0x20; // a reader without a place for keys that it forgets
                if let Said::Refused = ask(l, &load)? {
                    return Some(Said::Refused);
                }
            }
            ask(l, &[0xFF, 0x86, 0x00, 0x00, 0x05, 0x01, 0x00, block, which, 0x00])
        });
        r.ok_or(No::Answer).and_then(|s| done(s).map(|_| ()).ok_or(No::Success))
    }

    fn type5(&mut self, frame: &[u8]) -> Reply {
        let [flags, command, rest @ ..] = frame else { return Reply::Timeout };
        if flags & 0x04 != 0 {
            // inventory
            return if *command == 0x01 { Reply::Data([&[0x00, 0x00], &self.tag.uid[..]].concat()) } else { Reply::Timeout };
        }
        let rest = match flags & 0x20 != 0 {
            true => match rest.strip_prefix(&self.tag.uid[..]) {
                Some(r) => r,
                None => return Reply::Timeout, // to another tag
            },
            false => rest,
        };
        let security = flags & 0x40 != 0;
        let r = match (*command, rest) {
            (0x20, [block]) => self.blocks(*block, 1, security),
            (0x23, [first, more]) => self.blocks(*first, u16::from(*more) + 1, security),
            (0x21, [block, data @ ..]) if data.len() == 4 => write(&mut self.link, *block, data).map(|()| vec![0x00]),
            _ => self.through(frame).filter(|a| !a.is_empty()).ok_or(No::Answer),
        };
        match r {
            Ok(data) => Reply::Data(data),
            Err(No::Success) => Reply::Data(vec![0x01, 0x0F]), // an error without more
            Err(No::Answer) => Reply::Timeout,
        }
    }

    /// A type 5 tag's answer with COUNT blocks from FIRST on; before each its security status if it is asked for: not locked, as far as the reader tells.
    fn blocks(&mut self, first: u8, count: u16, security: bool) -> Result<Vec<u8>, No> {
        let each = if security { 5 } else { 4 };
        if 1 + usize::from(count) * each > MAX_DATA {
            return Err(No::Success);
        }
        let mut answer = vec![0x00];
        for block in u16::from(first)..u16::from(first) + count {
            let data = read::<4>(&mut self.link, block.try_into().map_err(|_| No::Success)?)?;
            answer.extend(security.then_some(0x00));
            answer.extend(data);
        }
        Ok(answer)
    }

    /// The tag's own answer to a FRAME that is no command of PC/SC's.
    fn through(&mut self, frame: &[u8]) -> Option<Vec<u8>> {
        let n = u8::try_from(frame.len()).ok().filter(|n| *n <= 200)?;
        match self.through {
            Through::None => None,
            Through::Pn532 => {
                let answer = done(ask(&mut self.link, &[&[0xFF, 0x00, 0x00, 0x00, n + 2, 0xD4, 0x42], frame].concat())?)?;
                match answer[..] {
                    [0xD5, 0x43, status, ref data @ ..] if status & 0x3F == 0 => Some(data.to_vec()),
                    _ => None,
                }
            }
            Through::Untried | Through::Transparent => {
                let mut way = self.through;
                let answer = self.link.alone(|l| {
                    let opened = ask(l, &[0xFF, 0xC2, 0x00, 0x00, 0x02, 0x81, 0x00, 0x00])?;
                    if let (Through::Untried, Said::Refused) = (way, &opened) {
                        way = Through::None;
                    }
                    done(opened)?;
                    way = Through::Transparent;
                    // (95: transceive)
                    let sent = (n < 0x80).then(|| ask(l, &[&[0xFF, 0xC2, 0x00, 0x01, n + 2, 0x95, n], frame, &[0x00]].concat())).flatten();
                    ask(l, &[0xFF, 0xC2, 0x00, 0x00, 0x02, 0x82, 0x00, 0x00]);
                    sent
                });
                self.through = way;
                received(&done(answer?)?).map(<[u8]>::to_vec)
            }
        }
    }
}

/// The tag's answer (97) of a transparent exchange's data objects.
fn received(mut objects: &[u8]) -> Option<&[u8]> {
    while let [tag, length, rest @ ..] = objects {
        let (length, rest) = match (length, rest) {
            (0x81, [l, rest @ ..]) => (*l, rest),
            (0x80.., _) => return None,
            (l, _) => (*l, rest),
        };
        let (value, next) = rest.split_at_checked(length.into())?;
        if *tag == 0x97 {
            return Some(value);
        }
        objects = next;
    }
    None
}

fn read<const N: usize>(link: &mut impl Link, block: u8) -> Result<[u8; N], No> {
    let data = done(ask(link, &[0xFF, 0xB0, 0x00, block, N as u8]).ok_or(No::Answer)?).ok_or(No::Success)?;
    data.first_chunk().copied().ok_or(No::Success)
}

fn write(link: &mut impl Link, block: u8, data: &[u8]) -> Result<(), No> {
    let command = [&[0xFF, 0xD6, 0x00, block, data.len() as u8], data].concat();
    done(ask(link, &command).ok_or(No::Answer)?).map(|_| ()).ok_or(No::Success)
}

/// A type 2 tag's READ: 16 bytes, after the last page from the first again. A reader that reads no 16 bytes there reads each page.
fn read_type2(link: &mut impl Link, page: u8) -> Result<[u8; 16], No> {
    match read::<16>(link, page) {
        Err(No::Success) => {}
        r => return r,
    }
    let mut all = [0; 16];
    let mut next = Some(page);
    for (i, to) in all.chunks_exact_mut(4).enumerate() {
        let p = next.unwrap_or(0);
        let (data, at) = match read::<4>(link, p) {
            Err(No::Success) if i > 0 && p != 0 => (read::<4>(link, 0)?, 0),
            r => (r?, p),
        };
        to.copy_from_slice(&data);
        next = at.checked_add(1);
    }
    Ok(all)
}

/// ISO 14443 A and ISO 15693 among the standards of storage cards.
const ISO_14443_A: RangeInclusive<u8> = 0x01..=0x03;
const ISO_15693: RangeInclusive<u8> = 0x09..=0x0C;

fn identify(link: &mut impl Link, historical: &[u8]) -> Option<Tag> {
    let mut uid = done(ask(link, &[0xFF, 0xCA, 0x00, 0x00, 0x00])?).filter(|u| (1..=10).contains(&u.len()));
    if uid.is_none() {
        eprintln!("ahl_nfc: the reader does not tell the card's UID");
    }
    let uid = uid.take()?;
    let double = if uid.len() == 7 { 0x40 } else { 0x00 };
    let tag = Tag { kind: Kind::IsoDepA, sens_res: [0x04 | double, 0x00], sel_res: 0, sensb: [0; 11], attrib: 0, historical: vec![], uid };
    match *historical {
        // a storage card: PC/SC's RID, the standard, the card's name
        [0x80, 0x4F, 0x0C, 0xA0, 0x00, 0x00, 0x03, 0x06, standard, high, low, _, _, _, _] => storage(link, tag, standard, [high, low]),
        // type B: the application data, the protocol information and the MBLI; of a type A card the reader tells the ATS
        [ref sensb @ .., attrib] if historical.len() == 8 && tag.uid.len() == 4 && ask(link, &[0xFF, 0xCA, 0x01, 0x00, 0x00]).and_then(done).is_none() => {
            let mut all = [0; 11];
            all[..4].copy_from_slice(&tag.uid);
            all[4..].copy_from_slice(sensb);
            Some(Tag { kind: Kind::IsoDepB, sensb: all, attrib, ..tag })
        }
        _ => {
            let desfire = tag.uid.len() == 7 && *historical == [0x80];
            let sens_res = [tag.sens_res[0], if desfire { 0x03 } else { 0x00 }];
            Some(Tag { sens_res, sel_res: 0x20, historical: historical.to_vec(), ..tag })
        }
    }
}

fn storage(link: &mut impl Link, mut tag: Tag, standard: u8, name: [u8; 2]) -> Option<Tag> {
    if ISO_15693.contains(&standard) {
        tag.kind = Kind::Type5;
        // its first byte is E0; a reader gives it first or last
        if tag.uid.first() == Some(&0xE0) && tag.uid.last() != Some(&0xE0) {
            tag.uid.reverse();
        }
        return (tag.uid.len() == 8).then_some(tag);
    }
    if !ISO_14443_A.contains(&standard) {
        return None; // FeliCa, contact memory cards
    }
    tag.sel_res = match name {
        [0x00, 0x01] => 0x08, // MIFARE Classic 1K, 4K, Mini
        [0x00, 0x02] => 0x18,
        [0x00, 0x26] => 0x09,
        [0xFF, sak] => sak, // a type without a name of PC/SC's (ACS)
        _ => 0,
    };
    if tag.sel_res & 0x08 != 0 {
        tag.kind = Kind::MifareClassic;
        tag.sens_res[0] = tag.sens_res[0] & 0x40 | if tag.sel_res & 0x10 != 0 { 0x02 } else { 0x04 };
        return Some(tag);
    }
    tag.kind = Kind::Type2;
    read_type2(link, 0).ok().map(|_| tag)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A reader with a card by its memory: 4 bytes per block (16: MIFARE Classic); it does what is asked for in ANSWERS first.
    #[derive(Default)]
    struct Fake {
        uid: Vec<u8>,
        size: usize,
        memory: Vec<u8>,
        answers: Vec<(Vec<u8>, Option<Vec<u8>>)>,
        asked: Vec<Vec<u8>>,
        gone: bool,
        alone: bool,
    }
    const OK: [u8; 2] = [0x90, 0x00];
    const NO: [u8; 2] = [0x63, 0x00];

    impl Link for Fake {
        fn apdu(&mut self, c: &[u8]) -> Option<Vec<u8>> {
            self.asked.push(c.to_vec());
            if self.gone {
                return None;
            }
            if let Some((_, a)) = self.answers.iter().find(|(q, _)| c.starts_with(q)) {
                return a.clone();
            }
            match *c {
                [0xFF, 0xCA, 0x00, ..] => Some([&self.uid[..], &OK].concat()),
                [0xFF, 0xB0, _, block, n] => {
                    let at = usize::from(block) * self.size;
                    Some(self.memory.get(at..at + usize::from(n)).map_or(NO.to_vec(), |d| [d, &OK].concat()))
                }
                [0xFF, 0xD6, _, block, _, ref data @ ..] => {
                    let at = usize::from(block) * self.size;
                    let to = self.memory.get_mut(at..at + data.len());
                    Some(to.map_or(NO, |to| (to.copy_from_slice(data), OK).1).to_vec())
                }
                _ => Some(NO.to_vec()),
            }
        }
        fn alone<T>(&mut self, what: impl FnOnce(&mut Self) -> Option<T>) -> Option<T> {
            assert!(!std::mem::replace(&mut self.alone, true));
            let r = what(self);
            self.alone = false;
            r
        }
    }

    fn atr(historical: &[u8]) -> Vec<u8> {
        let mut a = [&[0x3B, 0x80 | historical.len() as u8, 0x80, 0x01], historical].concat();
        a.push(a[1..].iter().fold(0, |x, b| x ^ b));
        a
    }
    fn storage_atr(standard: u8, name: u16) -> Vec<u8> {
        atr(&[&[0x80, 0x4F, 0x0C, 0xA0, 0x00, 0x00, 0x03, 0x06, standard][..], &name.to_be_bytes(), &[0; 4]].concat())
    }
    fn ntag() -> Fake {
        Fake { uid: vec![4, 1, 2, 3, 4, 5, 6], size: 4, memory: (0..45 * 4).collect(), ..Fake::default() }
    }
    fn card(link: Fake, atr: &[u8]) -> Card<Fake> {
        Card::identify(link, "a reader", atr).unwrap()
    }

    #[test]
    fn atrs() {
        let good = atr(&[1, 2, 3]);
        assert_eq!(contactless(&good), Some(&[1, 2, 3][..]));
        assert_eq!(contactless(&atr(&[])), Some(&[][..]));
        for n in 0..good.len() {
            assert_eq!(contactless(&good[..n]), None);
        }
        for i in 0..good.len() {
            let mut bad = good.clone();
            bad[i] ^= 0x10;
            assert_eq!(contactless(&bad), None, "byte {i}");
        }
        assert_eq!(contactless(&[0x3B, 0x9F, 0x95, 0x81, 0x1F, 0xC3]), None);
        assert!(contactless_reader("ACS ACR122U PICC Interface 00 00", None));
        assert!(!contactless_reader("ACME Smart Card Terminal", None));
        assert!(!contactless_reader("Yubico YubiKey OTP+FIDO+CCID NFC", Some(&[0x3B, 0xFD, 0x13])));
        // a card that is none
    }

    #[test]
    fn data_objects() {
        assert_eq!(received(&[0xC0, 3, 0, 0x90, 0, 0x97, 2, 7, 8]), Some(&[7, 8][..]));
        assert_eq!(received(&[0x97, 0x81, 2, 7, 8]), Some(&[7, 8][..]));
        for bad in [&[][..], &[0x97], &[0x97, 3, 1, 2], &[0x97, 0x81], &[0x97, 0x81, 9, 1], &[0x97, 0x82, 0, 1, 5], &[0xC0, 0xFF], &[0xC0, 0]] {
            assert_eq!(received(bad), None, "{bad:?}");
        }
    }

    #[test]
    fn kinds() {
        let kind = |link: Fake, atr: &[u8]| Card::identify(link, "", atr).map(|c| c.tag.kind);
        assert_eq!(kind(ntag(), &storage_atr(3, 3)), Some(Kind::Type2));
        assert_eq!(kind(ntag(), &storage_atr(0x11, 3)), None);
        assert_eq!(kind(Fake { memory: vec![], ..ntag() }, &storage_atr(3, 3)), None);
        assert_eq!(kind(Fake { uid: vec![], ..ntag() }, &storage_atr(3, 3)), None);
        assert_eq!(kind(Fake { uid: vec![0; 11], ..ntag() }, &storage_atr(3, 3)), None);
        assert_eq!(kind(Fake { uid: vec![1; 7], ..Fake::default() }, &storage_atr(0x0B, 0x14)), None); // no UID of ISO 15693's
        let classic = card(Fake { uid: vec![1; 4], ..Fake::default() }, &storage_atr(3, 2));
        assert_eq!((classic.tag.kind, classic.tag.sel_res, classic.tag.sens_res), (Kind::MifareClassic, 0x18, [0x02, 0]));
        let v = card(Fake { uid: vec![0xE0, 4, 1, 2, 3, 4, 5, 6], ..Fake::default() }, &storage_atr(0x0B, 0x14));
        assert_eq!(v.tag.uid, [6, 5, 4, 3, 2, 1, 4, 0xE0]);
        let b = card(Fake { uid: vec![9; 4], ..Fake::default() }, &atr(&[1, 2, 3, 4, 5, 6, 7, 8]));
        assert_eq!((b.tag.kind, b.tag.sensb, b.tag.attrib), (Kind::IsoDepB, [9, 9, 9, 9, 1, 2, 3, 4, 5, 6, 7], 8));
        let a = card(Fake { uid: vec![9; 7], ..Fake::default() }, &atr(&[0x80]));
        assert_eq!((a.tag.kind, a.tag.sens_res, a.tag.sel_res, &a.tag.historical[..]), (Kind::IsoDepA, [0x44, 0x03], 0x20, &[0x80][..]));
    }

    #[test]
    fn type2() {
        let mut c = card(ntag(), &storage_atr(3, 3));
        assert_eq!(c.exchange(&[0x30, 4]), Reply::Data((16..32).collect()));
        let round: Vec<u8> = (172..180).chain(0..8).collect(); // the last two pages, then the first
        assert_eq!(c.exchange(&[0x30, 43]), Reply::Data(round));
        assert_eq!(c.exchange(&[0x30, 45]), Reply::Ack(0));
        assert_eq!(c.exchange(&[0xA2, 5, 1, 2, 3, 4]), Reply::Ack(0x0A));
        assert_eq!(c.link.memory[20..24], [1, 2, 3, 4]);
        assert_eq!(c.exchange(&[0xA2, 200, 1, 2, 3, 4]), Reply::Ack(0));
        assert_eq!(c.exchange(&[0x50, 0]), Reply::Silent);
        // no transparent exchange: asked for once
        assert_eq!(c.exchange(&[0x60]), Reply::Timeout);
        let n = c.link.asked.len();
        assert_eq!((c.exchange(&[0x60]), c.exchange(&[]), c.link.asked.len()), (Reply::Timeout, Reply::Timeout, n));
        c.link.gone = true;
        assert_eq!((c.exchange(&[0x30, 4]), c.exchange(&[0xA2, 5, 1, 2, 3, 4])), (Reply::Timeout, Reply::Timeout));
    }

    #[test]
    fn through_the_reader() {
        let ok = |d: &[u8]| Some([d, &OK].concat());
        let answers = vec![
            (vec![0xFF, 0xC2, 0, 1, 3, 0x95, 1, 0x60], ok(&[0xC0, 3, 0, 0x90, 0, 0x97, 2, 7, 8])),
            (vec![0xFF, 0xC2, 0, 1, 3, 0x95, 1, 0x61], ok(&[0x97, 1, 0x0A])),
            (vec![0xFF, 0xC2, 0, 1], ok(&[0xC0, 3, 0, 0x64, 1])),
            (vec![0xFF, 0xC2], ok(&[])),
        ];
        let mut c = card(Fake { answers, ..ntag() }, &storage_atr(3, 3));
        assert_eq!(c.exchange(&[0x60]), Reply::Data(vec![7, 8]));
        assert_eq!(c.exchange(&[0x61]), Reply::Ack(0x0A));
        assert_eq!(c.exchange(&[0x62]), Reply::Timeout);
        assert_eq!(c.link.asked.last().unwrap()[5], 0x82); // closed again
                                                           // no answer is no refusal: tried again
        let mut c = card(ntag(), &storage_atr(3, 3));
        c.link.gone = true;
        assert_eq!((c.exchange(&[0x60]), c.through), (Reply::Timeout, Through::Untried));
        let answers = vec![(vec![0xFF, 0, 0, 0, 3, 0xD4, 0x42, 0x60], ok(&[0xD5, 0x43, 0, 5])), (vec![0xFF, 0, 0, 0], ok(&[0xD5, 0x43, 1]))];
        let mut c = Card::identify(Fake { answers, ..ntag() }, "ACS ACR122U", &storage_atr(3, 3)).unwrap();
        assert_eq!((c.exchange(&[0x60]), c.exchange(&[0x61])), (Reply::Ack(5), Reply::Timeout));
    }

    #[test]
    fn mifare() {
        let answers = vec![(vec![0xFF, 0x82, 0x00], Some(NO.to_vec())), (vec![0xFF, 0x82, 0x20], Some(OK.to_vec())), (vec![0xFF, 0x86], Some(OK.to_vec()))];
        let mut c = card(Fake { uid: vec![1; 4], size: 16, memory: vec![3; 1024], answers, ..Fake::default() }, &storage_atr(3, 1));
        assert_eq!(c.exchange(&[0x60, 4, 1, 1, 1, 1, 9, 9, 9, 9, 9, 9]), Reply::Data(vec![0]));
        assert_eq!(c.link.asked.last().unwrap()[7..9], [4, 0x60]);
        assert_eq!(c.exchange(&[0x30, 4]), Reply::Data(vec![3; 16]));
        assert_eq!(c.exchange(&[0x30, 200]), Reply::Data(vec![3]));
        assert_eq!(c.exchange(&[[0xA0, 4].as_slice(), &[5; 16]].concat()), Reply::Data(vec![0]));
        assert_eq!(c.exchange(&[0x60, 4, 1]), Reply::Data(vec![3]));
        c.link.gone = true;
        assert_eq!(c.exchange(&[0x30, 4]), Reply::Timeout);
    }

    #[test]
    fn type5() {
        let uid = vec![6, 5, 4, 3, 2, 1, 4, 0xE0];
        let mut c = card(Fake { uid: uid.clone(), size: 4, memory: (0..28 * 4).collect(), ..Fake::default() }, &storage_atr(0x0B, 0x14));
        assert_eq!(c.exchange(&[0x26, 1, 0]), Reply::Data([&[0, 0], &uid[..]].concat()));
        assert_eq!(c.exchange(&[0x02, 0x20, 2]), Reply::Data(vec![0, 8, 9, 10, 11]));
        assert_eq!(c.exchange(&[&[0x62, 0x20], &uid[..], &[2]].concat()), Reply::Data(vec![0, 0, 8, 9, 10, 11]));
        assert_eq!(c.exchange(&[&[0x22, 0x20], &[0; 8][..], &[2]].concat()), Reply::Timeout);
        assert_eq!(c.exchange(&[0x22, 0x20, 6, 5]), Reply::Timeout);
        assert_eq!(c.exchange(&[0x02, 0x23, 0, 1]), Reply::Data((0..=0).chain(0..8).collect()));
        assert_eq!(c.exchange(&[0x02, 0x23, 0, 255]), Reply::Data(vec![1, 0x0F]));
        assert_eq!(c.exchange(&[0x02, 0x23, 255, 1]), Reply::Data(vec![1, 0x0F]));
        assert_eq!(c.exchange(&[0x02, 0x21, 1, 9, 9, 9, 9]), Reply::Data(vec![0]));
        assert_eq!((c.exchange(&[]), c.exchange(&[0x02])), (Reply::Timeout, Reply::Timeout));
    }

    #[test]
    fn iso_dep() {
        let answers = vec![(vec![0x00, 0xA4], Some(OK.to_vec())), (vec![0x80], Some(vec![0x90]))];
        let mut c = card(Fake { uid: vec![9; 7], answers, ..Fake::default() }, &atr(&[0x80]));
        assert_eq!(c.exchange(&[0x00, 0xA4, 4, 0]), Reply::Data(OK.to_vec()));
        assert_eq!(c.exchange(&[0x80, 1]), Reply::Timeout); // no status word
        let n = c.link.asked.len();
        assert_eq!((c.exchange(&[0xFF, 0x82, 0, 0]), c.exchange(&[]), c.link.asked.len()), (Reply::Data(vec![0x6E, 0]), Reply::Timeout, n));
    }
}

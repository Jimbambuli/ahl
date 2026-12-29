//! What a camera has: the modes in the formats its node offers, and the format a stream agreed on. Read from PipeWire's values, which are what the
//! camera's program says.

use crate::picture::{Format, Raw};
use crate::protocol::Rate;
use pw::pod::{self, Object, Pod};

/// The most of one camera.
const MOST: usize = 2048;

#[derive(Clone, Copy, PartialEq, Debug)]
pub struct Mode {
    /// none: Motion-JPEG
    pub format: Option<Format>,
    pub size: (u32, u32),
    pub rate: Rate,
    /// the camera names frame rates
    pub named: bool,
}

/// What a property offers: a plain value, the alternatives of an enumeration, the default of a range.
fn offered(p: Pod) -> Vec<Pod> {
    const ENUM: u32 = 3;
    match p {
        Pod::Choice(ENUM, v) if v.iter().nth(1).is_some() => v.iter().skip(1).collect(),
        Pod::Choice(_, v) => v.iter().take(1).collect(),
        plain => vec![plain],
    }
}

/// A property's one value: PipeWire writes what is settled as a choice of nothing too.
fn settled(o: Object<'_>, key: u32) -> Option<Pod<'_>> {
    const NONE: u32 = 0;
    match o.get(key)? {
        Pod::Choice(NONE, v) => v.iter().next(),
        plain => Some(plain),
    }
}

fn video(b: &[u8]) -> Option<(Object<'_>, u32)> {
    let Some(Pod::Object(o)) = pod::read(b) else { return None };
    match (settled(o, pod::MEDIA_TYPE), settled(o, pod::MEDIA_SUBTYPE)) {
        (Some(Pod::Id(pod::TYPE_VIDEO)), Some(Pod::Id(subtype))) => Some((o, subtype)),
        _ => None,
    }
}

/// The modes of a format a node offers (EnumFormat), added to MODES.
pub fn add(b: &[u8], modes: &mut Vec<Mode>) {
    let Some((o, subtype)) = video(b) else { return };
    let all = |key| o.get(key).map(offered).unwrap_or_default();
    let formats: Vec<Option<Format>> = match subtype {
        pod::SUBTYPE_MJPG => vec![None],
        pod::SUBTYPE_RAW => all(pod::VIDEO_FORMAT).iter().filter_map(|p| if let Pod::Id(f) = p { Format::of(*f).map(Some) } else { None }).collect(),
        _ => return,
    };
    let named = o.get(pod::VIDEO_FRAMERATE).is_some();
    let rate = |p: &Pod| if let Pod::Fraction(num, den) = p { Rate::of(*num, *den) } else { None };
    // (a camera that names none: 30 are assumed, and not asked for)
    let rates: Vec<Rate> = if named { all(pod::VIDEO_FRAMERATE).iter().filter_map(rate).collect() } else { vec![Rate { num: 30, den: 1 }] };
    let sizes = all(pod::VIDEO_SIZE);
    let sizes: Vec<(u32, u32)> = sizes.iter().filter_map(|p| if let Pod::Rectangle(w @ 1.., h @ 1..) = p { Some((*w, *h)) } else { None }).collect();
    for format in formats {
        for size in &sizes {
            modes.extend(rates.iter().take(MOST.saturating_sub(modes.len())).map(|rate| Mode { format, size: *size, rate: *rate, named }));
        }
    }
}

/// The one to stream: Motion-JPEG, whose frames are taken as they are, before the raw ones.
pub fn choose(modes: &[Mode], size: (u32, u32), rate: Rate) -> Option<Mode> {
    let rank = |m: &&Mode| m.format.map(|f| Format::ALL.iter().position(|g| *g == f));
    modes.iter().filter(|m| m.size == size && m.rate == rate).min_by_key(rank).copied()
}

/// The raw format a stream agreed on (Format).
pub fn agreed(b: &[u8]) -> Option<Raw> {
    const FULL: Pod = Pod::Id(1); // SPA_VIDEO_COLOR_RANGE_0_255
    let (o, subtype) = video(b)?;
    match (subtype, settled(o, pod::VIDEO_FORMAT), settled(o, pod::VIDEO_SIZE)) {
        (pod::SUBTYPE_RAW, Some(Pod::Id(format)), Some(Pod::Rectangle(w, h))) => {
            Some(Raw { format: Format::of(format)?, width: w.try_into().ok()?, height: h.try_into().ok()?, full: settled(o, pod::VIDEO_RANGE) == Some(FULL) })
        }
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const THIRTY: Rate = Rate { num: 30, den: 1 };

    /// The pod of a video format of these properties, plain or choices as they are.
    fn pod(subtype: u32, props: &[(u32, u32, &[u32])]) -> Vec<u8> {
        let words = |w: &[u32]| w.iter().flat_map(|w| w.to_ne_bytes()).collect::<Vec<u8>>();
        let mut body = words(&[0x4_0003, 3]);
        for (key, kind, value) in [(1, 3, &[2][..]), (2, 3, &[subtype])].iter().chain(props) {
            body.extend(words(&[*key, 0, value.len() as u32 * 4, *kind]));
            body.extend(words(value));
            body.resize(body.len().next_multiple_of(8), 0);
        }
        [words(&[body.len() as u32, 15]), body].concat()
    }

    const SIZE: (u32, u32, &[u32]) = (0x2_0003, 10, &[640, 480]);

    #[test]
    fn modes_of_formats() {
        let mut m = vec![];
        // formats: an enumeration (default YUY2; YUY2, one not read, NV12); rates: 30, 15
        let formats = (0x2_0001, 19, &[3, 0, 4, 3, 4, 4, 99, 23][..]);
        let rates = (0x2_0004, 19, &[3, 0, 8, 11, 30, 1, 30, 1, 15, 1][..]);
        add(&pod(1, &[formats, SIZE, rates]), &mut m);
        let mode = |format, num, named| Mode { format, size: (640, 480), rate: Rate { num, den: 1 }, named };
        let expected = [(Format::Yuy2, 30), (Format::Yuy2, 15), (Format::Nv12, 30), (Format::Nv12, 15)].map(|(f, r)| mode(Some(f), r, true));
        assert_eq!(m, expected);
        add(&pod(0x2_0002, &[SIZE]), &mut m); // Motion-JPEG without rates
        assert_eq!(m[4], mode(None, 30, false));
        assert_eq!(choose(&m, (640, 480), THIRTY).unwrap().format, None);
        assert_eq!(choose(&m, (640, 480), Rate { num: 45, den: 3 }).unwrap().format, Some(Format::Yuy2));
        assert!(choose(&m, (640, 481), THIRTY).is_none());
        // a range: its default; sizes and rates of 0, another subtype, no video: nothing
        m.clear();
        add(&pod(0x2_0002, &[(0x2_0003, 19, &[1, 0, 8, 10, 320, 240, 1, 1, 9999, 9999])]), &mut m);
        assert_eq!((m.len(), m[0].size), (1, (320, 240)));
        for wrong in [pod(0x2_0002, &[(0x2_0003, 10, &[0, 480])]), pod(0x2_0002, &[SIZE, (0x2_0004, 11, &[30, 0])]), pod(7, &[SIZE]), pod(1, &[SIZE]), vec![]] {
            add(&wrong, &mut m);
        }
        assert_eq!(m.len(), 1);
    }

    #[test]
    fn no_more_than_the_most() {
        let sizes: Vec<u32> = [3, 0, 8, 10, 1, 1].into_iter().chain((1..=3000).flat_map(|n| [n, n])).collect();
        let mut m = vec![];
        add(&pod(0x2_0002, &[(0x2_0003, 19, &sizes)]), &mut m);
        assert_eq!(m.len(), MOST);
    }

    #[test]
    fn what_a_stream_agreed_on() {
        let format = (0x2_0001, 3, &[23][..]);
        let raw = Raw { format: Format::Nv12, width: 640, height: 480, full: false };
        assert_eq!(agreed(&pod(1, &[format, SIZE])), Some(raw));
        assert_eq!(agreed(&pod(1, &[format, SIZE, (0x2_000c, 3, &[1])])), Some(Raw { full: true, ..raw }));
        // as PipeWire writes them: choices of nothing; one that is not settled is none
        let choice = |kind| [(0x2_0001, 19, vec![kind, 0, 4, 3, 23]), (0x2_0003, 19, vec![0, 0, 8, 10, 640, 480])];
        let of = |c: &[(u32, u32, Vec<u32>)]| agreed(&pod(1, &c.iter().map(|(k, t, v)| (*k, *t, &v[..])).collect::<Vec<_>>()));
        assert_eq!((of(&choice(0)), of(&choice(3))), (Some(raw), None));
        assert_eq!(agreed(&pod(1, &[format, (0x2_0003, 10, &[70000, 480])])), None);
        assert_eq!(agreed(&pod(0x2_0002, &[SIZE])), None);
    }
}

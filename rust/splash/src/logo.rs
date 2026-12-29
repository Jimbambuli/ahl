//! AHL's logo in motion: data/logo.txt, drawn from its curves. So it is sharp at every scale, and smaller than its pictures would be.

use crate::canvas::{Canvas, Colour, Paint, Place, Point, Shape};
use std::collections::HashMap;
use std::f32::consts::TAU;
use std::ops::Range;
use std::time::Duration;

const TEXT: &str = include_str!("../../../data/logo.txt");

pub struct Logo {
    view: (Point, f32),
    round: Duration,
    waves: [f32; 3],
    /// left and right: the ball, the angles
    from: [[f32; 4]; 2],
    sway: f32,
    feet: [Point; 2],
    blink: [f32; 4],
    still: f32,
    stroke: f32,
    colours: [Paint; 6],
    antennas: [Shape; 2],
    head: Shape,
    mask: Shape,
    eyes: Shape,
    shines: Shape,
    beak: Shape,
    mouth: Shape,
}

/// The logo at one moment.
#[derive(Clone, Copy, PartialEq, Debug)]
pub struct Pose {
    /// the place in the round
    pub place: f32,
    pub sway: f32,
    /// how far the eyes are open
    pub eyes: f32,
}

impl Logo {
    pub fn new() -> Logo {
        let lines: HashMap<&str, &str> = TEXT.lines().filter(|l| !l.starts_with('#')).filter_map(|l| l.split_once(' ')).collect();
        let line = |name: &str| lines.get(name).copied().unwrap_or_default();
        let shape = |names: &[&str]| Shape(names.iter().flat_map(|n| Shape::read(line(n)).0).map(one_way).collect());
        let stroke = numbers::<1>(line("stroke"))[0];
        let [x, y, side] = numbers(line("view"));
        Logo {
            view: (Point(x, y), side),
            round: Duration::from_millis(numbers::<1>(line("round"))[0] as u64),
            waves: numbers(line("waves")),
            from: ["waves-left", "waves-right"].map(|n| numbers(line(n))),
            sway: numbers::<1>(line("sway"))[0],
            feet: ["foot-left", "foot-right"].map(|n| numbers(line(n))).map(|[x, y]| Point(x, y)),
            blink: numbers(line("blink")),
            still: numbers::<1>(line("still"))[0],
            stroke,
            colours: ["green", "orange", "white", "eye", "line", "wave"].map(|n| paint(line(n))),
            antennas: [["antenna-left", "ball-left"], ["antenna-right", "ball-right"]].map(|n| shape(&n)),
            head: shape(&["head"]),
            mask: shape(&["mask"]),
            eyes: shape(&["eye-left", "eye-right"]),
            shines: shape(&["shine-left", "shine-right"]),
            beak: shape(&["beak"]),
            mouth: Shape::stroke(&Shape::read(line("mouth")).0.concat(), stroke),
        }
    }

    /// After TIME of the motion; none: it stands still.
    pub fn pose(&self, time: Option<Duration>) -> Pose {
        let Some(time) = time else { return Pose { place: self.still, sway: 0.0, eyes: 1.0 } };
        let place = (time.as_secs_f32() / self.round.as_secs_f32()).fract();
        let [middle, half, least, _] = self.blink;
        Pose { place, sway: self.sway * (TAU * place * 2.0).sin(), eyes: ((place - middle).abs() / half).clamp(least, 1.0) }
    }

    /// The part of the logo's height, from 0 to 1, in which waves and antennas move, and that of the eyes.
    pub fn moves(&self) -> [Range<f32>; 2] {
        let (Point(_, top), side) = self.view;
        let height = |y: f32| (y - top) / side;
        let feet = self.feet[0].1 + 2.0 * self.stroke;
        let eyes = self.eyes.0.iter().flatten().fold((f32::MAX, f32::MIN), |(a, b), p| (a.min(p.1), b.max(p.1)));
        [0.0..height(feet), height(eyes.0)..height(eyes.1)]
    }

    /// In POSE with its corner AT, SIDE pixels wide and high.
    pub fn draw(&self, on: &mut Canvas, at: Point, side: f32, pose: Pose) {
        let place = Place::new(self.view.0, at, side / self.view.1);
        let [green, orange, white, eye, line, wave] = self.colours;
        let [near, far, opaque] = self.waves;
        for [x, y, begin, end] in self.from {
            for start in [0.0, 0.5] {
                let out = (pose.place * 2.0 + start).fract();
                let r = near + out * far;
                let on_arc = |n: u8| (begin + (end - begin) * f32::from(n) / 24.0).to_radians();
                let arc: Vec<Point> = (0..=24).map(on_arc).map(|a| Point(x + r * a.cos(), y + r * a.sin())).collect();
                on.fill(&place, &Shape::stroke(&arc, self.stroke), wave, (1.0 - out) * opaque);
            }
        }
        for ((antenna, foot), degrees) in self.antennas.iter().zip(self.feet).zip([pose.sway, -pose.sway]) {
            on.fill(&place.turned(degrees, foot), antenna, green, 1.0);
        }
        on.fill(&place, &self.head, green, 1.0);
        on.fill(&place, &self.mask, white, 1.0);
        let open = place.flat(pose.eyes, self.blink[3]);
        on.fill(&open, &self.eyes, eye, 1.0);
        on.fill(&open, &self.shines, white, 1.0);
        on.fill(&place, &self.beak, orange, 1.0);
        on.fill(&place, &self.mouth, line, 1.0);
    }
}

fn numbers<const N: usize>(text: &str) -> [f32; N] {
    let mut all = text.split(' ').map(|n| n.parse().unwrap_or_default());
    std::array::from_fn(|_| all.next().unwrap_or_default())
}

/// COLOUR, or Y COLOUR Y COLOUR.
fn paint(text: &str) -> Paint {
    let words: Vec<&str> = text.split(' ').collect();
    let colour = |t: &str| {
        let n = u32::from_str_radix(t.trim_start_matches('#'), 16).unwrap_or_default();
        Colour((n >> 16) as u8, (n >> 8) as u8, n as u8)
    };
    match words[..] {
        [y0, c0, y1, c1] => Paint::Down((numbers::<1>(y0)[0], colour(c0)), (numbers::<1>(y1)[0], colour(c1))),
        _ => Paint::One(colour(text)),
    }
}

/// The same outline, its area on the same side for all: those that overlap are one.
fn one_way(mut points: Vec<Point>) -> Vec<Point> {
    let next = points.iter().cycle().skip(1);
    let area: f32 = points.iter().zip(next).map(|(p, q)| p.0 * q.1 - q.0 * p.1).sum();
    if area < 0.0 {
        points.reverse();
    }
    points
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn all_of_it_is_read() {
        let l = Logo::new();
        assert_eq!((l.view, l.round, l.stroke, l.blink), ((Point(-14.0, -40.0), 540.0), Duration::from_secs(3), 9.0, [0.42, 0.03, 0.08, 276.0]));
        assert_eq!(l.colours[0], Paint::Down((90.0, Colour(0x34, 0xbc, 0x7e)), (430.0, Colour(0x1b, 0x8f, 0x5c))));
        for (shape, outlines, points) in
            [(&l.antennas[0], 2, 148), (&l.head, 1, 97), (&l.mask, 1, 145), (&l.eyes, 2, 194), (&l.shines, 2, 194), (&l.beak, 1, 97)]
        {
            assert_eq!((shape.0.len(), shape.0.iter().map(Vec::len).sum::<usize>()), (outlines, points));
        }
        // every name of the file is one that is asked for
        let known = include_str!("logo.rs");
        for name in TEXT.lines().filter(|l| !l.starts_with('#')).filter_map(|l| l.split(' ').next()).filter(|n| !n.is_empty()) {
            assert!(known.contains(&format!("\"{name}\"")), "{name}");
        }
    }

    #[test]
    fn the_motion() {
        let l = Logo::new();
        let at = |ms| l.pose(Some(Duration::from_millis(ms)));
        assert_eq!((at(0).sway, at(0).eyes, at(3000)), (0.0, 1.0, at(0)));
        assert_eq!(at(1260).eyes, 0.08);
        assert!((at(375).sway - 2.2).abs() < 0.01);
        assert_eq!(l.pose(None), l.pose(None));
    }

    /// What is outside the parts that move is the same in every pose.
    #[test]
    fn only_these_parts_move() {
        let l = Logo::new();
        const SIDE: usize = 150;
        let drawn = |ms| {
            let mut c = Canvas::new(SIDE, SIDE);
            l.draw(&mut c, Point(0.0, 0.0), SIDE as f32, l.pose(Some(Duration::from_millis(ms))));
            c.pixels
        };
        let first = drawn(0);
        for ms in (40..3000).step_by(220) {
            for (y, (a, b)) in first.chunks(SIDE).zip(drawn(ms).chunks(SIDE)).enumerate() {
                let moves = l.moves().iter().any(|r| (r.start * SIDE as f32) as usize <= y && y < (r.end * SIDE as f32).ceil() as usize);
                assert!(moves || a == b, "{ms} ms, row {y}");
            }
        }
    }
}

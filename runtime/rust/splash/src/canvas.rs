//! Filled shapes with soft edges, in memory: as much of a drawing library as a logo and a bar need.

use std::ops::Range;

#[derive(Clone, Copy, PartialEq, Debug)]
pub struct Point(pub f32, pub f32);

/// x' = a x + c y + e, y' = b x + d y + f
#[derive(Clone, Copy)]
pub struct Place([f32; 6]);

impl Place {
    /// The plane's point AT comes to TO, SCALE times as large.
    pub fn new(at: Point, to: Point, scale: f32) -> Place {
        Place([scale, 0.0, 0.0, scale, to.0 - at.0 * scale, to.1 - at.1 * scale])
    }

    /// Within this place: turned by DEGREES around AT.
    pub fn turned(self, degrees: f32, at: Point) -> Place {
        let (sin, cos) = degrees.to_radians().sin_cos();
        self.with([cos, sin, -sin, cos, at.0 - at.0 * cos + at.1 * sin, at.1 - at.0 * sin - at.1 * cos])
    }

    /// Within this place: HEIGHT times as high, around Y.
    pub fn flat(self, height: f32, y: f32) -> Place {
        self.with([1.0, 0.0, 0.0, height, 0.0, y - y * height])
    }

    fn with(self, [a, b, c, d, e, f]: [f32; 6]) -> Place {
        let p = self.0;
        let of = |x: f32, y: f32| (p[0] * x + p[2] * y, p[1] * x + p[3] * y);
        let ((a, b), (c, d), (e, f)) = (of(a, b), of(c, d), of(e, f));
        Place([a, b, c, d, e + p[4], f + p[5]])
    }

    fn of(&self, Point(x, y): Point) -> Point {
        let p = self.0;
        Point(p[0] * x + p[2] * y + p[4], p[1] * x + p[3] * y + p[5])
    }
}

#[derive(Clone, Copy, PartialEq, Debug)]
pub struct Colour(pub u8, pub u8, pub u8);

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Paint {
    One(Colour),
    /// down the plane, from one height and its colour to the other
    Down((f32, Colour), (f32, Colour)),
}

/// Closed outlines of corners.
#[derive(Clone, Default, Debug)]
pub struct Shape(pub Vec<Vec<Point>>);

impl Shape {
    /// A path of SVG: M, L, C and Z with absolute places, words with spaces between them.
    pub fn read(text: &str) -> Shape {
        const PARTS: u8 = 24;
        let mut all: Vec<Vec<Point>> = vec![];
        let (mut kind, mut numbers) = ('M', Vec::<f32>::new());
        for word in text.split(' ') {
            if let Some(k) = word.chars().next().filter(char::is_ascii_uppercase) {
                kind = k;
                if k == 'M' {
                    all.push(vec![]);
                }
            }
            numbers.extend(word.trim_start_matches(|c: char| c.is_ascii_uppercase()).parse::<f32>());
            let Some(outline) = all.last_mut() else { return Shape::default() };
            let from = outline.last().copied().unwrap_or(Point(0.0, 0.0));
            let (a, b, to) = match (kind, &numbers[..]) {
                ('M' | 'L', [x, y]) => {
                    outline.push(Point(*x, *y));
                    numbers.clear();
                    continue;
                }
                ('C', [ax, ay, bx, by, x, y]) => (Point(*ax, *ay), Point(*bx, *by), Point(*x, *y)),
                _ => continue,
            };
            for n in 1..=PARTS {
                let t = f32::from(n) / f32::from(PARTS);
                let u = 1.0 - t;
                let of = |p: f32, a: f32, b: f32, q: f32| u * u * u * p + 3.0 * u * u * t * a + 3.0 * u * t * t * b + t * t * t * q;
                outline.push(Point(of(from.0, a.0, b.0, to.0), of(from.1, a.1, b.1, to.1)));
            }
            numbers.clear();
        }
        Shape(all)
    }

    /// Lines through POINTS, WIDTH wide, with round ends.
    pub fn stroke(points: &[Point], width: f32) -> Shape {
        const ROUND: usize = 12;
        let r = width / 2.0;
        // (the direction at a point: from the one before to the one after)
        let across = |i: usize| {
            let (Point(ax, ay), Point(bx, by)) = (points[i.saturating_sub(1)], points[(i + 1).min(points.len() - 1)]);
            // (atan2f has a new version in glibc 2.43, which the AppImage's oldest one lacks)
            f64::from(bx - ax).atan2(f64::from(ay - by)) as f32
        };
        let beside = |i: usize, angle: f32| Point(points[i].0 + r * angle.cos(), points[i].1 + r * angle.sin());
        let half = |i: usize, from: f32| (1..ROUND).map(move |n| from + std::f32::consts::PI * n as f32 / ROUND as f32).map(move |a| beside(i, a));
        let Some(last) = points.len().checked_sub(1) else { return Shape::default() };
        let mut around: Vec<Point> = (0..=last).rev().map(|i| beside(i, across(i))).collect();
        around.extend(half(0, across(0)));
        around.extend((0..=last).map(|i| beside(i, across(i) + std::f32::consts::PI)));
        around.extend(half(last, across(last) + std::f32::consts::PI));
        Shape(vec![around])
    }

    /// A rectangle with round corners.
    pub fn plate(Point(x, y): Point, width: f32, height: f32, radius: f32) -> Shape {
        let r = radius.min(width / 2.0).min(height / 2.0);
        let corners = [(x + width - r, y + height - r), (x + r, y + height - r), (x + r, y + r), (x + width - r, y + r)];
        let corner = |(q, (x, y)): (usize, (f32, f32))| {
            (0..=16).map(move |n| (q as f32 * 90.0 + f32::from(n as u8) * 90.0 / 16.0).to_radians()).map(move |a| Point(x + r * a.cos(), y + r * a.sin()))
        };
        Shape(vec![corners.into_iter().enumerate().flat_map(corner).collect()])
    }
}

/// A grey picture, how opaque each pixel is.
#[derive(Default)]
pub struct Grey {
    pub width: usize,
    pub height: usize,
    pub pixels: Vec<u8>,
}

impl Grey {
    /// A file of the form PGM (P5, 255 greys); none: it is not whole.
    pub fn read(file: &[u8]) -> Option<Grey> {
        let mut parts = file.splitn(4, |b| *b == b'\n');
        let (kind, size, most, pixels) = (parts.next()?, std::str::from_utf8(parts.next()?).ok()?, parts.next()?, parts.next()?);
        let (width, height) = size.split_once(' ')?;
        let (width, height) = (width.parse().ok()?, height.parse().ok()?);
        let whole = kind == b"P5" && most == b"255" && usize::checked_mul(width, height) == Some(pixels.len()) && width > 0;
        whole.then(|| Grey { width, height, pixels: pixels.to_vec() })
    }

    /// The mean of what a pixel covers from (X, Y) on, SIDE wide and high; in ROWS alone.
    fn mean(&self, rows: &Range<usize>, x: f32, y: f32, side: f32) -> f32 {
        let (mut sum, right, bottom) = (0.0, x + side, y + side);
        for row in (y.max(0.0) as usize).max(rows.start)..(bottom.ceil().max(0.0) as usize).min(rows.end) {
            let high = bottom.min((row + 1) as f32) - y.max(row as f32);
            for column in x.max(0.0) as usize..(right.ceil().max(0.0) as usize).min(self.width) {
                let wide = right.min((column + 1) as f32) - x.max(column as f32);
                sum += f32::from(self.pixels[row * self.width + column]) * wide * high;
            }
        }
        sum / (side * side)
    }
}

/// Pixels as Wayland's ARGB8888 has them: the colours are multiplied by the opacity.
pub struct Canvas {
    pub width: usize,
    pub height: usize,
    pub pixels: Vec<u32>,
    /// the rows that are drawn on; the others stay
    rows: Range<usize>,
    cover: Vec<f32>,
}

impl Canvas {
    pub fn new(width: usize, height: usize) -> Canvas {
        Canvas { width, height, pixels: vec![0; width * height], rows: 0..height, cover: vec![] }
    }

    /// From here on only ROWS change; they are empty.
    pub fn begin(&mut self, rows: Range<usize>) {
        self.rows = rows.start.min(self.height)..rows.end.min(self.height);
        self.pixels[self.rows.start * self.width..self.rows.end * self.width].fill(0);
    }

    /// SHAPE of the plane that PLACE puts here. Outlines that overlap are one if they run the same way around.
    pub fn fill(&mut self, place: &Place, shape: &Shape, paint: Paint, opacity: f32) {
        let outlines: Vec<Vec<Point>> = shape.0.iter().map(|o| o.iter().map(|p| place.of(*p)).collect()).collect();
        let (mut top, mut bottom, mut left, mut right) = (f32::MAX, f32::MIN, f32::MAX, f32::MIN);
        for Point(x, y) in outlines.iter().flatten() {
            (top, bottom, left, right) = (top.min(*y), bottom.max(*y), left.min(*x), right.max(*x));
        }
        let first = (top.max(0.0) as usize).max(self.rows.start);
        let end = (bottom.max(0.0).ceil() as usize).min(self.rows.end);
        let (from, to) = ((left.max(0.0) as usize).min(self.width), (right.max(0.0).ceil() as usize).min(self.width));
        if first >= end || from >= to {
            return;
        }
        let (width, stride) = (to - from, to - from + 2);
        self.cover.clear();
        self.cover.resize(stride * (end - first), 0.0);
        for o in &outlines {
            for (i, p) in o.iter().enumerate() {
                let q = o[(i + 1) % o.len()];
                let here = |p: Point| Point(p.0 - from as f32, p.1 - first as f32);
                edge(&mut self.cover, width, here(*p), here(q));
            }
        }
        for (y, cover) in self.cover.chunks_exact(stride).enumerate() {
            let row = (first + y) * self.width;
            // (where the row's middle is in the plane; the gradients are not turned with their shapes, by whose few degrees they would not differ)
            let colour = match paint {
                Paint::One(c) => c,
                Paint::Down((y0, c0), (y1, c1)) => {
                    let at = ((first + y) as f32 + 0.5 - place.0[5]) / place.0[3];
                    mixed(c0, c1, ((at - y0) / (y1 - y0)).clamp(0.0, 1.0))
                }
            };
            let mut sum = 0.0;
            for (pixel, c) in self.pixels[row + from..row + to].iter_mut().zip(cover) {
                sum += c;
                let alpha = (sum.abs().min(1.0) * opacity * 255.0 + 0.5) as u32;
                if alpha > 0 {
                    *pixel = over(*pixel, colour, alpha);
                }
            }
        }
    }
}

impl Canvas {
    /// The ROWS of PICTURE in COLOUR, the picture's corner at (X, Y), each of its pixels SCALE wide.
    pub fn stamp(&mut self, picture: &Grey, rows: Range<usize>, Point(x, y): Point, scale: f32, colour: Colour) {
        let within = |from: f32, length: usize, most: Range<usize>| {
            (from.max(0.0) as usize).max(most.start)..((from + length as f32 * scale).ceil().max(0.0) as usize).min(most.end)
        };
        let side = 1.0 / scale;
        for row in within(y + rows.start as f32 * scale, rows.len(), self.rows.clone()) {
            for column in within(x, picture.width, 0..self.width) {
                let alpha = picture.mean(&rows, (column as f32 - x) * side, (row as f32 - y) * side, side);
                let pixel = &mut self.pixels[row * self.width + column];
                *pixel = over(*pixel, colour, (alpha + 0.5) as u32);
            }
        }
    }
}

fn mixed(a: Colour, b: Colour, share: f32) -> Colour {
    let of = |a: u8, b: u8| (f32::from(a) + (f32::from(b) - f32::from(a)) * share + 0.5) as u8;
    Colour(of(a.0, b.0), of(a.1, b.1), of(a.2, b.2))
}

/// COLOUR, ALPHA (to 255) opaque, on BELOW.
fn over(below: u32, Colour(r, g, b): Colour, alpha: u32) -> u32 {
    [255, u32::from(r), u32::from(g), u32::from(b)]
        .into_iter()
        .zip([24, 16, 8, 0])
        .fold(0, |all, (new, shift)| all | (((new * alpha + ((below >> shift) & 255) * (255 - alpha) + 127) / 255) << shift))
}

/// PIXELS, each SHARE (to 255) as opaque.
pub fn faded(pixels: &[u32], share: u32) -> impl Iterator<Item = u32> + '_ {
    pixels.iter().map(move |p| [24, 16, 8, 0].into_iter().fold(0, |all, shift| all | ((((p >> shift) & 255) * share / 255) << shift)))
}

/// What the edge from P to Q adds to the area at its right: each cell gets how much more of it is covered than of the one before it. (Signed: an outline's edges make up
/// its area.)
fn edge(cover: &mut [f32], width: usize, p: Point, q: Point) {
    if p.1 == q.1 {
        return;
    }
    let (way, p, q) = if p.1 < q.1 { (1.0, p, q) } else { (-1.0, q, p) };
    let slope = (q.0 - p.0) / (q.1 - p.1);
    let mut x = p.0 - p.1.min(0.0) * slope;
    for (y, row) in cover.chunks_exact_mut(width + 2).enumerate().skip(p.1.max(0.0) as usize) {
        let high = q.1.min((y + 1) as f32) - p.1.max(y as f32);
        if high <= 0.0 {
            return;
        }
        let next = x + slope * high;
        let area = way * high;
        let (a, b) = (x.min(next).clamp(0.0, width as f32), x.max(next).clamp(0.0, width as f32));
        let (first, end) = (a as usize, b.ceil() as usize);
        if end <= first + 1 {
            let right = (a + b) / 2.0 - first as f32;
            row[first] += area * (1.0 - right);
            row[first + 1] += area * right;
        } else {
            // the part of the area that is covered up to each cell's end, by the edge's run through the cells
            let mut before = 0.0;
            let run = 1.0 / (b - a);
            for (cell, part) in row.iter_mut().enumerate().take(end).skip(first) {
                let (l, r) = (a.max(cell as f32), b.min((cell + 1) as f32));
                let done = ((l - a) + (r - a)) / 2.0 * run * (r - l) + (r - a) * run * ((cell + 1) as f32 - r);
                let now = area * done;
                *part += now - before;
                before = now;
            }
            row[end] += area - before;
        }
        x = next;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const RED: Paint = Paint::One(Colour(255, 0, 0));

    fn filled(shape: &Shape) -> Canvas {
        let mut c = Canvas::new(20, 10);
        c.fill(&Place::new(Point(0.0, 0.0), Point(0.0, 0.0), 1.0), shape, RED, 1.0);
        c
    }

    fn area(c: &Canvas) -> f32 {
        c.pixels.iter().map(|p| (p >> 24) as f32 / 255.0).sum()
    }

    #[test]
    fn areas() {
        let of = |points: &[(f32, f32)]| filled(&Shape(vec![points.iter().map(|p| Point(p.0, p.1)).collect()]));
        let square = of(&[(2.0, 2.0), (6.5, 2.0), (6.5, 5.0), (2.0, 5.0)]);
        assert_eq!((square.pixels[2 * 20 + 2], square.pixels[2 * 20 + 6], square.pixels[2 * 20 + 7]), (0xffff_0000, 0x8080_0000, 0));
        for (points, want) in [
            (&[(1.0, 1.0), (17.0, 1.0), (1.0, 9.0)][..], 64.0),
            (&[(1.0, 1.0), (1.0, 9.0), (17.0, 1.0)], 64.0), // (the other way around)
            (&[(3.2, 0.3), (18.7, 4.1), (9.1, 9.6)], 60.865),
            (&[(-10.0, -10.0), (30.0, -10.0), (30.0, 30.0), (-10.0, 30.0)], 200.0), // (all, and more)
        ] {
            let has = area(&of(points));
            assert!((has - want).abs() < 0.3, "{points:?}: {has}");
        }
    }

    #[test]
    fn paths() {
        let s = Shape::read("M1 1 L9 1 9 9 1 9 Z M3 3 L3 7 7 7 7 3 Z");
        assert_eq!((s.0.len(), s.0[1][2], area(&filled(&s))), (2, Point(7.0, 7.0), 48.0)); // (a hole runs the other way around)
        let half = area(&filled(&Shape::read("M2 8 C6 0 10 0 14 8 Z")));
        assert!((half - 48.0).abs() < 0.3, "{half}");
        assert!(Shape::read("").0.is_empty());
    }

    #[test]
    fn a_grey_picture() {
        let g = Grey::read(b"P5\n4 2\n255\n\xff\xff\0\0\xff\xff\0\0").unwrap();
        let mut c = Canvas::new(3, 1);
        c.stamp(&g, 0..2, Point(0.5, 0.0), 0.5, Colour(255, 0, 0));
        assert_eq!(c.pixels, [0x8080_0000, 0x8080_0000, 0]);
        let mut c = Canvas::new(3, 1);
        c.stamp(&g, 0..1, Point(0.0, 0.0), 0.5, Colour(255, 0, 0));
        assert_eq!(c.pixels, [0x8080_0000, 0, 0]);
        for not in [&b"P5\n4 2\n255\n\0"[..], b"P5\n0 0\n255\n", b"P6\n1 1\n255\n\0", b"P5\n99999999999 99999999999\n255\n\0", b""] {
            assert!(Grey::read(not).is_none());
        }
    }

    #[test]
    fn round_ones() {
        let has = area(&filled(&Shape::plate(Point(1.0, 1.0), 8.0, 8.0, 9.0)));
        assert!((has - 50.26).abs() < 0.4, "{has}");
        let line = area(&filled(&Shape::stroke(&[Point(4.0, 5.0), Point(9.0, 5.0), Point(14.0, 5.0)], 4.0)));
        assert!((line - (40.0 + 12.56)).abs() < 0.4, "{line}");
        assert!(Shape::stroke(&[], 1.0).0.is_empty());
    }

    #[test]
    fn only_the_rows() {
        let mut c = Canvas::new(4, 4);
        let all = Shape::plate(Point(0.0, 0.0), 4.0, 4.0, 0.0);
        c.begin(1..3);
        c.fill(&Place::new(Point(0.0, 0.0), Point(0.0, 0.0), 1.0), &all, RED, 0.5);
        assert_eq!((c.pixels[3], c.pixels[4], c.pixels[11], c.pixels[12]), (0, 0x8080_0000, 0x8080_0000, 0));
        assert_eq!(faded(&c.pixels[4..5], 0).next(), Some(0));
    }
}

//! What the window shows, in pixels: the plate, the logo with name and version below it, the bar or the mark. Only the rows that change are drawn again.

use crate::canvas::{Canvas, Colour, Grey, Paint, Place, Point, Shape};
use crate::logo::{Logo, Pose};
use crate::status::Shown;
use std::ops::Range;

/// The window's size where it chooses it itself, in logical pixels as all here.
pub const SIZE: (i32, i32) = (300, 272);
const LOGO: f32 = 150.0;
const LOGO_Y: f32 = 20.0;
/// the picture of name and version (tools/logo-text.py): where it begins, its pixels for a logical one, the row between the two lines
const TEXT_Y: f32 = 181.5;
const TEXT_PIXELS: f32 = 4.0;
const TEXT_LINES: usize = 90;
const BAR: (f32, f32) = (200.0, 4.0);
const BAR_Y: f32 = 241.0;
const CORNER: f32 = 14.0;

/// The desktop's light or dark, as its programs have them.
#[derive(Clone, Copy, PartialEq, Debug)]
pub struct Look {
    pub dark: bool,
}

impl Look {
    fn plate(self) -> Paint {
        Paint::One(if self.dark { Colour(0x2b, 0x2e, 0x33) } else { Colour(0xf6, 0xf5, 0xf4) })
    }
    fn track(self) -> Paint {
        Paint::One(if self.dark { Colour(0x45, 0x4a, 0x52) } else { Colour(0xda, 0xdc, 0xe0) })
    }
    fn name(self) -> Colour {
        if self.dark {
            Colour(0xf2, 0xf2, 0xf2)
        } else {
            Colour(0x23, 0x26, 0x29)
        }
    }
    fn version(self) -> Colour {
        if self.dark {
            Colour(0xa9, 0xab, 0xb4)
        } else {
            Colour(0x77, 0x78, 0x7c)
        }
    }
}
const DONE: Paint = Paint::One(Colour(0x30, 0xb6, 0x79));
const WRONG: Paint = Paint::One(Colour(0xda, 0x44, 0x53));
const WHITE: Paint = Paint::One(Colour(255, 255, 255));

/// Everything a picture depends on.
#[derive(Clone, Copy, PartialEq, Debug)]
pub struct Picture {
    /// logical
    pub size: (i32, i32),
    /// the window is a plate on the desktop, not a whole screen
    pub free: bool,
    /// pixels per logical one
    pub scale: f32,
    /// how full the bar is
    pub level: f32,
    pub look: Look,
    pub pose: Pose,
    pub shown: Shown,
}

pub struct Scene {
    logo: Logo,
    text: Grey,
    pub canvas: Canvas,
    last: Option<Picture>,
}

impl Scene {
    /// TEXT: the picture of AHL's name and version
    pub fn new(text: Grey) -> Scene {
        Scene { logo: Logo::new(), text, canvas: Canvas::new(0, 0), last: None }
    }

    pub fn logo(&self) -> &Logo {
        &self.logo
    }

    /// Draws PICTURE; the rows of the canvas that are new.
    pub fn draw(&mut self, picture: Picture) -> Vec<Range<usize>> {
        let rows = self.changed(&picture);
        self.last = Some(picture);
        for r in &rows {
            self.canvas.begin(r.clone());
            self.whole(&picture);
        }
        rows
    }

    fn changed(&mut self, new: &Picture) -> Vec<Range<usize>> {
        let pixels = |n: i32| (n as f32 * new.scale).round().max(1.0) as usize;
        let (width, height) = (pixels(new.size.0), pixels(new.size.1));
        let same = |l: &Picture| {
            (l.size, l.free, l.scale, l.look) == (new.size, new.free, new.scale, new.look) && (l.shown == Shown::Failed) == (new.shown == Shown::Failed)
        };
        let Some(last) = self.last.filter(same) else {
            self.canvas = Canvas::new(width, height);
            return std::iter::once(0..height).collect();
        };
        let (_, y) = corner(new);
        let rows = |from: f32, to: f32| ((y + from) * new.scale) as usize..(((y + to) * new.scale).ceil() as usize).min(height);
        let [waves, eyes] = self.logo.moves().map(|r| rows(LOGO_Y + r.start * LOGO, LOGO_Y + r.end * LOGO));
        let moved = Pose { eyes: last.pose.eyes, ..new.pose } != last.pose;
        [(moved, waves), (new.pose.eyes != last.pose.eyes, eyes), ((new.shown, new.level) != (last.shown, last.level), rows(BAR_Y, BAR_Y + BAR.1))]
            .into_iter()
            .filter_map(|(is, rows)| is.then_some(rows))
            .collect()
    }

    fn whole(&mut self, p: &Picture) {
        let c = &mut self.canvas;
        let origin = Point(0.0, 0.0);
        let window = Place::new(origin, origin, p.scale);
        let (width, height) = (p.size.0 as f32, p.size.1 as f32);
        c.fill(&window, &Shape::plate(origin, width + 1.0, height + 1.0, 0.0), p.look.plate(), if p.free { 0.0 } else { 1.0 });
        if p.free {
            c.fill(&window, &Shape::plate(origin, width, height, CORNER), p.look.plate(), 1.0);
        }
        let (x, y) = corner(p);
        let at = Point((x + (SIZE.0 as f32 - LOGO) / 2.0) * p.scale, (y + LOGO_Y) * p.scale);
        self.logo.draw(c, at, LOGO * p.scale, p.pose);
        let scale = p.scale / TEXT_PIXELS;
        let middle = x + SIZE.0 as f32 / 2.0;
        let at = Point(middle * p.scale - self.text.width as f32 * scale / 2.0, (y + TEXT_Y) * p.scale);
        let lines = TEXT_LINES.min(self.text.height);
        c.stamp(&self.text, 0..lines, at, scale, p.look.name());
        c.stamp(&self.text, lines..self.text.height, at, scale, p.look.version());
        let (left, top) = (x + (SIZE.0 as f32 - BAR.0) / 2.0, y + BAR_Y);
        match p.shown {
            Shown::Going { .. } => {
                let bar = |width: f32| Shape::plate(Point(left, top), width, BAR.1, BAR.1 / 2.0);
                c.fill(&window, &bar(BAR.0), p.look.track(), 1.0);
                c.fill(&window, &bar((BAR.0 * p.level).max(BAR.1)), DONE, 1.0);
            }
            Shown::Failed => {
                let middle = Point(x + 198.0, y + 144.0);
                let round = |r: f32| Shape::plate(Point(middle.0 - r, middle.1 - r), 2.0 * r, 2.0 * r, r);
                c.fill(&window, &round(21.0), p.look.plate(), 1.0);
                c.fill(&window, &round(18.0), WRONG, 1.0);
                let line = [Point(middle.0, middle.1 - 9.0), Point(middle.0, middle.1 + 2.0)];
                c.fill(&window, &Shape::stroke(&line, 4.0), WHITE, 1.0);
                c.fill(&window, &Shape::plate(Point(middle.0 - 2.3, middle.1 + 6.5), 4.6, 4.6, 2.3), WHITE, 1.0);
            }
            _ => {}
        }
    }
}

/// Where the plate would begin: a window of another size has it in its middle.
fn corner(p: &Picture) -> (f32, f32) {
    (((p.size.0 - SIZE.0) / 2) as f32, ((p.size.1 - SIZE.1) / 2) as f32)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    fn text() -> Grey {
        Grey { width: 200, height: 186, pixels: (0..200 * 186).map(|n| (n % 251) as u8).collect() }
    }

    /// A picture that was drawn by its changes is the one that is drawn at once.
    #[test]
    fn what_changes_is_drawn() {
        for (scale, size, free) in [(1.0, SIZE, true), (1.5, SIZE, true), (2.0, (360, 700), false)] {
            let mut scene = Scene::new(text());
            let mut p =
                Picture { size, free, scale, look: Look { dark: false }, pose: scene.logo().pose(Some(Duration::ZERO)), shown: Shown::BEGIN, level: 0.0 };
            assert_eq!(scene.draw(p)[0].end, (size.1 as f32 * scale) as usize);
            for (n, ms) in (0..3000).step_by(210).enumerate() {
                p.pose = scene.logo().pose(Some(Duration::from_millis(ms)));
                p.level = ms as f32 / 3000.0;
                p.look.dark = n > 9;
                scene.draw(p);
                let mut other = Scene::new(text());
                other.draw(p);
                assert!(scene.canvas.pixels == other.canvas.pixels, "{scale} {ms}");
            }
            assert!(scene.draw(p).is_empty());
            p.shown = Shown::Failed;
            assert_eq!(scene.draw(p).len(), 1);
            assert_eq!(scene.canvas.pixels[0] == 0, free); // (the corner is the desktop's)
        }
    }
}

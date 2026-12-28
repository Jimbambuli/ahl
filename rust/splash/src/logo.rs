//! AHL's logo, drawn from its icon's shapes, and its motion: waves at the antennas' balls, a slight sway, now and then a blink.

use crate::gtk::Op::{C, L, M, Z};
use crate::gtk::{Canvas, Colour, Gradient, Op};
use std::f64::consts::TAU;
use std::time::Duration;

/// One round of the motion: the waves twice, the sway twice, one blink.
const ROUND: Duration = Duration::from_millis(3000);
/// The blink in the round: its middle, half its length.
const BLINK: (f64, f64) = (0.42, 0.03);

/// The logo in an area of WIDTH x HEIGHT, MOVING for so long; none: it stands still, waves out and eyes open.
pub fn draw(c: &Canvas, width: f64, height: f64, moving: Option<Duration>) {
    let (phase, sway, eyes) = match moving {
        None => (0.13, 0.0, 1.0),
        Some(time) => {
            let phase = (time.as_secs_f64() / ROUND.as_secs_f64()).fract();
            (phase, SWAY * (TAU * phase * 2.0).sin(), ((phase - BLINK.0).abs() / BLINK.1).clamp(0.08, 1.0))
        }
    };
    let size = width.min(height);
    c.translate((width - size) / 2.0, (height - size) / 2.0);
    c.scale(size / VIEW, size / VIEW);
    c.translate(-VIEW_AT.0, -VIEW_AT.1);
    let green = c.gradient((90.0, Colour(0x34, 0xBC, 0x7E)), (430.0, Colour(0x1B, 0x8F, 0x5C)));
    let orange = c.gradient((296.0, Colour(0xFF, 0xC9, 0x3C)), (392.0, Colour(0xF0, 0x93, 0x0A)));
    c.line(STROKE);
    wave(c, 156.0, (150.0, 240.0), phase);
    wave(c, 356.0, (-60.0, 30.0), phase);
    antenna(c, 190.0, sway, [ANT_L, BALL_L], &green);
    antenna(c, 322.0, -sway, [ANT_R, BALL_R], &green);
    c.colours(&green);
    fill(c, &[HEAD]);
    c.colour(WHITE, 1.0);
    fill(c, &[MASK]);
    c.within(|| {
        c.translate(0.0, EYE_Y);
        c.scale(1.0, eyes);
        c.translate(0.0, -EYE_Y);
        c.colour(Colour(0x10, 0x15, 0x1B), 1.0);
        fill(c, &[EYE_L, EYE_R]);
        c.colour(WHITE, 1.0);
        fill(c, &[SHINE_L, SHINE_R]);
    });
    c.colours(&orange);
    fill(c, &[BEAK]);
    c.colour(Colour(0xB8, 0x6E, 0x00), 1.0);
    c.path(MOUTH);
    c.stroke();
}

fn fill(c: &Canvas, paths: &[&[Op]]) {
    paths.iter().for_each(|p| c.path(p));
    c.fill();
}

/// Two waves that go out from the ball at X, between two angles.
fn wave(c: &Canvas, x: f64, angles: (f64, f64), phase: f64) {
    for start in [0.0, 0.5] {
        let out = (phase * 2.0 + start).fract();
        c.colour(Colour(0x30, 0xB6, 0x79), (1.0 - out) * 0.75);
        c.arc(x, 44.0, 26.0 + out * 46.0, angles.0, angles.1);
        c.stroke();
    }
}

/// An antenna with its ball, turned around its foot at X.
fn antenna(c: &Canvas, x: f64, degrees: f64, parts: [&[Op]; 2], green: &Gradient) {
    c.within(|| {
        c.translate(x, FOOT_Y);
        c.rotate(degrees);
        c.translate(-x, -FOOT_Y);
        c.colours(green);
        fill(c, &parts);
    });
}

const WHITE: Colour = Colour(255, 255, 255);
/// The part of the icon's plane that is seen: its corner and its side.
const VIEW_AT: (f64, f64) = (-14.0, -40.0);
const VIEW: f64 = 540.0;
const FOOT_Y: f64 = 112.0;
const EYE_Y: f64 = 276.0;
/// in degrees
const SWAY: f64 = 2.2;
const STROKE: f64 = 9.0;

// the shapes of AHL's icon
const HEAD: &[Op] = &[
    M(256.0, 92.0),
    C(146.0, 92.0, 72.0, 180.0, 72.0, 292.0),
    C(72.0, 392.0, 146.0, 452.0, 256.0, 452.0),
    C(366.0, 452.0, 440.0, 392.0, 440.0, 292.0),
    C(440.0, 180.0, 366.0, 92.0, 256.0, 92.0),
    Z,
];
const MASK: &[Op] = &[
    M(256.0, 236.0),
    C(236.0, 196.0, 200.0, 180.0, 168.0, 184.0),
    C(126.0, 190.0, 106.0, 232.0, 108.0, 284.0),
    C(112.0, 366.0, 176.0, 424.0, 256.0, 424.0),
    C(336.0, 424.0, 400.0, 366.0, 404.0, 284.0),
    C(406.0, 232.0, 386.0, 190.0, 344.0, 184.0),
    C(312.0, 180.0, 276.0, 196.0, 256.0, 236.0),
    Z,
];
const ANT_L: &[Op] = &[
    M(199.84, 107.08),
    L(169.84, 47.08),
    C(167.12, 41.65, 160.51, 39.44, 155.08, 42.16),
    C(149.65, 44.88, 147.44, 51.49, 150.16, 56.92),
    L(180.16, 116.92),
    Z,
];
const ANT_R: &[Op] = &[
    M(331.84, 116.92),
    L(361.84, 56.92),
    C(364.56, 51.49, 362.35, 44.88, 356.92, 42.16),
    C(351.49, 39.44, 344.88, 41.65, 342.16, 47.08),
    L(312.16, 107.08),
    Z,
];
const BALL_L: &[Op] = &[
    M(136.0, 44.0),
    C(136.0, 55.05, 144.95, 64.0, 156.0, 64.0),
    C(167.05, 64.0, 176.0, 55.05, 176.0, 44.0),
    C(176.0, 32.95, 167.05, 24.0, 156.0, 24.0),
    C(144.95, 24.0, 136.0, 32.95, 136.0, 44.0),
    Z,
];
const BALL_R: &[Op] = &[
    M(336.0, 44.0),
    C(336.0, 55.05, 344.95, 64.0, 356.0, 64.0),
    C(367.05, 64.0, 376.0, 55.05, 376.0, 44.0),
    C(376.0, 32.95, 367.05, 24.0, 356.0, 24.0),
    C(344.95, 24.0, 336.0, 32.95, 336.0, 44.0),
    Z,
];
const EYE_L: &[Op] = &[
    M(164.0, 276.0),
    C(164.0, 288.15, 173.85, 298.0, 186.0, 298.0),
    C(198.15, 298.0, 208.0, 288.15, 208.0, 276.0),
    C(208.0, 263.85, 198.15, 254.0, 186.0, 254.0),
    C(173.85, 254.0, 164.0, 263.85, 164.0, 276.0),
    Z,
];
const EYE_R: &[Op] = &[
    M(304.0, 276.0),
    C(304.0, 288.15, 313.85, 298.0, 326.0, 298.0),
    C(338.15, 298.0, 348.0, 288.15, 348.0, 276.0),
    C(348.0, 263.85, 338.15, 254.0, 326.0, 254.0),
    C(313.85, 254.0, 304.0, 263.85, 304.0, 276.0),
    Z,
];
const SHINE_L: &[Op] = &[
    M(187.0, 268.0),
    C(187.0, 271.87, 190.13, 275.0, 194.0, 275.0),
    C(197.87, 275.0, 201.0, 271.87, 201.0, 268.0),
    C(201.0, 264.13, 197.87, 261.0, 194.0, 261.0),
    C(190.13, 261.0, 187.0, 264.13, 187.0, 268.0),
    Z,
];
const SHINE_R: &[Op] = &[
    M(327.0, 268.0),
    C(327.0, 271.87, 330.13, 275.0, 334.0, 275.0),
    C(337.87, 275.0, 341.0, 271.87, 341.0, 268.0),
    C(341.0, 264.13, 337.87, 261.0, 334.0, 261.0),
    C(330.13, 261.0, 327.0, 264.13, 327.0, 268.0),
    Z,
];
const BEAK: &[Op] = &[
    M(256.0, 296.0),
    C(284.0, 296.0, 312.0, 312.0, 312.0, 326.0),
    C(312.0, 344.0, 280.0, 366.0, 256.0, 366.0),
    C(232.0, 366.0, 200.0, 344.0, 200.0, 326.0),
    C(200.0, 312.0, 228.0, 296.0, 256.0, 296.0),
    Z,
];
const MOUTH: &[Op] = &[M(218.0, 328.0), C(243.33, 341.33, 268.67, 341.33, 294.0, 328.0)];

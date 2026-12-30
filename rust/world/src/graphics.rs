//! The world's graphics card: the one the desktop draws with, so that windows' buffers stay in its memory. An app may have another (ahl.Cards).

use crate::events::{Child, Events};
use crate::{log_line, Paths};
use base::{About, Result};
use sandbox::gpu::{self, Card};
use std::ffi::OsString;
use std::fs::File;
use std::process::{Command, Stdio};
use std::time::Duration;

/// How long the compositor may take for its answer, a card's driver for its own.
const COMPOSITOR: Duration = Duration::from_secs(1);
const DRIVER: Duration = Duration::from_secs(10);

/// What the world's processes hear of it (gpu::CARD, gpu::SHOWN_ELSEWHERE); both empty on a machine with one card, whatever the environment says.
pub fn choose(p: &Paths, events: &Events) -> Result<Vec<(&'static str, OsString)>> {
    let all = gpu::cards();
    let (mut world, mut elsewhere) = (None, false);
    if all.len() > 1 {
        let mut ask = p.w.command(&p.w.helper("ahl_seat"));
        ask.arg("card").env_remove("LD_PRELOAD").env_remove("LD_LIBRARY_PATH");
        let number = said(p, events, ask, COMPOSITOR)?;
        let desktop = gpu::by_number(&all, number.trim());
        // (the desktop may draw with a card that has no Vulkan driver)
        for c in order(&all, desktop) {
            let mut ask = p.w.command(&p.w.helper("ahl"));
            ask.args(["sandbox", "driver"]).env(gpu::CARD, &c.id);
            if gpu::name(&said(p, events, ask, DRIVER)?).is_some() {
                world = Some(c);
                break;
            }
        }
        // (a compositor that does not name its card may have any)
        elsewhere = world.is_some() && world != desktop && base::env("WAYLAND_DISPLAY").is_some();
        let id = |c: Option<&Card>| c.map_or("not known", |c| c.id.as_str()).to_string();
        log_line!("{} graphics cards: the desktop's is {}, the world's {}", all.len(), id(desktop), id(world));
    }
    Ok(vec![(gpu::CARD, world.map_or("", |c| c.id.as_str()).into()), (gpu::SHOWN_ELSEWHERE, if elsewhere { "1" } else { "" }.into())])
}

/// The desktop's, the one the firmware began with, the others.
fn order<'a>(all: &'a [Card], desktop: Option<&'a Card>) -> Vec<&'a Card> {
    let mut cards: Vec<&Card> = all.iter().collect();
    cards.sort_by_key(|c| (desktop != Some(*c), !c.first));
    cards
}

/// What a program says; nothing at its limit.
fn said(p: &Paths, events: &Events, mut c: Command, limit: Duration) -> Result<String> {
    let to = p.v.join("card");
    c.stdin(Stdio::null()).stdout(File::create(&to).about("card")?);
    let mut child = Child::start(c, Some(limit))?;
    loop {
        if let Some(end) = child.ended() {
            return Ok(if end.in_time { std::fs::read_to_string(&to).unwrap_or_default() } else { String::new() });
        }
        if events.wait([&child].into_iter(), None)? {
            child.terminate();
            return Ok(String::new());
        }
    }
}

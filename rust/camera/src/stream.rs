//! A camera's stream into the buffers of the HAL's file.

use crate::mode::{agreed, Mode};
use crate::picture::{Block, Encoder, Raw};
use crate::protocol::{Room, Tell};
use base::message;
use pw::{pod, Core, Direction, Key, StreamCycle, StreamSpec};
use rustix::io::Errno;
use rustix::time::{clock_gettime, ClockId};
use std::os::fd::OwnedFd;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, Instant};

/// One that neither runs nor fails within this time has failed.
const LIMIT: Duration = Duration::from_secs(10);

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum State {
    /// the HAL waits for the answer
    Starting {
        until: Instant,
    },
    Running,
    /// it failed: whether its camera went too is known after this sync
    Failed(i32),
}

/// What the program tells the stream's cycles.
#[derive(Default)]
struct Shared {
    /// bit i: buffer i is the camera's to fill
    queued: AtomicU32,
    raw: Mutex<Option<Raw>>,
}

pub struct Stream {
    pub key: Key,
    pub device: u32,
    pub state: State,
    pub mode: Mode,
    buffers: u32,
    shared: Arc<Shared>,
    stream: pw::Stream,
}

impl Stream {
    /// Of the node SERIAL and no other: a stream whose camera goes ends, it does not move.
    pub fn start(core: &Core, key: Key, serial: &str, device: u32, mode: Mode, room: Room, hal: &OwnedFd) -> Result<Stream, Errno> {
        // (a file that is shorter would grow by what is written)
        if rustix::fs::fstat(&room.file)?.st_size < i64::from(room.buffers) * i64::from(room.size) {
            return Err(Errno::INVAL);
        }
        let failed = |e: &dyn std::fmt::Display| {
            eprintln!("ahl_camera: no stream: {e}");
            Errno::IO
        };
        let encoder = mode.format.map(|_| Encoder::new()).transpose().map_err(|e| failed(&e))?;
        let (shared, hal) = (Arc::new(Shared::default()), hal.try_clone().map_err(|e| failed(&e))?);
        let buffers = room.buffers;
        let frames = Frames { hal, device, mode, room, shared: shared.clone(), encoder, said: false };
        let props =
            [("media.type", "Video"), ("media.category", "Capture"), ("media.role", "Camera"), ("target.object", serial), ("node.dont-reconnect", "true")];
        let format = pod::video_format(mode.format.map(|f| f.id()), mode.size, mode.named.then_some((mode.rate.num, mode.rate.den)));
        let spec = StreamSpec { name: "camera", props: &props, direction: Direction::Input, formats: &[format], real_time: false };
        let stream = core.stream(key, spec, Box::new(frames)).map_err(|e| failed(&e))?;
        Ok(Stream { key, device, state: State::Starting { until: Instant::now() + LIMIT }, mode, buffers, shared, stream })
    }

    pub fn queue(&self, buffer: u32) {
        if buffer < self.buffers {
            self.shared.queued.fetch_or(1 << buffer, Ordering::Relaxed);
        }
    }

    /// The format they agreed on.
    pub fn agreed(&self, format: &[u8]) {
        *self.shared.raw.lock().unwrap_or_else(PoisonError::into_inner) = agreed(format);
        if let Err(e) = self.stream.update_params(&[pod::readable_buffers()]) {
            eprintln!("ahl_camera: the stream's buffers: {e}");
        }
    }
}

/// The cycles, on the program's thread: a frame of the camera, into the next free buffer.
struct Frames {
    hal: OwnedFd,
    device: u32,
    mode: Mode,
    room: Room,
    shared: Arc<Shared>,
    encoder: Option<Encoder>,
    /// that a frame could not be taken: once
    said: bool,
}

impl Frames {
    fn jpeg<'a>(&'a mut self, blocks: &[pw::Block<'a>]) -> Result<&'a [u8], String> {
        if blocks.first().is_none_or(|b| b.flags & pw::FLAG_CORRUPTED != 0) {
            return Ok(&[]);
        }
        let Some(encoder) = &mut self.encoder else { return Ok(blocks[0].bytes) };
        let raw = *self.shared.raw.lock().unwrap_or_else(PoisonError::into_inner);
        let raw = raw.filter(|r| (u32::from(r.width), u32::from(r.height)) == self.mode.size).ok_or("a frame of another format than was asked for")?;
        let blocks: Vec<Block> = blocks.iter().map(|b| Block { bytes: b.bytes, stride: b.stride }).collect();
        encoder.encode(raw, &blocks)
    }

    /// The frame as JPEG in BUFFER: its size.
    fn write(&mut self, buffer: u32, blocks: &[pw::Block]) -> Result<u32, String> {
        let (at, most) = (u64::from(buffer) * u64::from(self.room.size), self.room.size as usize);
        let file = self.room.file.try_clone().map_err(|e| e.to_string())?;
        let jpeg = self.jpeg(blocks)?;
        if jpeg.len() > most {
            return Err(format!("a frame of {} bytes, the buffers have {most}", jpeg.len()));
        }
        // (at a place: the file's own position is the HAL's)
        let mut done = 0;
        while done < jpeg.len() {
            match rustix::io::pwrite(&file, &jpeg[done..], at + done as u64) {
                Ok(n) if n > 0 => done += n,
                Err(Errno::INTR) => {}
                r => return Err(format!("the HAL's buffer: {r:?}")),
            }
        }
        Ok(done as u32)
    }
}

impl StreamCycle for Frames {
    fn newest(&self) -> bool {
        true
    }

    fn take_blocks(&mut self, blocks: &[pw::Block]) {
        let now = clock_gettime(ClockId::Monotonic);
        let queued = self.shared.queued.load(Ordering::Relaxed);
        if queued == 0 {
            return; // the HAL is behind: the frame is dropped
        }
        let buffer = queued.trailing_zeros();
        let size = self.write(buffer, blocks).unwrap_or_else(|e| {
            if !std::mem::replace(&mut self.said, true) {
                eprintln!("ahl_camera: frames are dropped: {e}");
            }
            0
        });
        if size > 0 {
            self.shared.queued.fetch_and(!(1 << buffer), Ordering::Relaxed);
            let time = now.tv_sec as u64 * 1_000_000_000 + now.tv_nsec as u64;
            // (an error: the HAL has ended, which the program sees too)
            let _ = message::send(&self.hal, &Tell::Frame { device: self.device, buffer, size, time }.bytes(), &[]);
        }
    }
}

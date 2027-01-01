//! ahl_vaapi_codec: the codec process of the VA-API helper (rust/vaapi), in a sandbox of its own (`ahl sandbox codec`), its standard input the
//! helper's end of the control socket. FFmpeg, libva and the GPU's driver load only while a codec is in use: it ends when it was idle for a
//! while, or with the HAL. It decodes with FFmpeg's VA-API decoders (hardware only, no software path) into the dma-buf of the HAL's graphic
//! block by the video processor, and encodes H.264 and HEVC from the HAL's input block, each packet of the bitstream in a memfd.
//!
//! The main thread owns the list of the sessions and serves the control socket. A decoder is a thread that owns all of its session: a call to
//! the GPU waits for it, and one video does not wait for another. An encoder is a process (`ahl_vaapi_codec --encoder KIND PARENT DRIVER`, the
//! session's socket its standard input). A driver that fails takes the one
//! recording with it, and what it holds on the GPU is gone for certain at its end; it costs about 26 ms once. (On AMD VCN it also has to be: an encoder created after another one
//! was destroyed in the same process hangs the ring, Mesa issue #16824.)

mod ffi;
mod session;
mod stream;

// workarounds for faults of FFmpeg's, each with what is there without its file
#[cfg(quirk = "ffmpeg-av1-new-sequence")]
#[path = "../../../quirks/ffmpeg-av1-new-sequence.rs"]
mod sequence;
#[cfg(not(quirk = "ffmpeg-av1-new-sequence"))]
mod sequence {
    #[derive(Default)]
    pub struct Sequence {}
    impl Sequence {
        pub fn changes(&mut self, _: &[u8]) -> bool {
            false
        }
    }
}
#[cfg(quirk = "ffmpeg-hevc-transfer")]
#[path = "../../../quirks/ffmpeg-hevc-transfer.rs"]
mod transfer;
#[cfg(not(quirk = "ffmpeg-hevc-transfer"))]
mod transfer {
    pub const NO_TRANSFER: [u8; 0] = [];
    pub fn has_sps(_: &[u8]) -> bool {
        false
    }
}

use base::inbox::{inbox, Inbox, Post};
use base::message::{receive, send};
use base::{helper, wait, About, Failed, Result};
use ffi::{has_decoder, Device};
use rustix::io::Errno;
use rustix::net::{socketpair, AddressFamily, SocketFlags, SocketType};
use rustix::process::{getppid, pidfd_open, set_parent_process_death_signal, Pid, PidfdFlags, Signal};
use std::io::ErrorKind;
use std::os::fd::{AsFd, BorrowedFd, OwnedFd};
use std::process::{Child, Command, ExitCode, Stdio};
use std::time::{Duration, Instant};
use vaapi::{Kind, Request, Tell, MAX_DECODERS, MAX_ENCODERS, SIZE};

const IDLE: Duration = Duration::from_secs(10);

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    base::ended(
        "ahl_vaapi_codec",
        match args[..] {
            [] => helper::socket().and_then(|control| Codecs::new(control)?.serve()),
            ["--encoder", kind, parent, driver] => encoder(kind, parent, driver),
            ["--ask"] => ask(),
            _ => Err(Failed { status: 2, text: "usage: ahl_vaapi_codec".into() }),
        },
    )
}

/// For `ahl check`, a fact a line: "ffmpeg KIND..." (what FFmpeg decodes), then of the VA-API driver, if one loads, "driver NAME" and "decodes KIND..." (8 bit).
fn ask() -> Result<()> {
    let kinds = |has: &dyn Fn(Kind) -> bool| {
        let all = [(Kind::Avc, " h264"), (Kind::Hevc, " hevc"), (Kind::Vp9, " vp9"), (Kind::Av1, " av1")];
        all.iter().filter(|k| has(k.0)).map(|k| k.1).collect::<String>()
    };
    println!("ffmpeg{}", kinds(&has_decoder));
    if let Some(device) = ffi::within(ffi::LIMIT, Device::open) {
        let d = device.display();
        println!("driver {}\ndecodes{}", d.vendor(), kinds(&|k| device.decodes(k)));
    }
    Ok(())
}

/// The driver an encoder's process is told of.
const VULKAN: &str = "vulkan";

/// One encoder; ends with its socket or the codec process.
fn encoder(kind: &str, parent: &str, driver: &str) -> Result<()> {
    set_parent_process_death_signal(Some(Signal::KILL)).about("the end with the codec process")?;
    if getppid().map(|p| p.as_raw_nonzero().get()) != parent.parse().ok() {
        return Ok(()); // it ended before
    }
    let kind = kind.parse().ok().and_then(Kind::of).ok_or_else(|| Failed::new("a kind that is not known"))?;
    // (the codec process has tried the driver: VCN of AMD's hangs where a process that encodes has decoded before)
    let device = Device::load(driver == VULKAN).ok_or_else(|| Failed::new("no VA-API device"))?;
    session::encoder(&helper::socket()?, &device, kind);
    Ok(())
}

/// What the GPU has, asked with the first message.
enum Gpu {
    Unasked,
    None,
    There { device: Device, mask: u32 },
}

struct Codecs {
    control: OwnedFd,
    gpu: Gpu,
    decoders: usize,
    /// a decoder that has ended
    ended: (Post<()>, Inbox<()>),
    encoders: Vec<Encoder>,
}

struct Encoder {
    process: Child,
    end: OwnedFd,
}

impl Codecs {
    fn new(control: OwnedFd) -> Result<Codecs> {
        Ok(Codecs { control, gpu: Gpu::Unasked, decoders: 0, ended: inbox().about("an inbox")?, encoders: vec![] })
    }

    /// Until the HAL closes its end or nothing was in use for a while; only between two messages, so what comes later waits for the next codec
    /// process.
    fn serve(mut self) -> Result<()> {
        let mut used = Instant::now();
        loop {
            let busy = self.decoders > 0 || !self.encoders.is_empty();
            let asked = self.wait((!busy).then(|| used + IDLE), true)?;
            if busy || asked {
                used = Instant::now();
            } else if used.elapsed() >= IDLE {
                eprintln!("ahl_vaapi: idle: ends");
                return Ok(());
            }
            if !asked {
                continue;
            }
            let mut message = [0; SIZE];
            let (tag, request) = match receive(&self.control, &mut message) {
                Ok(None) => return Ok(()),
                // (one of another size has no tag to answer to)
                Ok(Some((n, _))) => Request::read(&message[..n]).unwrap_or((0, Request::Unknown)),
                Err(e) if e.kind() == ErrorKind::InvalidData => (0, Request::Unknown),
                Err(e) => return Err(e).about("the HAL"),
            };
            if !ffi::within(ffi::LIMIT, || self.answer(tag, request)) {
                return Ok(());
            }
        }
    }

    /// Until something ends, END comes or, if ASKED, a message is there: whether one is.
    fn wait(&mut self, end: Option<Instant>, asked: bool) -> Result<bool> {
        let mut fds: Vec<BorrowedFd> = vec![self.ended.1.as_fd()];
        fds.extend(self.encoders.iter().map(|e| e.end.as_fd()));
        if asked {
            fds.push(self.control.as_fd());
        }
        let ready = wait::any(&fds, end).about("waiting")?;
        self.decoders -= self.ended.1.take().len().min(self.decoders);
        let mut ended = ready[1..].iter().map(|r| r.input);
        self.encoders.retain_mut(|e| !(ended.next() == Some(true) && e.process.wait().is_ok()));
        Ok(asked && ready[ready.len() - 1].input)
    }

    /// False: the HAL has closed its end.
    fn answer(&mut self, tag: u64, request: Request) -> bool {
        let done = |status| Tell::Done { tag, status };
        let refused = |e: Errno| Tell::Done { tag, status: -e.raw_os_error() };
        let (tell, socket) = match request {
            Request::Probe => (done(self.gpu().map_or(0, |(_, mask)| mask) as i32), None),
            Request::Limits(kind) => match self.gpu() {
                Some((device, mask)) if mask & kind.encoded() != 0 => {
                    (device.display().limits(kind).map_or_else(refused, |limits| Tell::Limits { tag, limits }), None)
                }
                _ => (refused(Errno::INVAL), None),
            },
            Request::Open { kind, encoder } => match self.open(kind, encoder) {
                Ok(socket) => (done(0), Some(socket)),
                Err(e) => (refused(e), None),
            },
            Request::Unknown => (refused(Errno::INVAL), None),
        };
        let fds: Vec<BorrowedFd> = socket.iter().map(|s| s.as_fd()).collect();
        send(&self.control, &tell.bytes(), &fds).is_ok()
    }

    /// The device and the kinds it has, as PROBE's answer has them.
    fn gpu(&mut self) -> Option<(&Device, u32)> {
        if let Gpu::Unasked = self.gpu {
            self.gpu = Device::open().map_or(Gpu::None, |device| {
                let d = device.display();
                let bit = |is: bool, bit: u32| if is { bit } else { 0 };
                let mask = Kind::ALL.iter().fold(0, |mask, k| {
                    let decodes = device.decodes(*k);
                    let ten_bit = decodes && d.decodes(*k, true);
                    mask | bit(decodes, k.decoded()) | bit(ten_bit, k.decoded_10bit()) | bit(device.encodes(*k), k.encoded())
                });
                eprintln!("ahl_vaapi: {}: mask {mask:#x}", d.vendor());
                Gpu::There { device, mask }
            });
        }
        match &self.gpu {
            Gpu::There { device, mask } => Some((device, *mask)),
            _ => None,
        }
    }

    /// A session: the HAL's end of its socket.
    fn open(&mut self, kind: Kind, encoder: bool) -> std::result::Result<OwnedFd, Errno> {
        // (a codec process's first message may be this one: the HAL asked an earlier one what there is)
        let (device, mask) = self.gpu().ok_or(Errno::NOSYS)?;
        if mask & if encoder { kind.encoded() } else { kind.decoded() } == 0 {
            return Err(Errno::NOSYS);
        }
        let device = device.another()?;
        // the HAL opens no more than these: if all are taken, one it closed is still ending
        let full = |c: &Codecs| if encoder { c.encoders.len() >= MAX_ENCODERS } else { c.decoders >= MAX_DECODERS };
        let end = Instant::now() + Duration::from_secs(2);
        while full(self) {
            if Instant::now() >= end || self.wait(Some(end), false).is_err() {
                return Err(Errno::NOSPC);
            }
        }
        let (hal, here) = socketpair(AddressFamily::UNIX, SocketType::SEQPACKET, SocketFlags::CLOEXEC, None)?;
        if encoder {
            self.encoders.push(Encoder::start(kind, here, device.vulkan()).map_err(|e| {
                eprintln!("ahl_vaapi: no encoder process: {e}");
                Errno::from_io_error(&e).unwrap_or(Errno::AGAIN)
            })?);
        } else {
            let ended = self.ended.0.clone();
            let run = move || {
                session::decoder(&here, &device, kind);
                drop((here, device));
                ended.send(());
            };
            std::thread::Builder::new().spawn(run).map_err(|_| Errno::AGAIN)?;
            self.decoders += 1;
        }
        Ok(hal)
    }
}

impl Encoder {
    fn start(kind: Kind, socket: OwnedFd, vulkan: bool) -> std::io::Result<Encoder> {
        ffi::keep_descriptors();
        let args = ["--encoder".into(), (kind as u32).to_string(), std::process::id().to_string(), if vulkan { VULKAN } else { "own" }.into()];
        let mut process = Command::new("/proc/self/exe").args(args).stdin(Stdio::from(socket)).spawn()?;
        match pidfd_open(Pid::from_child(&process), PidfdFlags::empty()) {
            Ok(end) => Ok(Encoder { process, end }),
            Err(e) => {
                let _ = process.kill().and_then(|()| process.wait());
                Err(e.into())
            }
        }
    }
}

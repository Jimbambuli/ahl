//! What the audio helpers of AHL's audio HAL have in common: the HAL's side (aosp/vendor/ahl/hal/audio/ahl_audio.h). The sound server's side is a
//! Server: ahl_audio_pipewire's or ahl_audio_pulse's; ahl sandbox hal starts the one the desktop has.

mod device;
mod protocol;
mod ring;
mod serve;

pub use device::{Device, Node};
pub use protocol::{App, Entry, Format, Open};
pub use ring::{Ring, State};
pub use serve::{serve, Connection, Server};

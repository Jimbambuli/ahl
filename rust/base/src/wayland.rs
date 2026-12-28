//! The desktop's compositor.

use crate::{env, About, Result};
use std::os::unix::net::UnixStream;
use std::path::Path;
use wayland_client::Connection;

/// The compositor the environment names; without a name wayland-0, as libwayland has it.
pub fn connect() -> Result<Connection> {
    if env("WAYLAND_SOCKET").is_some() || env("WAYLAND_DISPLAY").is_some() {
        return Connection::connect_to_env().about("the compositor");
    }
    let socket = Path::new(&env("XDG_RUNTIME_DIR").unwrap_or_default()).join("wayland-0");
    Connection::from_socket(UnixStream::connect(&socket).about(socket.display())?).about("the compositor")
}

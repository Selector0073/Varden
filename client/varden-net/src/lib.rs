//! The Varden client's transport: the arbiter wire protocol and the `librats`
//! C ABI that carries it.
//!
//! This is a separate crate from the TUI binary on purpose. The binary is
//! `#![forbid(unsafe_code)]`, and `forbid` cannot be relaxed from a child module,
//! so the FFI lives here where the `unsafe` is unavoidable -- and where the
//! surface the UI sees is still safe, blocking, ordinary Rust.
//!
//! ```no_run
//! use std::time::Duration;
//! use varden_net::Client;
//!
//! # fn main() -> Result<(), String> {
//! let mut client = Client::connect("10.0.0.1", 7717, "tui", "0.1.0")?;
//! let result = client.call("conf.read", serde_json::json!({}), Duration::from_secs(5))?;
//! # Ok(())
//! # }
//! ```

#![warn(missing_docs)]

pub mod ffi;
pub mod protocol;

mod transport;

pub use protocol::{Event, Incoming, PROTOCOL, Response};
pub use transport::Client;

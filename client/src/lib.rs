//! Varden client library.
//!
//! The terminal UI and the non-interactive `varden-connector` binary share this
//! crate: the transport lives here so there is exactly one implementation of the
//! protocol on the client side, rather than one per binary.

#![forbid(unsafe_code)]

pub mod connector;
pub mod connector_commands;
pub mod connector_crypto;
pub mod connector_framing;
pub mod connector_protocol;

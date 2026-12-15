//! The authenticated command channel to the arbiter connector.
//!
//! This module is the seam between the terminal UI and the network. The UI
//! deals in `Backend` values and never sees a socket, a key or a nonce; this is
//! the only place that knows the wire format.
//!
//! # Trust model
//!
//! There is no CA and no third party. The client is configured with the
//! server's Ed25519 public key (a pin) and proves its own identity with the
//! Ed25519 seed in its identity file, which the server must have in its
//! allowlist. The handshake is mutually authenticated and every record after it
//! is sealed with AES-256-GCM under keys derived from an X25519 exchange, so a
//! party who can read the WireGuard tunnel cannot read or forge commands.
//!
//! The tables here define the `Backend` trait that the UI is written against,
//! so the transport can be swapped without touching pages.

#![forbid(unsafe_code)]

use std::io::{self, Read, Write};
use std::net::TcpStream;
use std::path::Path;
use std::time::Duration;

use crate::connector_crypto::{Identity, from_hex};
use crate::connector_framing::Channel;
use crate::connector_protocol::{Connection, client_handshake};

/// Everything needed to reach one arbiter.
#[derive(Clone, Debug)]
pub struct Endpoint {
    /// WireGuard address of the arbiter, e.g. `10.8.0.1`.
    pub host: String,
    /// Connector port. The tunnel is already established; this is the only port
    /// the client touches.
    pub port: u16,
    /// Hex-encoded Ed25519 public key the server must prove it owns.
    pub server_pin: String,
    /// Ed25519 seed file for this client's own identity.
    pub identity_path: String,
}

impl Endpoint {
    /// Builds an endpoint from the `host:port` form the UI collects.
    pub fn parse(host: &str, port: u16, server_pin: &str) -> Self {
        Self {
            host: host.to_string(),
            port,
            server_pin: server_pin.to_string(),
            identity_path: default_identity_path(),
        }
    }
}

/// Where a client identity lives if the caller does not say otherwise.
pub fn default_identity_path() -> String {
    let home = std::env::var("HOME").unwrap_or_else(|_| ".".into());
    format!("{home}/.connector/client.key")
}

/// A live, authenticated conversation with one arbiter.
///
/// `Debug` is derived rather than left off because `App` holds one and derives
/// `Debug` itself; printing it must not dump session keys, so the fields are
/// summarised by hand.
pub struct Backend {
    connection: Connection<TcpStream>,
    endpoint: Endpoint,
}

impl std::fmt::Debug for Backend {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Backend")
            .field("peer", &self.endpoint.host)
            .field("port", &self.endpoint.port)
            .field("connected", &true)
            .finish()
    }
}

impl Backend {
    /// Dials the arbiter and completes the authenticated handshake.
    ///
    /// The read/write timeout is deliberately finite: without it a peer that
    /// accepts the connection and then goes silent would block the UI thread
    /// forever, and the TUI would look frozen rather than reporting a failure.
    pub fn connect(endpoint: &Endpoint) -> io::Result<Self> {
        // Configuration is checked before anything touches the network: a
        // malformed pin is the operator's typo, and reporting it as "connection
        // refused" because the host happens to be down sends them chasing the
        // wrong problem.
        let pin = from_hex(&endpoint.server_pin)
            .map_err(|error| io::Error::new(io::ErrorKind::InvalidInput, error.0))?;
        if pin.len() != crate::connector_crypto::PUB_KEY_LEN {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                format!(
                    "server pin must be {} bytes ({} hex characters)",
                    crate::connector_crypto::PUB_KEY_LEN,
                    crate::connector_crypto::PUB_KEY_LEN * 2
                ),
            ));
        }

        let address = format!("{}:{}", endpoint.host, endpoint.port);
        let stream = TcpStream::connect(&address)?;
        stream.set_read_timeout(Some(Duration::from_secs(15)))?;
        stream.set_write_timeout(Some(Duration::from_secs(15)))?;
        stream.set_nodelay(true)?;

        let identity = load_identity(Path::new(&endpoint.identity_path))?;

        let mut channel = Channel::new(stream);
        let session = client_handshake(&mut channel, &identity, &pin)
            .map_err(|error| io::Error::new(io::ErrorKind::PermissionDenied, error.0))?;

        Ok(Self {
            connection: Connection::new(channel, session),
            endpoint: endpoint.clone(),
        })
    }

    /// Sends one command and returns `(ok, text)`.
    ///
    /// Command failures (`ok == false`) are not I/O errors: they are the server
    /// answering that the request was understood and rejected.
    pub fn call(&mut self, command: &str, args: &[String]) -> io::Result<(bool, String)> {
        self.connection.exchange(command, args)
    }

    /// Convenience wrapper for the argument-less commands the UI issues most.
    pub fn call_empty(&mut self, command: &str) -> io::Result<(bool, String)> {
        self.call(command, &[])
    }

    pub fn endpoint(&self) -> &Endpoint {
        &self.endpoint
    }

    /// Reconnects to the same endpoint. Used when a command fails because the
    /// session died rather than because the command was bad.
    pub fn reconnect(&mut self) -> io::Result<()> {
        *self = Backend::connect(&self.endpoint)?;
        Ok(())
    }
}

fn load_identity(path: &Path) -> io::Result<Identity> {
    if path.exists() {
        return Identity::load(path).map_err(|error| {
            io::Error::new(
                io::ErrorKind::InvalidData,
                format!("cannot read identity {}: {}", path.display(), error.0),
            )
        });
    }
    Identity::generate_and_save(path).map_err(|error| {
        io::Error::other(format!(
            "cannot create identity {}: {}",
            path.display(),
            error.0
        ))
    })
}

/// Reads the whole of a peer's answer for a command whose output is a block of
/// text. Kept here so callers do not have to know the record layer.
pub fn read_all<S: Read>(reader: &mut S) -> io::Result<Vec<u8>> {
    let mut buffer = Vec::new();
    reader.read_to_end(&mut buffer)?;
    Ok(buffer)
}

/// Writes a command line to a peer. Provided for the non-interactive binary.
pub fn write_line<S: Write>(writer: &mut S, line: &str) -> io::Result<()> {
    writer.write_all(line.as_bytes())?;
    writer.write_all(b"\n")?;
    writer.flush()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn endpoint_parse_keeps_the_pin() {
        let endpoint = Endpoint::parse("10.8.0.1", 7447, "aa");
        assert_eq!(endpoint.host, "10.8.0.1");
        assert_eq!(endpoint.port, 7447);
        assert_eq!(endpoint.server_pin, "aa");
    }

    #[test]
    fn connect_rejects_a_short_pin_before_any_handshake() {
        // A wrong-length pin is a configuration error; it must be reported as
        // one rather than as an authentication failure after a round trip.
        let mut endpoint = Endpoint::parse("127.0.0.1", 1, "aabb");
        endpoint.identity_path = "/tmp/varden-test-identity.key".into();
        let error = Backend::connect(&endpoint).unwrap_err();
        assert!(
            error.to_string().contains("hex characters"),
            "unexpected error: {error}"
        );
    }
}
